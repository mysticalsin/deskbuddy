/**
 * Plans, Stripe billing, usage metering, referrals and account deletion (P5 contract §3).
 *
 * Signed-in routes (run after `authorizeRequest`; a verified Supabase JWT `sub` is required,
 * an app-token-only request gets 401):
 *   GET  /me/plan              → {plan, status, renewsAt?, cancelAtPeriodEnd, usage, bonusCredits, billingAvailable, plans}
 *   POST /billing/checkout     → {plan: "pro"|"max"} → {url} (Stripe Checkout, subscription mode)
 *   POST /billing/portal       → {url} (Stripe customer portal)
 *   GET  /me/referral          → {code, claimedCode, referredCount, bonusCreditsPerReferral}
 *   POST /me/referral/code     → {code?} → the referral summary (custom or generated invite code)
 *   POST /me/referral/claim    → {code} → the referral summary (one claim per user, both credited)
 *   POST /me/account/delete    → {reason?} → {ok:true} (cancels Stripe, deletes the Supabase user and our records)
 *
 * Public routes (handled BEFORE `authorizeRequest`, because Stripe and a browser tab cannot
 * send the app token or a Supabase JWT):
 *   POST /billing/webhook      → Stripe webhook, authenticated by the `Stripe-Signature` HMAC
 *   GET  /billing/return       → static "return to Deskbuddy" page for Checkout / portal redirects
 *
 * Metering helpers for the integrator: `recordUsage`, `usageLimitResponse`, `meterWorkerRequest`.
 *
 * Storage: KV namespace `DESKBUDDY_STATE`. Keys:
 *   plan:<userId>               → PlanRecord JSON
 *   stripe-customer:<cus_…>     → userId
 *   usage:<userId>:<periodKey>  → UsageRecord JSON (expires ~40 days after it was last written)
 *   referral:<userId>           → ReferralRecord JSON
 *   referral-code:<CODE>        → userId
 *   stripe-event:<evt_…>        → "1" (webhook replay de-duplication, 7 days)
 * KV is eventually consistent and has no transactions, so usage counts are best effort:
 * concurrent requests from one user can occasionally lose an increment. That is acceptable
 * for a soft allowance; move to a Durable Object if exact counting ever matters.
 *
 * Stripe REST API (form-encoded, `Authorization: Bearer <secret key>`, no SDK):
 *   - Create a Checkout Session: POST /v1/checkout/sessions
 *     https://docs.stripe.com/api/checkout/sessions/create
 *   - Create a portal session: POST /v1/billing_portal/sessions
 *     https://docs.stripe.com/api/customer_portal/sessions/create
 *   - Cancel a subscription: DELETE /v1/subscriptions/{id}
 *     https://docs.stripe.com/api/subscriptions/cancel
 *   - Subscription object (status values, cancel_at_period_end, cancel_at; the period end lives on
 *     items.data[].current_period_end in current API versions, top-level in older ones)
 *     https://docs.stripe.com/api/subscriptions/object
 *   - Manual webhook signature check (`t=…,v1=…`, HMAC-SHA256 over "<t>.<raw body>", ignore v0 and
 *     debug entries, any v1 may match, 5 minute default tolerance)
 *     https://docs.stripe.com/webhooks#verify-manually
 * Supabase admin delete: DELETE {SUPABASE_URL}/auth/v1/admin/users/{id} with the service role key
 *   https://supabase.com/docs/reference/api/introduction (Auth admin API)
 *
 * Never logs secrets, tokens, request bodies or Stripe error messages (which can echo customer data).
 */

import { verifySupabaseAccessToken, type AuthEnv } from "./auth";

// ── Configuration ─────────────────────────────────────────────────────────

/** Minimal slice of the Workers KV API we use, so tests can pass an in-memory map. */
export interface BillingKeyValueStore {
  get(key: string): Promise<string | null>;
  put(key: string, value: string, options?: { expirationTtl?: number }): Promise<void>;
  delete(key: string): Promise<void>;
}

export interface BillingEnv extends AuthEnv {
  /** KV namespace for plan, usage and referral records. */
  DESKBUDDY_STATE?: BillingKeyValueStore;
  /** Stripe secret key (`sk_…` or a restricted `rk_…`). Without it the plan is always free and checkout/portal answer 503. */
  STRIPE_SECRET_KEY?: string;
  /** Webhook endpoint signing secret (`whsec_…`). Without it the webhook answers 503. */
  STRIPE_WEBHOOK_SECRET?: string;
  /** Stripe Price id (`price_…`) of the monthly Pro plan. */
  STRIPE_PRICE_PRO?: string;
  /** Stripe Price id (`price_…`) of the monthly Max plan. */
  STRIPE_PRICE_MAX?: string;
  /** Optional page Stripe sends the browser back to; defaults to this worker's GET /billing/return. */
  BILLING_RETURN_URL?: string;
  /** Supabase service role key for the admin user delete. Never sent to the app. */
  SUPABASE_SERVICE_ROLE_KEY?: string;
}

export type PlanIdentifier = "free" | "pro" | "max";
export type AllowancePeriod = "day" | "month";

export interface PlanCatalogEntry {
  displayName: string;
  /** Display price only. What Stripe charges comes from the Stripe Price behind STRIPE_PRICE_PRO / _MAX. */
  monthlyPriceUSD: number;
  /** Credits per allowance period. One worker request to /chat, /realtime/session or /agent/* costs one credit. */
  includedCredits: number;
  allowancePeriod: AllowancePeriod;
}

/** The one table of plans and allowances. Voice and agents share it; dictation is never metered. */
export const PLAN_CATALOG: Readonly<Record<PlanIdentifier, PlanCatalogEntry>> = {
  free: { displayName: "Free", monthlyPriceUSD: 0, includedCredits: 40, allowancePeriod: "day" },
  pro: { displayName: "Pro", monthlyPriceUSD: 15, includedCredits: 2_500, allowancePeriod: "month" },
  max: { displayName: "Max", monthlyPriceUSD: 50, includedCredits: 12_000, allowancePeriod: "month" },
};

/** Credits both the inviter and the invited user get when an invite code is claimed. */
export const REFERRAL_BONUS_CREDITS = 150;
/** Where the app's paywall sends the user (the app routes this deep link to Settings → Billing). */
export const UPGRADE_URL = "deskbuddy://settings/billing";
/** Stripe statuses that keep paid features on. `past_due` is Stripe's retry window. */
const ENTITLED_SUBSCRIPTION_STATUSES = new Set(["active", "trialing", "past_due"]);
export const STRIPE_API_BASE_URL = "https://api.stripe.com/v1";
/** Pins the response shapes we parse (https://docs.stripe.com/api/versioning). Webhook payloads follow the endpoint's own version. */
export const STRIPE_API_VERSION = "2026-11-18.endive";
export const STRIPE_WEBHOOK_TOLERANCE_SECONDS = 5 * 60;
const STRIPE_REQUEST_TIMEOUT_MILLISECONDS = 15_000;
const USAGE_RECORD_TTL_SECONDS = 40 * 24 * 60 * 60;
const STRIPE_EVENT_DEDUPLICATION_TTL_SECONDS = 7 * 24 * 60 * 60;
const REFERRAL_CODE_PATTERN = /^[A-Z0-9][A-Z0-9-]{2,18}[A-Z0-9]$/;
const GENERATED_REFERRAL_CODE_LENGTH = 8;
/** No 0/O/1/I so a code read aloud or typed by hand survives. */
const GENERATED_REFERRAL_CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
export const ACCOUNT_DELETION_REASONS = ["too_expensive", "too_buggy", "not_useful", "privacy", "found_alternative", "other"] as const;

export const PLAN_PATH = "/me/plan";
export const CHECKOUT_PATH = "/billing/checkout";
export const PORTAL_PATH = "/billing/portal";
export const WEBHOOK_PATH = "/billing/webhook";
export const RETURN_PAGE_PATH = "/billing/return";
export const REFERRAL_PATH = "/me/referral";
export const REFERRAL_CODE_PATH = "/me/referral/code";
export const REFERRAL_CLAIM_PATH = "/me/referral/claim";
export const ACCOUNT_DELETE_PATH = "/me/account/delete";

const SIGNED_IN_GET_PATHS = new Set([PLAN_PATH, REFERRAL_PATH]);
const SIGNED_IN_POST_PATHS = new Set([CHECKOUT_PATH, PORTAL_PATH, REFERRAL_CODE_PATH, REFERRAL_CLAIM_PATH, ACCOUNT_DELETE_PATH]);

// ── Records ───────────────────────────────────────────────────────────────

export interface PlanRecord {
  plan: PlanIdentifier;
  /** Stripe subscription status, or "none" when the user never subscribed / the subscription ended. */
  status: string;
  renewsAt?: string;
  cancelAtPeriodEnd: boolean;
  stripeCustomerId?: string;
  stripeSubscriptionId?: string;
  /** Referral credits not yet spent. They are used only after the plan allowance runs out. */
  bonusCredits: number;
  /** `created` of the last Stripe event applied, so a late-arriving older event never overwrites a newer state. */
  lastStripeEventCreated?: number;
}

export interface UsageRecord {
  usedCredits: number;
  /** Bonus credits this period's overflow already took from PlanRecord.bonusCredits. */
  bonusCreditsUsed: number;
}

export interface ReferralRecord {
  code?: string;
  claimedCode?: string;
  claimedAt?: string;
  referredCount: number;
}

export interface UsageSummary {
  usedCredits: number;
  includedCredits: number;
  resetsAt: string;
}

export interface PlanSummary {
  plan: PlanIdentifier;
  status: string;
  renewsAt?: string;
  cancelAtPeriodEnd: boolean;
  usage: UsageSummary;
  bonusCredits: number;
  billingAvailable: boolean;
  plans: Array<{ id: PlanIdentifier } & PlanCatalogEntry>;
}

function defaultPlanRecord(): PlanRecord {
  return { plan: "free", status: "none", cancelAtPeriodEnd: false, bonusCredits: 0 };
}

// ── Small helpers ─────────────────────────────────────────────────────────

function billingJsonError(message: string, status: number): Response {
  return Response.json({ error: message }, { status });
}

function isStripeConfigured(env: BillingEnv): boolean {
  return Boolean(env.STRIPE_SECRET_KEY);
}

async function readJSONRecord<RecordType>(store: BillingKeyValueStore, key: string): Promise<RecordType | null> {
  const storedText = await store.get(key);
  if (storedText === null) return null;
  try {
    return JSON.parse(storedText) as RecordType;
  } catch {
    console.error(`[billing] unreadable record at ${key.split(":")[0]}:…`);
    return null;
  }
}

async function readPlanRecord(store: BillingKeyValueStore, userId: string): Promise<PlanRecord> {
  const storedRecord = await readJSONRecord<PlanRecord>(store, `plan:${userId}`);
  return storedRecord ? { ...defaultPlanRecord(), ...storedRecord } : defaultPlanRecord();
}

async function writePlanRecord(store: BillingKeyValueStore, userId: string, planRecord: PlanRecord): Promise<void> {
  await store.put(`plan:${userId}`, JSON.stringify(planRecord));
}

async function readReferralRecord(store: BillingKeyValueStore, userId: string): Promise<ReferralRecord> {
  return (await readJSONRecord<ReferralRecord>(store, `referral:${userId}`)) ?? { referredCount: 0 };
}

async function readRequestJSONObject(request: Request): Promise<Record<string, unknown>> {
  try {
    const parsedBody = await request.json();
    return parsedBody && typeof parsedBody === "object" && !Array.isArray(parsedBody) ? (parsedBody as Record<string, unknown>) : {};
  } catch {
    return {};
  }
}

/** The plan whose allowance applies right now: a paid plan only while Stripe is configured and the subscription is entitled. */
export function effectivePlan(planRecord: PlanRecord, env: BillingEnv): PlanIdentifier {
  if (!isStripeConfigured(env)) return "free";
  if (planRecord.plan === "free") return "free";
  return ENTITLED_SUBSCRIPTION_STATUSES.has(planRecord.status) ? planRecord.plan : "free";
}

// ── Usage periods ─────────────────────────────────────────────────────────

export interface UsagePeriod {
  /** `YYYY-MM-DD` for daily allowances, `YYYY-MM` for monthly ones (UTC). */
  periodKey: string;
  resetsAt: Date;
}

/** Daily allowances reset at the next UTC midnight; monthly ones on the 1st of the next UTC month. */
export function usagePeriodFor(allowancePeriod: AllowancePeriod, now: Date): UsagePeriod {
  const year = now.getUTCFullYear();
  const monthIndex = now.getUTCMonth();
  const twoDigits = (value: number) => String(value).padStart(2, "0");
  if (allowancePeriod === "day") {
    const dayOfMonth = now.getUTCDate();
    return {
      periodKey: `${year}-${twoDigits(monthIndex + 1)}-${twoDigits(dayOfMonth)}`,
      resetsAt: new Date(Date.UTC(year, monthIndex, dayOfMonth + 1)),
    };
  }
  return {
    periodKey: `${year}-${twoDigits(monthIndex + 1)}`,
    resetsAt: new Date(Date.UTC(year, monthIndex + 1, 1)),
  };
}

function usageRecordKey(userId: string, plan: PlanIdentifier, periodKey: string): string {
  // The plan is part of the key so upgrading mid-period starts a fresh paid allowance.
  return `usage:${userId}:${plan}:${periodKey}`;
}

async function loadUsageState(store: BillingKeyValueStore, env: BillingEnv, userId: string, now: Date) {
  const planRecord = await readPlanRecord(store, userId);
  const currentPlan = effectivePlan(planRecord, env);
  const planAllowance = PLAN_CATALOG[currentPlan];
  const usagePeriod = usagePeriodFor(planAllowance.allowancePeriod, now);
  const usageKey = usageRecordKey(userId, currentPlan, usagePeriod.periodKey);
  const usageRecord = (await readJSONRecord<UsageRecord>(store, usageKey)) ?? { usedCredits: 0, bonusCreditsUsed: 0 };
  return { planRecord, currentPlan, planAllowance, usagePeriod, usageKey, usageRecord };
}

function summarizeUsage(
  planAllowance: PlanCatalogEntry,
  usageRecord: UsageRecord,
  planRecord: PlanRecord,
  usagePeriod: UsagePeriod
): UsageSummary {
  return {
    usedCredits: usageRecord.usedCredits,
    // Allowance + bonus already spent this period + bonus still banked.
    includedCredits: planAllowance.includedCredits + usageRecord.bonusCreditsUsed + Math.max(0, planRecord.bonusCredits),
    resetsAt: usagePeriod.resetsAt.toISOString(),
  };
}

/**
 * Integrator API: adds `credits` to the user's usage for the current period. Usage past the plan
 * allowance draws down referral bonus credits. Call it once per metered request, after the request
 * was admitted (see `usageLimitResponse`). No-op without the KV binding or for a non-positive amount.
 * Returns the usage after recording, or null when nothing was recorded.
 */
export async function recordUsage(env: BillingEnv, userId: string, credits: number, now: Date = new Date()): Promise<UsageSummary | null> {
  const store = env.DESKBUDDY_STATE;
  if (!store || !userId || !Number.isFinite(credits) || credits <= 0) return null;

  const { planRecord, planAllowance, usagePeriod, usageKey, usageRecord } = await loadUsageState(store, env, userId, now);
  const usedCreditsBefore = usageRecord.usedCredits;
  const usedCreditsAfter = usedCreditsBefore + credits;
  const overflowBefore = Math.max(0, usedCreditsBefore - planAllowance.includedCredits);
  const overflowAfter = Math.max(0, usedCreditsAfter - planAllowance.includedCredits);
  const bonusCreditsToSpend = Math.min(overflowAfter - overflowBefore, Math.max(0, planRecord.bonusCredits));

  const updatedUsageRecord: UsageRecord = {
    usedCredits: usedCreditsAfter,
    bonusCreditsUsed: usageRecord.bonusCreditsUsed + bonusCreditsToSpend,
  };
  await store.put(usageKey, JSON.stringify(updatedUsageRecord), { expirationTtl: USAGE_RECORD_TTL_SECONDS });

  if (bonusCreditsToSpend > 0) {
    planRecord.bonusCredits = Math.max(0, planRecord.bonusCredits - bonusCreditsToSpend);
    await writePlanRecord(store, userId, planRecord);
  }
  return summarizeUsage(planAllowance, updatedUsageRecord, planRecord, usagePeriod);
}

/** The current usage summary without recording anything. */
export async function readUsage(env: BillingEnv, userId: string, now: Date = new Date()): Promise<UsageSummary> {
  const store = env.DESKBUDDY_STATE;
  if (!store) {
    const freeAllowance = PLAN_CATALOG.free;
    return { usedCredits: 0, includedCredits: freeAllowance.includedCredits, resetsAt: usagePeriodFor(freeAllowance.allowancePeriod, now).resetsAt.toISOString() };
  }
  const { planRecord, planAllowance, usagePeriod, usageRecord } = await loadUsageState(store, env, userId, now);
  return summarizeUsage(planAllowance, usageRecord, planRecord, usagePeriod);
}

/** The 402 body the app's paywall reacts to. */
export function paymentRequiredResponse(usage?: UsageSummary): Response {
  return Response.json(
    {
      error: "You've used all of your included Deskbuddy credits for now. Upgrade to keep going.",
      upgradeUrl: UPGRADE_URL,
      ...(usage ? { usage } : {}),
    },
    { status: 402 }
  );
}

/**
 * Integrator API: a 402 `{error, upgradeUrl, usage}` response when a FREE user has no credits left,
 * else null (paid plans are never hard-blocked; their allowance is soft). Call it before doing the
 * upstream work on /realtime/session and /agent/*.
 */
export async function usageLimitResponse(env: BillingEnv, userId: string, now: Date = new Date()): Promise<Response | null> {
  const store = env.DESKBUDDY_STATE;
  if (!store || !userId) return null;
  const { planRecord, currentPlan, planAllowance, usagePeriod, usageRecord } = await loadUsageState(store, env, userId, now);
  if (currentPlan !== "free") return null;
  const usage = summarizeUsage(planAllowance, usageRecord, planRecord, usagePeriod);
  return usage.usedCredits >= usage.includedCredits ? paymentRequiredResponse(usage) : null;
}

/**
 * Integrator convenience: resolves the signed-in user, optionally enforces the free allowance,
 * then records one credit. Returns a 402 Response to send instead of doing the work, or null to
 * proceed. Requests authorised by the app token alone (no user) are neither blocked nor metered.
 */
export async function meterWorkerRequest(
  request: Request,
  env: BillingEnv,
  options: { enforceAllowance: boolean; credits?: number }
): Promise<Response | null> {
  const signedInUser = await resolveSignedInUser(request, env);
  if (!signedInUser) return null;
  if (options.enforceAllowance) {
    const limitResponse = await usageLimitResponse(env, signedInUser.userId);
    if (limitResponse) return limitResponse;
  }
  await recordUsage(env, signedInUser.userId, options.credits ?? 1);
  return null;
}

// ── Signed-in user ────────────────────────────────────────────────────────

export interface SignedInUser {
  userId: string;
  email?: string;
}

/** The verified Supabase user behind the request's bearer token, or null (app-token-only or invalid). */
export async function resolveSignedInUser(request: Request, env: BillingEnv): Promise<SignedInUser | null> {
  const isSupabaseVerificationConfigured = Boolean(env.SUPABASE_JWT_SECRET) || Boolean(env.SUPABASE_JWKS_URL);
  if (!isSupabaseVerificationConfigured) return null;
  const authorizationHeader = request.headers.get("authorization") ?? "";
  const bearerMatch = /^Bearer\s+(\S+)$/i.exec(authorizationHeader.trim());
  if (!bearerMatch) return null;
  const verifiedClaims = await verifySupabaseAccessToken(bearerMatch[1], env);
  if (!verifiedClaims) return null;
  return { userId: verifiedClaims.sub, email: typeof verifiedClaims.email === "string" ? verifiedClaims.email : undefined };
}

// ── Routing ───────────────────────────────────────────────────────────────

export function isBillingPath(pathname: string): boolean {
  return SIGNED_IN_GET_PATHS.has(pathname) || SIGNED_IN_POST_PATHS.has(pathname);
}

/** index.ts only lets POST through by default; these signed-in routes are GET. */
export function isBillingGetRoute(method: string, pathname: string): boolean {
  return method === "GET" && SIGNED_IN_GET_PATHS.has(pathname);
}

/**
 * Handles the two public billing routes (Stripe webhook, return page) and returns null for
 * everything else. index.ts calls it before `authorizeRequest`.
 */
export async function handlePublicBillingRequest(request: Request, env: BillingEnv): Promise<Response | null> {
  const requestPathname = new URL(request.url).pathname;
  if (requestPathname === WEBHOOK_PATH) {
    if (request.method !== "POST") return billingJsonError("Method not allowed", 405);
    try {
      return await handleStripeWebhook(request, env);
    } catch (error) {
      // 500 makes Stripe retry later, which is what we want for a transient KV failure.
      console.error("[billing] webhook handling failed:", error instanceof Error ? error.name : "unknown error");
      return billingJsonError("Webhook handling failed", 500);
    }
  }
  if (requestPathname === RETURN_PAGE_PATH) {
    if (request.method !== "GET") return billingJsonError("Method not allowed", 405);
    return returnPageResponse(new URL(request.url).searchParams.get("checkout"));
  }
  return null;
}

/** Signed-in billing, referral and account routes. Runs after `authorizeRequest`. */
export async function handleBillingRequest(request: Request, env: BillingEnv): Promise<Response> {
  const requestPathname = new URL(request.url).pathname;
  const expectedMethod = SIGNED_IN_GET_PATHS.has(requestPathname) ? "GET" : "POST";
  if (request.method !== expectedMethod) {
    return billingJsonError("Method not allowed", 405);
  }

  const signedInUser = await resolveSignedInUser(request, env);
  if (!signedInUser) {
    return billingJsonError("Sign in to Deskbuddy to use this.", 401);
  }

  try {
    switch (requestPathname) {
      case PLAN_PATH:
        return Response.json(await buildPlanSummary(env, signedInUser.userId));
      case CHECKOUT_PATH:
        return await handleCheckout(request, env, signedInUser);
      case PORTAL_PATH:
        return await handlePortal(request, env, signedInUser);
      case REFERRAL_PATH:
        return await handleReferralSummary(env, signedInUser);
      case REFERRAL_CODE_PATH:
        return await handleReferralCode(request, env, signedInUser);
      case REFERRAL_CLAIM_PATH:
        return await handleReferralClaim(request, env, signedInUser);
      case ACCOUNT_DELETE_PATH:
        return await handleAccountDelete(request, env, signedInUser);
    }
  } catch (error) {
    if (error instanceof UpstreamServiceError) {
      return billingJsonError(error.message, 502);
    }
    throw error;
  }
  return billingJsonError("Not found", 404);
}

// ── GET /me/plan ──────────────────────────────────────────────────────────

export async function buildPlanSummary(env: BillingEnv, userId: string, now: Date = new Date()): Promise<PlanSummary> {
  const store = env.DESKBUDDY_STATE;
  const planRecord = store ? await readPlanRecord(store, userId) : defaultPlanRecord();
  const currentPlan = effectivePlan(planRecord, env);
  const isShowingStripeState = isStripeConfigured(env) && planRecord.status !== "none";
  return {
    plan: currentPlan,
    status: isShowingStripeState ? planRecord.status : "none",
    ...(isShowingStripeState && planRecord.renewsAt ? { renewsAt: planRecord.renewsAt } : {}),
    cancelAtPeriodEnd: isShowingStripeState ? planRecord.cancelAtPeriodEnd : false,
    usage: await readUsage(env, userId, now),
    bonusCredits: Math.max(0, planRecord.bonusCredits),
    billingAvailable: isStripeConfigured(env) && Boolean(env.STRIPE_PRICE_PRO || env.STRIPE_PRICE_MAX),
    plans: (Object.keys(PLAN_CATALOG) as PlanIdentifier[]).map((planIdentifier) => ({ id: planIdentifier, ...PLAN_CATALOG[planIdentifier] })),
  };
}

// ── Stripe REST ───────────────────────────────────────────────────────────

/** A failed Stripe or Supabase call; the message never contains the upstream body. */
class UpstreamServiceError extends Error {}

/** Stripe's form encoding: nested objects become `a[b][c]=v`, arrays `a[0][b]=v`. */
export function encodeStripeForm(parameters: Record<string, unknown>): string {
  const encodedPairs: string[] = [];
  const appendValue = (fieldName: string, fieldValue: unknown) => {
    if (fieldValue === undefined || fieldValue === null) return;
    if (Array.isArray(fieldValue)) {
      fieldValue.forEach((elementValue, elementIndex) => appendValue(`${fieldName}[${elementIndex}]`, elementValue));
      return;
    }
    if (typeof fieldValue === "object") {
      for (const [nestedName, nestedValue] of Object.entries(fieldValue as Record<string, unknown>)) {
        appendValue(`${fieldName}[${nestedName}]`, nestedValue);
      }
      return;
    }
    encodedPairs.push(`${encodeURIComponent(fieldName)}=${encodeURIComponent(String(fieldValue))}`);
  };
  for (const [fieldName, fieldValue] of Object.entries(parameters)) appendValue(fieldName, fieldValue);
  return encodedPairs.join("&");
}

async function callStripe(
  operationName: string,
  stripeSecretKey: string,
  method: "POST" | "DELETE",
  path: string,
  parameters?: Record<string, unknown>
): Promise<any> {
  const requestHeaders: Record<string, string> = {
    authorization: `Bearer ${stripeSecretKey}`,
    "stripe-version": STRIPE_API_VERSION,
    accept: "application/json",
  };
  if (parameters) requestHeaders["content-type"] = "application/x-www-form-urlencoded";

  let upstreamResponse: Response;
  try {
    upstreamResponse = await fetch(`${STRIPE_API_BASE_URL}${path}`, {
      method,
      headers: requestHeaders,
      body: parameters ? encodeStripeForm(parameters) : undefined,
      signal: AbortSignal.timeout(STRIPE_REQUEST_TIMEOUT_MILLISECONDS),
    });
  } catch {
    console.error(`[billing] Stripe ${operationName} failed: network error`);
    throw new UpstreamServiceError(`Stripe ${operationName} failed (network error)`);
  }

  if (!upstreamResponse.ok) {
    // Only Stripe's error type/code are logged; the message can contain customer details.
    const stripeError = ((await upstreamResponse.json().catch(() => ({}))) as { error?: { type?: string; code?: string } })?.error;
    console.error(`[billing] Stripe ${operationName} failed: HTTP ${upstreamResponse.status} ${stripeError?.type ?? ""} ${stripeError?.code ?? ""}`.trim());
    throw new UpstreamServiceError(`Stripe ${operationName} failed (HTTP ${upstreamResponse.status})`);
  }
  return upstreamResponse.json();
}

function billingReturnURL(request: Request, env: BillingEnv): string {
  return env.BILLING_RETURN_URL || `${new URL(request.url).origin}${RETURN_PAGE_PATH}`;
}

function appendQuery(baseURL: string, query: string): string {
  return `${baseURL}${baseURL.includes("?") ? "&" : "?"}${query}`;
}

function stripePriceForPlan(env: BillingEnv, plan: PlanIdentifier): string | undefined {
  if (plan === "pro") return env.STRIPE_PRICE_PRO || undefined;
  if (plan === "max") return env.STRIPE_PRICE_MAX || undefined;
  return undefined;
}

/** Reverse of stripePriceForPlan, for subscriptions changed in the portal. */
function planForStripePrice(env: BillingEnv, priceId: unknown): PlanIdentifier | undefined {
  if (typeof priceId !== "string" || !priceId) return undefined;
  if (env.STRIPE_PRICE_PRO && priceId === env.STRIPE_PRICE_PRO) return "pro";
  if (env.STRIPE_PRICE_MAX && priceId === env.STRIPE_PRICE_MAX) return "max";
  return undefined;
}

// ── POST /billing/checkout ────────────────────────────────────────────────

async function handleCheckout(request: Request, env: BillingEnv, signedInUser: SignedInUser): Promise<Response> {
  const requestBody = await readRequestJSONObject(request);
  const requestedPlan = requestBody.plan;
  if (requestedPlan !== "pro" && requestedPlan !== "max") {
    return billingJsonError('`plan` must be "pro" or "max"', 400);
  }

  const stripeSecretKey = env.STRIPE_SECRET_KEY;
  const stripePriceId = stripePriceForPlan(env, requestedPlan);
  if (!stripeSecretKey || !stripePriceId) {
    return billingJsonError("Billing is not configured.", 503);
  }
  const store = env.DESKBUDDY_STATE;
  if (!store) return billingJsonError("Account storage is not configured.", 503);

  const planRecord = await readPlanRecord(store, signedInUser.userId);
  if (effectivePlan(planRecord, env) !== "free" && planRecord.stripeSubscriptionId) {
    // A second Checkout would start a second subscription; plan changes go through the portal.
    return billingJsonError("You already have a subscription. Change plans from the billing portal.", 409);
  }

  const returnURL = billingReturnURL(request, env);
  const checkoutSession = await callStripe("checkout", stripeSecretKey, "POST", "/checkout/sessions", {
    mode: "subscription",
    line_items: [{ price: stripePriceId, quantity: 1 }],
    // Stripe replaces {CHECKOUT_SESSION_ID} itself.
    success_url: appendQuery(returnURL, "checkout=success&session_id={CHECKOUT_SESSION_ID}"),
    cancel_url: appendQuery(returnURL, "checkout=cancelled"),
    client_reference_id: signedInUser.userId,
    metadata: { user_id: signedInUser.userId, plan: requestedPlan },
    // Copied onto the subscription so its later events can be mapped back to the user.
    subscription_data: { metadata: { user_id: signedInUser.userId, plan: requestedPlan } },
    allow_promotion_codes: "true",
    ...(planRecord.stripeCustomerId
      ? { customer: planRecord.stripeCustomerId }
      : signedInUser.email
        ? { customer_email: signedInUser.email }
        : {}),
  });

  if (typeof checkoutSession?.url !== "string" || !checkoutSession.url.startsWith("https://")) {
    return billingJsonError("Stripe checkout returned no URL", 502);
  }
  return Response.json({ url: checkoutSession.url });
}

// ── POST /billing/portal ──────────────────────────────────────────────────

async function handlePortal(request: Request, env: BillingEnv, signedInUser: SignedInUser): Promise<Response> {
  const stripeSecretKey = env.STRIPE_SECRET_KEY;
  if (!stripeSecretKey) return billingJsonError("Billing is not configured.", 503);
  const store = env.DESKBUDDY_STATE;
  if (!store) return billingJsonError("Account storage is not configured.", 503);

  const planRecord = await readPlanRecord(store, signedInUser.userId);
  if (!planRecord.stripeCustomerId) {
    return billingJsonError("There is no billing account yet. Choose a plan first.", 404);
  }

  const portalSession = await callStripe("portal", stripeSecretKey, "POST", "/billing_portal/sessions", {
    customer: planRecord.stripeCustomerId,
    return_url: appendQuery(billingReturnURL(request, env), "portal=done"),
  });
  if (typeof portalSession?.url !== "string" || !portalSession.url.startsWith("https://")) {
    return billingJsonError("Stripe portal returned no URL", 502);
  }
  return Response.json({ url: portalSession.url });
}

// ── POST /billing/webhook ─────────────────────────────────────────────────

function hexFromBytes(bytes: ArrayBuffer): string {
  return Array.from(new Uint8Array(bytes), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/** Compares two strings in time independent of where they first differ. */
function constantTimeStringEqual(left: string, right: string): boolean {
  const encoder = new TextEncoder();
  const leftBytes = encoder.encode(left);
  const rightBytes = encoder.encode(right);
  let difference = leftBytes.length ^ rightBytes.length;
  const longestLength = Math.max(leftBytes.length, rightBytes.length);
  for (let index = 0; index < longestLength; index++) {
    difference |= (leftBytes[index] ?? 0) ^ (rightBytes[index] ?? 0);
  }
  return difference === 0;
}

export type StripeSignatureVerdict = "valid" | "invalid" | "stale" | "malformed";

/**
 * Verifies a `Stripe-Signature` header against the raw body (https://docs.stripe.com/webhooks#verify-manually):
 * keep `t` and every `v1` (ignore `v0` and debug entries), HMAC-SHA256 the string "<t>.<raw body>" with the
 * endpoint secret, constant-time compare against each v1, then require |now − t| ≤ tolerance.
 */
export async function verifyStripeSignature(
  rawBody: string,
  signatureHeader: string | null,
  webhookSecret: string,
  nowUnixSeconds: number = Math.floor(Date.now() / 1000),
  toleranceSeconds: number = STRIPE_WEBHOOK_TOLERANCE_SECONDS
): Promise<StripeSignatureVerdict> {
  if (!signatureHeader) return "malformed";
  let signedTimestamp: number | undefined;
  const v1Signatures: string[] = [];
  for (const headerElement of signatureHeader.split(",")) {
    const separatorIndex = headerElement.indexOf("=");
    if (separatorIndex <= 0) continue;
    const elementPrefix = headerElement.slice(0, separatorIndex).trim();
    const elementValue = headerElement.slice(separatorIndex + 1).trim();
    if (elementPrefix === "t" && /^\d+$/.test(elementValue)) signedTimestamp = Number(elementValue);
    if (elementPrefix === "v1" && elementValue) v1Signatures.push(elementValue.toLowerCase());
  }
  if (signedTimestamp === undefined || v1Signatures.length === 0) return "malformed";

  const hmacKey = await crypto.subtle.importKey("raw", new TextEncoder().encode(webhookSecret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const expectedSignature = hexFromBytes(await crypto.subtle.sign("HMAC", hmacKey, new TextEncoder().encode(`${signedTimestamp}.${rawBody}`)));

  // Check every v1 (no early exit) so timing does not reveal which one matched.
  let hasMatchingSignature = false;
  for (const candidateSignature of v1Signatures) {
    if (constantTimeStringEqual(candidateSignature, expectedSignature)) hasMatchingSignature = true;
  }
  if (!hasMatchingSignature) return "invalid";
  return Math.abs(nowUnixSeconds - signedTimestamp) > toleranceSeconds ? "stale" : "valid";
}

interface StripeEvent {
  id?: string;
  type?: string;
  created?: number;
  data?: { object?: any };
}

async function handleStripeWebhook(request: Request, env: BillingEnv): Promise<Response> {
  const webhookSecret = env.STRIPE_WEBHOOK_SECRET;
  if (!webhookSecret) return billingJsonError("Billing is not configured.", 503);
  const store = env.DESKBUDDY_STATE;
  if (!store) return billingJsonError("Account storage is not configured.", 503);

  // The signature covers the exact bytes Stripe sent, so read the raw text before any parsing.
  const rawBody = await request.text();
  const signatureVerdict = await verifyStripeSignature(rawBody, request.headers.get("stripe-signature"), webhookSecret);
  if (signatureVerdict !== "valid") {
    console.error(`[billing] webhook refused: signature ${signatureVerdict}`);
    return billingJsonError("Invalid signature", 400);
  }

  let stripeEvent: StripeEvent;
  try {
    stripeEvent = JSON.parse(rawBody) as StripeEvent;
  } catch {
    return billingJsonError("Body is not JSON", 400);
  }
  const eventObject = stripeEvent.data?.object;
  if (!stripeEvent.id || !stripeEvent.type || !eventObject || typeof eventObject !== "object") {
    return billingJsonError("Not a Stripe event", 400);
  }

  const deduplicationKey = `stripe-event:${stripeEvent.id}`;
  if ((await store.get(deduplicationKey)) !== null) {
    return Response.json({ received: true, duplicate: true });
  }

  let wasApplied: boolean;
  switch (stripeEvent.type) {
    case "checkout.session.completed":
      wasApplied = await applyCheckoutSessionCompleted(store, env, stripeEvent, eventObject);
      break;
    case "customer.subscription.updated":
    case "customer.subscription.deleted":
      wasApplied = await applySubscriptionChange(store, env, stripeEvent, eventObject);
      break;
    default:
      return Response.json({ received: true, ignored: true });
  }

  await store.put(deduplicationKey, "1", { expirationTtl: STRIPE_EVENT_DEDUPLICATION_TTL_SECONDS });
  // 200 even when the event matched no user: a retry would never find one either.
  return Response.json({ received: true, applied: wasApplied });
}

function stripeObjectId(possiblyExpandedValue: unknown): string | undefined {
  if (typeof possiblyExpandedValue === "string" && possiblyExpandedValue) return possiblyExpandedValue;
  if (possiblyExpandedValue && typeof possiblyExpandedValue === "object" && typeof (possiblyExpandedValue as any).id === "string") {
    return (possiblyExpandedValue as any).id;
  }
  return undefined;
}

function isNewerThanLastApplied(planRecord: PlanRecord, stripeEvent: StripeEvent): boolean {
  if (typeof stripeEvent.created !== "number" || typeof planRecord.lastStripeEventCreated !== "number") return true;
  return stripeEvent.created >= planRecord.lastStripeEventCreated;
}

async function applyCheckoutSessionCompleted(store: BillingKeyValueStore, env: BillingEnv, stripeEvent: StripeEvent, checkoutSession: any): Promise<boolean> {
  if (checkoutSession.mode !== "subscription") return false;
  const userId = (typeof checkoutSession.client_reference_id === "string" && checkoutSession.client_reference_id) || checkoutSession.metadata?.user_id;
  if (typeof userId !== "string" || !userId) {
    console.error(`[billing] ${stripeEvent.id}: checkout session has no user id`);
    return false;
  }
  const purchasedPlan = checkoutSession.metadata?.plan;
  const stripeCustomerId = stripeObjectId(checkoutSession.customer);
  const stripeSubscriptionId = stripeObjectId(checkoutSession.subscription);

  const planRecord = await readPlanRecord(store, userId);
  if (stripeCustomerId) {
    planRecord.stripeCustomerId = stripeCustomerId;
    await store.put(`stripe-customer:${stripeCustomerId}`, userId);
  }
  if (stripeSubscriptionId) planRecord.stripeSubscriptionId = stripeSubscriptionId;
  // Only grant the plan when this event is not older than one already applied (e.g. a later deletion).
  if ((purchasedPlan === "pro" || purchasedPlan === "max") && isNewerThanLastApplied(planRecord, stripeEvent)) {
    planRecord.plan = purchasedPlan;
    // Checkout completion means the first invoice was paid (or a trial started); later
    // subscription events carry the exact status and period end.
    planRecord.status = "active";
    planRecord.cancelAtPeriodEnd = false;
    if (typeof stripeEvent.created === "number") planRecord.lastStripeEventCreated = stripeEvent.created;
  }
  await writePlanRecord(store, userId, planRecord);
  return true;
}

async function resolveUserIdForSubscription(store: BillingKeyValueStore, subscription: any): Promise<string | undefined> {
  const metadataUserId = subscription.metadata?.user_id;
  if (typeof metadataUserId === "string" && metadataUserId) return metadataUserId;
  const stripeCustomerId = stripeObjectId(subscription.customer);
  if (!stripeCustomerId) return undefined;
  return (await store.get(`stripe-customer:${stripeCustomerId}`)) ?? undefined;
}

function subscriptionPeriodEndISO(subscription: any): string | undefined {
  // Current API versions keep the period on each item; older ones at the top level.
  const itemPeriodEnd = subscription.items?.data?.[0]?.current_period_end;
  const periodEndUnixSeconds = typeof itemPeriodEnd === "number" ? itemPeriodEnd : subscription.current_period_end;
  return typeof periodEndUnixSeconds === "number" ? new Date(periodEndUnixSeconds * 1000).toISOString() : undefined;
}

async function applySubscriptionChange(store: BillingKeyValueStore, env: BillingEnv, stripeEvent: StripeEvent, subscription: any): Promise<boolean> {
  const userId = await resolveUserIdForSubscription(store, subscription);
  if (!userId) {
    console.error(`[billing] ${stripeEvent.id}: subscription maps to no user`);
    return false;
  }
  const planRecord = await readPlanRecord(store, userId);
  const subscriptionId = stripeObjectId(subscription.id);
  // An event about an older subscription must not overwrite the current one.
  if (planRecord.stripeSubscriptionId && subscriptionId && planRecord.stripeSubscriptionId !== subscriptionId && stripeEvent.type === "customer.subscription.deleted") {
    return false;
  }
  if (!isNewerThanLastApplied(planRecord, stripeEvent)) return false;

  const stripeCustomerId = stripeObjectId(subscription.customer);
  if (stripeCustomerId) {
    planRecord.stripeCustomerId = stripeCustomerId;
    await store.put(`stripe-customer:${stripeCustomerId}`, userId);
  }
  if (typeof stripeEvent.created === "number") planRecord.lastStripeEventCreated = stripeEvent.created;

  if (stripeEvent.type === "customer.subscription.deleted") {
    planRecord.plan = "free";
    planRecord.status = "none";
    planRecord.cancelAtPeriodEnd = false;
    delete planRecord.renewsAt;
    delete planRecord.stripeSubscriptionId;
    await writePlanRecord(store, userId, planRecord);
    return true;
  }

  const subscribedPlan =
    planForStripePrice(env, subscription.items?.data?.[0]?.price?.id) ??
    (subscription.metadata?.plan === "pro" || subscription.metadata?.plan === "max" ? subscription.metadata.plan : undefined);
  const subscriptionStatus = typeof subscription.status === "string" ? subscription.status : "active";
  if (subscriptionId) planRecord.stripeSubscriptionId = subscriptionId;
  planRecord.status = subscriptionStatus;
  if (subscribedPlan) planRecord.plan = subscribedPlan;
  if (!ENTITLED_SUBSCRIPTION_STATUSES.has(subscriptionStatus) && subscriptionStatus !== "incomplete") {
    // canceled / unpaid / incomplete_expired / paused: no paid features.
    planRecord.plan = "free";
  }
  // Newer portals schedule cancellation with `cancel_at` instead of `cancel_at_period_end`.
  planRecord.cancelAtPeriodEnd = subscription.cancel_at_period_end === true || typeof subscription.cancel_at === "number";
  const renewsAt = subscriptionPeriodEndISO(subscription);
  if (renewsAt) planRecord.renewsAt = renewsAt;
  await writePlanRecord(store, userId, planRecord);
  return true;
}

// ── GET /billing/return ───────────────────────────────────────────────────

function returnPageResponse(checkoutOutcome: string | null): Response {
  const headline = checkoutOutcome === "success" ? "Thanks! Your plan is active." : checkoutOutcome === "cancelled" ? "No changes were made." : "All set.";
  const pageHTML = `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Deskbuddy</title>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>body{font:15px -apple-system,system-ui,sans-serif;background:#101211;color:#ECEEED;display:grid;place-items:center;height:100vh;margin:0}main{text-align:center}p{color:#ADB5B2}</style>
</head><body><main><h1>${headline}</h1><p>You can close this tab and go back to Deskbuddy.</p></main></body></html>`;
  return new Response(pageHTML, {
    status: 200,
    headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store", "x-frame-options": "DENY" },
  });
}

// ── Referrals ─────────────────────────────────────────────────────────────

export function normalizeReferralCode(rawCode: unknown): string | null {
  if (typeof rawCode !== "string") return null;
  const normalizedCode = rawCode.trim().toUpperCase();
  return REFERRAL_CODE_PATTERN.test(normalizedCode) ? normalizedCode : null;
}

function generateReferralCode(): string {
  const randomBytes = crypto.getRandomValues(new Uint8Array(GENERATED_REFERRAL_CODE_LENGTH));
  return Array.from(randomBytes, (randomByte) => GENERATED_REFERRAL_CODE_ALPHABET[randomByte % GENERATED_REFERRAL_CODE_ALPHABET.length]).join("");
}

function referralSummary(referralRecord: ReferralRecord) {
  return {
    code: referralRecord.code ?? null,
    claimedCode: referralRecord.claimedCode ?? null,
    referredCount: referralRecord.referredCount,
    bonusCreditsPerReferral: REFERRAL_BONUS_CREDITS,
  };
}

async function handleReferralSummary(env: BillingEnv, signedInUser: SignedInUser): Promise<Response> {
  const store = env.DESKBUDDY_STATE;
  if (!store) return billingJsonError("Account storage is not configured.", 503);
  return Response.json(referralSummary(await readReferralRecord(store, signedInUser.userId)));
}

async function handleReferralCode(request: Request, env: BillingEnv, signedInUser: SignedInUser): Promise<Response> {
  const store = env.DESKBUDDY_STATE;
  if (!store) return billingJsonError("Account storage is not configured.", 503);
  const requestBody = await readRequestJSONObject(request);
  const referralRecord = await readReferralRecord(store, signedInUser.userId);

  let chosenCode: string;
  if (requestBody.code !== undefined && requestBody.code !== null && requestBody.code !== "") {
    const requestedCode = normalizeReferralCode(requestBody.code);
    if (!requestedCode) {
      return billingJsonError("Codes are 4 to 20 letters, digits or dashes.", 400);
    }
    const currentOwnerId = await store.get(`referral-code:${requestedCode}`);
    if (currentOwnerId !== null && currentOwnerId !== signedInUser.userId) {
      return billingJsonError("That code is taken. Try another one.", 409);
    }
    chosenCode = requestedCode;
  } else if (referralRecord.code) {
    // Asking for a code without naming one keeps the existing code.
    return Response.json(referralSummary(referralRecord));
  } else {
    chosenCode = generateReferralCode();
    for (let attempt = 0; attempt < 5 && (await store.get(`referral-code:${chosenCode}`)) !== null; attempt++) {
      chosenCode = generateReferralCode();
    }
  }

  if (referralRecord.code && referralRecord.code !== chosenCode) {
    await store.delete(`referral-code:${referralRecord.code}`);
  }
  await store.put(`referral-code:${chosenCode}`, signedInUser.userId);
  referralRecord.code = chosenCode;
  await store.put(`referral:${signedInUser.userId}`, JSON.stringify(referralRecord));
  return Response.json(referralSummary(referralRecord));
}

async function handleReferralClaim(request: Request, env: BillingEnv, signedInUser: SignedInUser): Promise<Response> {
  const store = env.DESKBUDDY_STATE;
  if (!store) return billingJsonError("Account storage is not configured.", 503);
  const requestBody = await readRequestJSONObject(request);
  const claimedCode = normalizeReferralCode(requestBody.code);
  if (!claimedCode) return billingJsonError("Enter a valid invite code.", 400);

  const claimingUserRecord = await readReferralRecord(store, signedInUser.userId);
  if (claimingUserRecord.claimedCode) {
    return billingJsonError("You've already used an invite code.", 409);
  }
  const inviterUserId = await store.get(`referral-code:${claimedCode}`);
  if (inviterUserId === null) return billingJsonError("That invite code doesn't exist.", 404);
  if (inviterUserId === signedInUser.userId) return billingJsonError("You can't use your own invite code.", 400);

  // Mark the claim first so a retried request cannot credit twice.
  claimingUserRecord.claimedCode = claimedCode;
  claimingUserRecord.claimedAt = new Date().toISOString();
  await store.put(`referral:${signedInUser.userId}`, JSON.stringify(claimingUserRecord));

  const inviterRecord = await readReferralRecord(store, inviterUserId);
  inviterRecord.referredCount += 1;
  await store.put(`referral:${inviterUserId}`, JSON.stringify(inviterRecord));

  for (const creditedUserId of [signedInUser.userId, inviterUserId]) {
    const creditedPlanRecord = await readPlanRecord(store, creditedUserId);
    creditedPlanRecord.bonusCredits = Math.max(0, creditedPlanRecord.bonusCredits) + REFERRAL_BONUS_CREDITS;
    await writePlanRecord(store, creditedUserId, creditedPlanRecord);
  }
  return Response.json(referralSummary(claimingUserRecord));
}

// ── POST /me/account/delete ───────────────────────────────────────────────

async function handleAccountDelete(request: Request, env: BillingEnv, signedInUser: SignedInUser): Promise<Response> {
  const supabaseURL = env.SUPABASE_URL?.replace(/\/+$/, "");
  const serviceRoleKey = env.SUPABASE_SERVICE_ROLE_KEY;
  if (!supabaseURL || !serviceRoleKey) {
    return billingJsonError("Account deletion is not configured.", 503);
  }
  const requestBody = await readRequestJSONObject(request);
  const deletionReason = (ACCOUNT_DELETION_REASONS as readonly string[]).includes(requestBody.reason as string) ? (requestBody.reason as string) : "other";
  const store = env.DESKBUDDY_STATE;
  const planRecord = store ? await readPlanRecord(store, signedInUser.userId) : defaultPlanRecord();

  // Stop billing first: a deleted user must never be charged again. A failure here aborts the delete so the user can retry.
  if (planRecord.stripeSubscriptionId && env.STRIPE_SECRET_KEY && planRecord.status !== "none") {
    try {
      await callStripe("subscription cancel", env.STRIPE_SECRET_KEY, "DELETE", `/subscriptions/${encodeURIComponent(planRecord.stripeSubscriptionId)}`);
    } catch (error) {
      if (!(error instanceof UpstreamServiceError) || !error.message.includes("HTTP 404")) throw error;
      // 404: the subscription is already gone.
    }
  }

  let supabaseResponse: Response;
  try {
    supabaseResponse = await fetch(`${supabaseURL}/auth/v1/admin/users/${encodeURIComponent(signedInUser.userId)}`, {
      method: "DELETE",
      headers: { apikey: serviceRoleKey, authorization: `Bearer ${serviceRoleKey}`, accept: "application/json" },
      signal: AbortSignal.timeout(STRIPE_REQUEST_TIMEOUT_MILLISECONDS),
    });
  } catch {
    console.error("[billing] Supabase user delete failed: network error");
    return billingJsonError("Account deletion failed (network error)", 502);
  }
  // 404 means the user is already gone, which is the outcome we want.
  if (!supabaseResponse.ok && supabaseResponse.status !== 404) {
    console.error(`[billing] Supabase user delete failed: HTTP ${supabaseResponse.status}`);
    return billingJsonError(`Account deletion failed (HTTP ${supabaseResponse.status})`, 502);
  }

  if (store) {
    const referralRecord = await readReferralRecord(store, signedInUser.userId);
    if (referralRecord.code) await store.delete(`referral-code:${referralRecord.code}`);
    await store.delete(`referral:${signedInUser.userId}`);
    if (planRecord.stripeCustomerId) await store.delete(`stripe-customer:${planRecord.stripeCustomerId}`);
    await store.delete(`plan:${signedInUser.userId}`);
    // Usage records expire on their own (USAGE_RECORD_TTL_SECONDS); delete the live ones now.
    const now = new Date();
    for (const planIdentifier of Object.keys(PLAN_CATALOG) as PlanIdentifier[]) {
      const usagePeriod = usagePeriodFor(PLAN_CATALOG[planIdentifier].allowancePeriod, now);
      await store.delete(usageRecordKey(signedInUser.userId, planIdentifier, usagePeriod.periodKey));
    }
  }
  console.log(`[billing] account deleted (reason: ${deletionReason})`);
  return Response.json({ ok: true });
}
