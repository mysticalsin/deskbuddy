import { beforeEach, expect, test } from "bun:test";
import worker from "../src/index.ts";
import { resetAuthCachesForTests } from "../src/auth.ts";
import {
  PLAN_CATALOG,
  REFERRAL_BONUS_CREDITS,
  STRIPE_API_BASE_URL,
  STRIPE_API_VERSION,
  UPGRADE_URL,
  buildPlanSummary,
  encodeStripeForm,
  meterWorkerRequest,
  paymentRequiredResponse,
  readUsage,
  recordUsage,
  usageLimitResponse,
  usagePeriodFor,
  verifyStripeSignature,
  type BillingKeyValueStore,
} from "../src/billing.ts";

const JWT_SECRET = "super-secret-jwt-token-with-at-least-32-characters-long";
const USER_ID = "5f6c2a1e-0000-4000-8000-0000000000aa";
const OTHER_USER_ID = "5f6c2a1e-0000-4000-8000-0000000000bb";
const STRIPE_TEST_KEY = "sk_test_placeholder_not_a_real_key";
const WEBHOOK_SECRET = "whsec_placeholder_not_a_real_secret";
const SERVICE_ROLE_KEY = "service-role-placeholder";
const SUPABASE_URL = "https://abcd.supabase.co";

/** Workers KV stand-in: a Map plus the TTL each key was last written with. */
class InMemoryKeyValueStore implements BillingKeyValueStore {
  readonly values = new Map<string, string>();
  readonly expirationTtlByKey = new Map<string, number | undefined>();
  async get(key: string) {
    return this.values.get(key) ?? null;
  }
  async put(key: string, value: string, options?: { expirationTtl?: number }) {
    this.values.set(key, value);
    this.expirationTtlByKey.set(key, options?.expirationTtl);
  }
  async delete(key: string) {
    this.values.delete(key);
  }
  json(key: string): any {
    const storedText = this.values.get(key);
    return storedText === undefined ? undefined : JSON.parse(storedText);
  }
}

let keyValueStore: InMemoryKeyValueStore;

function makeEnv(overrides: Record<string, unknown> = {}): any {
  return {
    APP_TOKEN: "secret-token",
    ANTHROPIC_API_KEY: "k",
    ELEVENLABS_API_KEY: "k",
    ELEVENLABS_VOICE_ID: "v",
    ASSEMBLYAI_API_KEY: "k",
    SUPABASE_JWT_SECRET: JWT_SECRET,
    SUPABASE_URL,
    SUPABASE_SERVICE_ROLE_KEY: SERVICE_ROLE_KEY,
    STRIPE_SECRET_KEY: STRIPE_TEST_KEY,
    STRIPE_WEBHOOK_SECRET: WEBHOOK_SECRET,
    STRIPE_PRICE_PRO: "price_pro_123",
    STRIPE_PRICE_MAX: "price_max_456",
    DESKBUDDY_STATE: keyValueStore,
    ...overrides,
  };
}

interface CapturedUpstreamRequest {
  url: string;
  method: string;
  headers: Headers;
  bodyText: string;
}

let capturedUpstreamRequests: CapturedUpstreamRequest[] = [];
let upstreamResponder: (upstreamRequest: CapturedUpstreamRequest) => Response;

const jsonResponse = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

function defaultUpstreamResponder(upstreamRequest: CapturedUpstreamRequest): Response {
  if (upstreamRequest.url === `${STRIPE_API_BASE_URL}/checkout/sessions`) {
    return jsonResponse({ id: "cs_test_1", object: "checkout.session", url: "https://checkout.stripe.com/c/pay/cs_test_1" });
  }
  if (upstreamRequest.url === `${STRIPE_API_BASE_URL}/billing_portal/sessions`) {
    return jsonResponse({ id: "bps_1", object: "billing_portal.session", url: "https://billing.stripe.com/p/session/test_1" });
  }
  if (upstreamRequest.url.startsWith(`${STRIPE_API_BASE_URL}/subscriptions/`)) {
    return jsonResponse({ id: "sub_1", object: "subscription", status: "canceled" });
  }
  if (upstreamRequest.url.startsWith(`${SUPABASE_URL}/auth/v1/admin/users/`)) {
    return jsonResponse({});
  }
  return jsonResponse({ error: "unexpected" }, 500);
}

beforeEach(() => {
  resetAuthCachesForTests();
  keyValueStore = new InMemoryKeyValueStore();
  capturedUpstreamRequests = [];
  upstreamResponder = defaultUpstreamResponder;
  globalThis.fetch = (async (input: any, init: any) => {
    const capturedRequest: CapturedUpstreamRequest = {
      url: String(input),
      method: init?.method ?? "GET",
      headers: new Headers(init?.headers),
      bodyText: init?.body === undefined ? "" : String(init.body),
    };
    capturedUpstreamRequests.push(capturedRequest);
    return upstreamResponder(capturedRequest);
  }) as any;
});

// ── helpers ───────────────────────────────────────────────────────────────

const textEncoder = new TextEncoder();
function base64UrlFromBytes(bytes: Uint8Array): string {
  let binaryString = "";
  for (const byte of bytes) binaryString += String.fromCharCode(byte);
  return btoa(binaryString).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
const base64UrlFromJSON = (value: unknown) => base64UrlFromBytes(textEncoder.encode(JSON.stringify(value)));

async function signedSupabaseAccessToken(subject: string = USER_ID, email = "ada@example.com"): Promise<string> {
  const nowSeconds = Math.floor(Date.now() / 1000);
  const claims = { sub: subject, email, aud: "authenticated", role: "authenticated", iss: `${SUPABASE_URL}/auth/v1`, iat: nowSeconds, exp: nowSeconds + 3600 };
  const signingInput = `${base64UrlFromJSON({ alg: "HS256", typ: "JWT" })}.${base64UrlFromJSON(claims)}`;
  const hmacKey = await crypto.subtle.importKey("raw", textEncoder.encode(JWT_SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("HMAC", hmacKey, textEncoder.encode(signingInput)));
  return `${signingInput}.${base64UrlFromBytes(signature)}`;
}

async function userHeaders(subject: string = USER_ID): Promise<Record<string, string>> {
  return { authorization: `Bearer ${await signedSupabaseAccessToken(subject)}` };
}

function workerRequest(routePath: string, method: "GET" | "POST", headers: Record<string, string>, requestBody?: unknown): Request {
  return new Request(`https://w.example${routePath}`, {
    method,
    headers: { "content-type": "application/json", ...headers },
    body: method === "POST" ? JSON.stringify(requestBody ?? {}) : undefined,
  });
}

async function callAsUser(routePath: string, method: "GET" | "POST", requestBody?: unknown, env = makeEnv(), subject = USER_ID) {
  const response = await worker.fetch(workerRequest(routePath, method, await userHeaders(subject), requestBody), env);
  return { response, body: (await response.json().catch(() => null)) as any };
}

async function stripeSignatureHeader(rawBody: string, timestampSeconds = Math.floor(Date.now() / 1000), secret = WEBHOOK_SECRET): Promise<string> {
  const hmacKey = await crypto.subtle.importKey("raw", textEncoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("HMAC", hmacKey, textEncoder.encode(`${timestampSeconds}.${rawBody}`)));
  const signatureHex = Array.from(signature, (byte) => byte.toString(16).padStart(2, "0")).join("");
  // A v0 entry and debug metadata like Stripe's sandbox sends; both must be ignored.
  return `t=${timestampSeconds},v1=${signatureHex},v0=deadbeef,destination=we_test`;
}

let stripeEventSequence = 0;
function stripeEvent(type: string, dataObject: unknown, created = 1_800_000_000 + stripeEventSequence) {
  stripeEventSequence += 1;
  return { id: `evt_test_${stripeEventSequence}`, object: "event", type, created, data: { object: dataObject } };
}

async function deliverWebhook(eventPayload: unknown, env = makeEnv(), signatureOverride?: string) {
  const rawBody = JSON.stringify(eventPayload);
  const request = new Request("https://w.example/billing/webhook", {
    method: "POST",
    headers: { "content-type": "application/json", "stripe-signature": signatureOverride ?? (await stripeSignatureHeader(rawBody)) },
    body: rawBody,
  });
  const response = await worker.fetch(request, env);
  return { response, body: (await response.json().catch(() => null)) as any };
}

function subscriptionObject(overrides: Record<string, unknown> = {}) {
  return {
    id: "sub_1",
    object: "subscription",
    customer: "cus_1",
    status: "active",
    cancel_at_period_end: false,
    cancel_at: null,
    metadata: { user_id: USER_ID, plan: "pro" },
    items: { object: "list", data: [{ id: "si_1", current_period_end: 1_802_000_000, price: { id: "price_pro_123" } }] },
    ...overrides,
  };
}

async function seedPaidPlan(plan: "pro" | "max" = "pro", userId = USER_ID) {
  await keyValueStore.put(
    `plan:${userId}`,
    JSON.stringify({ plan, status: "active", cancelAtPeriodEnd: false, bonusCredits: 0, stripeCustomerId: "cus_1", stripeSubscriptionId: "sub_1" })
  );
}

const formFields = (bodyText: string) => Object.fromEntries(new URLSearchParams(bodyText));

// ── auth + configuration ──────────────────────────────────────────────────

test("every signed-in billing route needs worker auth and a signed-in user", async () => {
  const routes: Array<[string, "GET" | "POST"]> = [
    ["/me/plan", "GET"],
    ["/billing/checkout", "POST"],
    ["/billing/portal", "POST"],
    ["/me/referral", "GET"],
    ["/me/referral/code", "POST"],
    ["/me/referral/claim", "POST"],
    ["/me/account/delete", "POST"],
  ];
  for (const [routePath, method] of routes) {
    // No credentials at all: authorizeRequest refuses.
    expect((await worker.fetch(workerRequest(routePath, method, {}), makeEnv())).status).toBe(401);
    // The app token alone is not a user.
    const appTokenOnlyResponse = await worker.fetch(workerRequest(routePath, method, { "x-app-token": "secret-token" }), makeEnv());
    expect(appTokenOnlyResponse.status).toBe(401);
    expect((await appTokenOnlyResponse.json()) as any).toEqual({ error: "Sign in to Deskbuddy to use this." });
  }
  expect(capturedUpstreamRequests.length).toBe(0);
});

test("wrong methods are refused; GET only on /me/plan and /me/referral", async () => {
  expect((await callAsUser("/me/plan", "POST")).response.status).toBe(405);
  expect((await callAsUser("/billing/checkout", "GET")).response.status).toBe(405);
  expect((await worker.fetch(new Request("https://w.example/billing/webhook", { method: "GET" }), makeEnv())).status).toBe(405);
});

test("without Stripe config the plan is free and checkout/portal/webhook answer 503", async () => {
  const unconfiguredEnv = makeEnv({ STRIPE_SECRET_KEY: "", STRIPE_WEBHOOK_SECRET: "" });
  // Even a stored paid record reads as Free when Stripe is off.
  await seedPaidPlan("max");
  const { response: planResponse, body: planBody } = await callAsUser("/me/plan", "GET", undefined, unconfiguredEnv);
  expect(planResponse.status).toBe(200);
  expect(planBody.plan).toBe("free");
  expect(planBody.status).toBe("none");
  expect(planBody.billingAvailable).toBe(false);

  const checkoutResult = await callAsUser("/billing/checkout", "POST", { plan: "pro" }, unconfiguredEnv);
  expect(checkoutResult.response.status).toBe(503);
  expect(checkoutResult.body).toEqual({ error: "Billing is not configured." });
  expect((await callAsUser("/billing/portal", "POST", {}, unconfiguredEnv)).response.status).toBe(503);
  expect((await deliverWebhook(stripeEvent("customer.subscription.updated", subscriptionObject()), unconfiguredEnv)).response.status).toBe(503);
  // A plan whose price id is missing is not configured either.
  expect((await callAsUser("/billing/checkout", "POST", { plan: "max" }, makeEnv({ STRIPE_PRICE_MAX: "" }))).response.status).toBe(503);
  expect(capturedUpstreamRequests.length).toBe(0);
});

// ── GET /me/plan ──────────────────────────────────────────────────────────

test("/me/plan has the contract shape for a new user", async () => {
  const { response, body } = await callAsUser("/me/plan", "GET");
  expect(response.status).toBe(200);
  expect(body.plan).toBe("free");
  expect(body.status).toBe("none");
  expect(body.cancelAtPeriodEnd).toBe(false);
  expect(body.renewsAt).toBeUndefined();
  expect(body.usage.usedCredits).toBe(0);
  expect(body.usage.includedCredits).toBe(PLAN_CATALOG.free.includedCredits);
  expect(new Date(body.usage.resetsAt).getTime()).toBeGreaterThan(Date.now());
  expect(body.billingAvailable).toBe(true);
  expect(body.plans.map((planEntry: any) => planEntry.id)).toEqual(["free", "pro", "max"]);
  expect(body.plans[1]).toEqual({ id: "pro", ...PLAN_CATALOG.pro });
});

test("/me/plan without the KV binding still answers Free", async () => {
  const summary = await buildPlanSummary(makeEnv({ DESKBUDDY_STATE: undefined }), USER_ID);
  expect(summary.plan).toBe("free");
  expect(summary.usage.usedCredits).toBe(0);
});

// ── checkout + portal ─────────────────────────────────────────────────────

test("checkout posts a form-encoded subscription session and returns its URL", async () => {
  const { response, body } = await callAsUser("/billing/checkout", "POST", { plan: "pro" });
  expect(response.status).toBe(200);
  expect(body).toEqual({ url: "https://checkout.stripe.com/c/pay/cs_test_1" });

  expect(capturedUpstreamRequests.length).toBe(1);
  const stripeRequest = capturedUpstreamRequests[0];
  expect(stripeRequest.url).toBe(`${STRIPE_API_BASE_URL}/checkout/sessions`);
  expect(stripeRequest.method).toBe("POST");
  expect(stripeRequest.headers.get("authorization")).toBe(`Bearer ${STRIPE_TEST_KEY}`);
  expect(stripeRequest.headers.get("stripe-version")).toBe(STRIPE_API_VERSION);
  expect(stripeRequest.headers.get("content-type")).toBe("application/x-www-form-urlencoded");

  const fields = formFields(stripeRequest.bodyText);
  expect(fields["mode"]).toBe("subscription");
  expect(fields["line_items[0][price]"]).toBe("price_pro_123");
  expect(fields["line_items[0][quantity]"]).toBe("1");
  expect(fields["client_reference_id"]).toBe(USER_ID);
  expect(fields["metadata[user_id]"]).toBe(USER_ID);
  expect(fields["metadata[plan]"]).toBe("pro");
  expect(fields["subscription_data[metadata][user_id]"]).toBe(USER_ID);
  expect(fields["subscription_data[metadata][plan]"]).toBe("pro");
  expect(fields["customer_email"]).toBe("ada@example.com");
  expect(fields["customer"]).toBeUndefined();
  expect(fields["success_url"]).toBe("https://w.example/billing/return?checkout=success&session_id={CHECKOUT_SESSION_ID}");
  expect(fields["cancel_url"]).toBe("https://w.example/billing/return?checkout=cancelled");
});

test("checkout validates the plan, reuses a known customer and refuses a second subscription", async () => {
  expect((await callAsUser("/billing/checkout", "POST", { plan: "free" })).response.status).toBe(400);
  expect((await callAsUser("/billing/checkout", "POST", { plan: "enterprise" })).response.status).toBe(400);

  await keyValueStore.put(`plan:${USER_ID}`, JSON.stringify({ plan: "free", status: "none", cancelAtPeriodEnd: false, bonusCredits: 0, stripeCustomerId: "cus_old" }));
  const reuseResult = await callAsUser("/billing/checkout", "POST", { plan: "max" }, makeEnv({ BILLING_RETURN_URL: "https://deskbuddy.example/done" }));
  expect(reuseResult.response.status).toBe(200);
  const fields = formFields(capturedUpstreamRequests[0].bodyText);
  expect(fields["customer"]).toBe("cus_old");
  expect(fields["customer_email"]).toBeUndefined();
  expect(fields["line_items[0][price]"]).toBe("price_max_456");
  expect(fields["success_url"].startsWith("https://deskbuddy.example/done?checkout=success")).toBe(true);

  await seedPaidPlan("pro");
  capturedUpstreamRequests = [];
  expect((await callAsUser("/billing/checkout", "POST", { plan: "max" })).response.status).toBe(409);
  expect(capturedUpstreamRequests.length).toBe(0);
});

test("portal needs a Stripe customer and posts customer + return_url", async () => {
  expect((await callAsUser("/billing/portal", "POST")).response.status).toBe(404);
  await seedPaidPlan("pro");
  const { response, body } = await callAsUser("/billing/portal", "POST");
  expect(response.status).toBe(200);
  expect(body).toEqual({ url: "https://billing.stripe.com/p/session/test_1" });
  const stripeRequest = capturedUpstreamRequests[0];
  expect(stripeRequest.url).toBe(`${STRIPE_API_BASE_URL}/billing_portal/sessions`);
  expect(formFields(stripeRequest.bodyText)).toEqual({ customer: "cus_1", return_url: "https://w.example/billing/return?portal=done" });
});

test("a Stripe error becomes 502 without the upstream body", async () => {
  upstreamResponder = () => jsonResponse({ error: { type: "invalid_request_error", code: "resource_missing", message: "No such price: price_pro_123 for ada@example.com" } }, 400);
  const { response, body } = await callAsUser("/billing/checkout", "POST", { plan: "pro" });
  expect(response.status).toBe(502);
  expect(body).toEqual({ error: "Stripe checkout failed (HTTP 400)" });
});

test("encodeStripeForm flattens nested objects and arrays the Stripe way", () => {
  expect(encodeStripeForm({ a: "1", b: { c: "x y" }, d: [{ e: 2 }], skipped: undefined })).toBe("a=1&b%5Bc%5D=x%20y&d%5B0%5D%5Be%5D=2");
});

// ── webhook signature ─────────────────────────────────────────────────────

test("webhook signature: valid, wrong secret, tampered body, stale, missing", async () => {
  const rawBody = '{"id":"evt_1"}';
  const nowSeconds = 1_800_000_000;
  const validHeader = await stripeSignatureHeader(rawBody, nowSeconds);
  expect(await verifyStripeSignature(rawBody, validHeader, WEBHOOK_SECRET, nowSeconds)).toBe("valid");
  expect(await verifyStripeSignature(rawBody, validHeader, WEBHOOK_SECRET, nowSeconds + 299)).toBe("valid");
  expect(await verifyStripeSignature(rawBody, validHeader, WEBHOOK_SECRET, nowSeconds + 301)).toBe("stale");
  expect(await verifyStripeSignature(rawBody, validHeader, WEBHOOK_SECRET, nowSeconds - 301)).toBe("stale");
  expect(await verifyStripeSignature(rawBody, await stripeSignatureHeader(rawBody, nowSeconds, "whsec_other"), WEBHOOK_SECRET, nowSeconds)).toBe("invalid");
  expect(await verifyStripeSignature('{"id":"evt_2"}', validHeader, WEBHOOK_SECRET, nowSeconds)).toBe("invalid");
  expect(await verifyStripeSignature(rawBody, null, WEBHOOK_SECRET, nowSeconds)).toBe("malformed");
  expect(await verifyStripeSignature(rawBody, `t=${nowSeconds}`, WEBHOOK_SECRET, nowSeconds)).toBe("malformed");
  // Only a v0 (sandbox-only) signature is never accepted.
  const v0OnlyHeader = validHeader.replace(/v1=/, "v0=");
  expect(await verifyStripeSignature(rawBody, v0OnlyHeader, WEBHOOK_SECRET, nowSeconds)).toBe("malformed");
  // Secret rotation: any matching v1 is enough.
  const rotatedHeader = `t=${nowSeconds},v1=${"0".repeat(64)},${validHeader.split(",")[1]}`;
  expect(await verifyStripeSignature(rawBody, rotatedHeader, WEBHOOK_SECRET, nowSeconds)).toBe("valid");
});

test("the webhook route is public but refuses bad, stale or missing signatures without touching state", async () => {
  const eventPayload = stripeEvent("checkout.session.completed", { mode: "subscription", client_reference_id: USER_ID, customer: "cus_1", subscription: "sub_1", metadata: { plan: "pro" } });
  const rawBody = JSON.stringify(eventPayload);
  expect((await deliverWebhook(eventPayload, makeEnv(), await stripeSignatureHeader(rawBody, undefined, "whsec_wrong"))).response.status).toBe(400);
  expect((await deliverWebhook(eventPayload, makeEnv(), await stripeSignatureHeader(rawBody, Math.floor(Date.now() / 1000) - 3600))).response.status).toBe(400);
  expect((await deliverWebhook(eventPayload, makeEnv(), "")).response.status).toBe(400);
  expect(keyValueStore.values.size).toBe(0);
});

// ── webhook events → plan record ──────────────────────────────────────────

test("checkout.session.completed activates the plan and maps the customer to the user", async () => {
  const { response, body } = await deliverWebhook(
    stripeEvent("checkout.session.completed", { object: "checkout.session", mode: "subscription", client_reference_id: USER_ID, customer: "cus_1", subscription: "sub_1", metadata: { user_id: USER_ID, plan: "pro" } })
  );
  expect(response.status).toBe(200);
  expect(body).toEqual({ received: true, applied: true });
  expect(keyValueStore.json(`plan:${USER_ID}`)).toMatchObject({ plan: "pro", status: "active", stripeCustomerId: "cus_1", stripeSubscriptionId: "sub_1", cancelAtPeriodEnd: false });
  expect(await keyValueStore.get("stripe-customer:cus_1")).toBe(USER_ID);

  const { body: planBody } = await callAsUser("/me/plan", "GET");
  expect(planBody.plan).toBe("pro");
  expect(planBody.status).toBe("active");
  expect(planBody.usage.includedCredits).toBe(PLAN_CATALOG.pro.includedCredits);
});

test("customer.subscription.updated sets plan from the price, renewal date and scheduled cancel (via customer mapping)", async () => {
  await keyValueStore.put("stripe-customer:cus_1", USER_ID);
  const { body } = await deliverWebhook(
    stripeEvent(
      "customer.subscription.updated",
      subscriptionObject({ metadata: {}, cancel_at: 1_802_000_000, items: { data: [{ current_period_end: 1_802_000_000, price: { id: "price_max_456" } }] } })
    )
  );
  expect(body.applied).toBe(true);
  const planRecord = keyValueStore.json(`plan:${USER_ID}`);
  expect(planRecord.plan).toBe("max");
  expect(planRecord.status).toBe("active");
  expect(planRecord.cancelAtPeriodEnd).toBe(true);
  expect(planRecord.renewsAt).toBe(new Date(1_802_000_000 * 1000).toISOString());

  const { body: planBody } = await callAsUser("/me/plan", "GET");
  expect(planBody).toMatchObject({ plan: "max", status: "active", cancelAtPeriodEnd: true, renewsAt: new Date(1_802_000_000 * 1000).toISOString() });
});

test("subscription.updated with an older top-level period end and an unpaid status drops to Free", async () => {
  await deliverWebhook(stripeEvent("customer.subscription.updated", subscriptionObject({ items: { data: [{ price: { id: "price_pro_123" } }] }, current_period_end: 1_801_000_000 })));
  expect(keyValueStore.json(`plan:${USER_ID}`)).toMatchObject({ plan: "pro", renewsAt: new Date(1_801_000_000 * 1000).toISOString() });
  await deliverWebhook(stripeEvent("customer.subscription.updated", subscriptionObject({ status: "unpaid" })));
  expect(keyValueStore.json(`plan:${USER_ID}`)).toMatchObject({ plan: "free", status: "unpaid" });
  expect((await callAsUser("/me/plan", "GET")).body.plan).toBe("free");
});

test("past_due keeps the paid plan during Stripe's retry window", async () => {
  await deliverWebhook(stripeEvent("customer.subscription.updated", subscriptionObject({ status: "past_due" })));
  expect((await callAsUser("/me/plan", "GET")).body).toMatchObject({ plan: "pro", status: "past_due" });
});

test("customer.subscription.deleted returns the user to Free but keeps the customer for invoices", async () => {
  await seedPaidPlan("pro");
  const { body } = await deliverWebhook(stripeEvent("customer.subscription.deleted", subscriptionObject({ status: "canceled" })));
  expect(body.applied).toBe(true);
  const planRecord = keyValueStore.json(`plan:${USER_ID}`);
  expect(planRecord).toMatchObject({ plan: "free", status: "none", cancelAtPeriodEnd: false, stripeCustomerId: "cus_1" });
  expect(planRecord.stripeSubscriptionId).toBeUndefined();
  expect((await callAsUser("/me/plan", "GET")).body.plan).toBe("free");
});

test("a deletion for an older subscription does not cancel the current one", async () => {
  await seedPaidPlan("max");
  const { body } = await deliverWebhook(stripeEvent("customer.subscription.deleted", subscriptionObject({ id: "sub_old", status: "canceled" })));
  expect(body.applied).toBe(false);
  expect(keyValueStore.json(`plan:${USER_ID}`).plan).toBe("max");
});

test("duplicate and out-of-order events are ignored; unknown types and users are acknowledged", async () => {
  const updatedEvent = stripeEvent("customer.subscription.updated", subscriptionObject({ items: { data: [{ price: { id: "price_max_456" } }] } }), 1_900_000_000);
  expect((await deliverWebhook(updatedEvent)).body.applied).toBe(true);
  expect((await deliverWebhook(updatedEvent)).body).toEqual({ received: true, duplicate: true });

  // Older than the last applied event: no change.
  const olderEvent = stripeEvent("customer.subscription.updated", subscriptionObject({ status: "canceled" }), 1_899_000_000);
  expect((await deliverWebhook(olderEvent)).body.applied).toBe(false);
  expect(keyValueStore.json(`plan:${USER_ID}`)).toMatchObject({ plan: "max", status: "active" });

  expect((await deliverWebhook(stripeEvent("invoice.paid", { id: "in_1" }))).body).toEqual({ received: true, ignored: true });
  const orphanResult = await deliverWebhook(stripeEvent("customer.subscription.updated", subscriptionObject({ customer: "cus_unknown", metadata: {} })));
  expect(orphanResult.response.status).toBe(200);
  expect(orphanResult.body.applied).toBe(false);
});

// ── usage metering ────────────────────────────────────────────────────────

test("usage periods: free resets at the next UTC midnight, paid on the 1st of next month", () => {
  const now = new Date("2026-12-31T23:59:59Z");
  expect(usagePeriodFor("day", now)).toEqual({ periodKey: "2026-12-31", resetsAt: new Date("2027-01-01T00:00:00Z") });
  expect(usagePeriodFor("month", now)).toEqual({ periodKey: "2026-12", resetsAt: new Date("2027-01-01T00:00:00Z") });
  expect(usagePeriodFor("month", new Date("2026-02-15T10:00:00Z")).resetsAt.toISOString()).toBe("2026-03-01T00:00:00.000Z");
});

test("recordUsage counts credits per day for Free and the next day starts fresh", async () => {
  const env = makeEnv();
  const morning = new Date("2026-12-10T09:00:00Z");
  await recordUsage(env, USER_ID, 1, morning);
  const usageAfterTwo = await recordUsage(env, USER_ID, 1, morning);
  expect(usageAfterTwo).toEqual({ usedCredits: 2, includedCredits: PLAN_CATALOG.free.includedCredits, resetsAt: "2026-12-11T00:00:00.000Z" });
  expect(keyValueStore.expirationTtlByKey.get(`usage:${USER_ID}:free:2026-12-10`)).toBeGreaterThan(0);

  const nextDay = new Date("2026-12-11T00:00:01Z");
  expect((await readUsage(env, USER_ID, nextDay)).usedCredits).toBe(0);
  // Non-positive amounts and missing storage are no-ops.
  expect(await recordUsage(env, USER_ID, 0, morning)).toBeNull();
  expect(await recordUsage(makeEnv({ DESKBUDDY_STATE: undefined }), USER_ID, 1, morning)).toBeNull();
});

test("402 helper: a free user at the allowance is blocked with {error, upgradeUrl}; paid users never are", async () => {
  const env = makeEnv();
  const now = new Date("2026-12-10T12:00:00Z");
  await recordUsage(env, USER_ID, PLAN_CATALOG.free.includedCredits - 1, now);
  expect(await usageLimitResponse(env, USER_ID, now)).toBeNull();
  await recordUsage(env, USER_ID, 1, now);
  const limitResponse = await usageLimitResponse(env, USER_ID, now);
  expect(limitResponse?.status).toBe(402);
  const limitBody = (await limitResponse!.json()) as any;
  expect(limitBody.upgradeUrl).toBe(UPGRADE_URL);
  expect(typeof limitBody.error).toBe("string");
  expect(limitBody.usage.usedCredits).toBe(PLAN_CATALOG.free.includedCredits);

  await seedPaidPlan("pro");
  await recordUsage(env, USER_ID, PLAN_CATALOG.pro.includedCredits + 5, now);
  expect(await usageLimitResponse(env, USER_ID, now)).toBeNull();
  expect((await readUsage(env, USER_ID, now)).resetsAt).toBe("2027-01-01T00:00:00.000Z");

  const bareResponse = paymentRequiredResponse();
  expect(bareResponse.status).toBe(402);
  expect(await bareResponse.json()).toEqual({ error: expect.any(String), upgradeUrl: UPGRADE_URL });
});

test("referral bonus credits are spent only after the allowance and extend it", async () => {
  const env = makeEnv();
  const now = new Date("2026-12-10T12:00:00Z");
  await keyValueStore.put(`plan:${USER_ID}`, JSON.stringify({ plan: "free", status: "none", cancelAtPeriodEnd: false, bonusCredits: 10 }));
  const freeAllowance = PLAN_CATALOG.free.includedCredits;
  await recordUsage(env, USER_ID, freeAllowance - 2, now);
  expect(keyValueStore.json(`plan:${USER_ID}`).bonusCredits).toBe(10);
  const usage = await recordUsage(env, USER_ID, 5, now);
  expect(keyValueStore.json(`plan:${USER_ID}`).bonusCredits).toBe(7);
  expect(usage).toMatchObject({ usedCredits: freeAllowance + 3, includedCredits: freeAllowance + 10 });
  expect(await usageLimitResponse(env, USER_ID, now)).toBeNull();
  await recordUsage(env, USER_ID, 7, now);
  expect(keyValueStore.json(`plan:${USER_ID}`).bonusCredits).toBe(0);
  expect((await usageLimitResponse(env, USER_ID, now))?.status).toBe(402);
});

test("meterWorkerRequest meters signed-in users and skips app-token-only requests", async () => {
  const env = makeEnv();
  const appTokenRequest = workerRequest("/agent/anthropic/v1/messages", "POST", { "x-app-token": "secret-token" });
  expect(await meterWorkerRequest(appTokenRequest, env, { enforceAllowance: true })).toBeNull();
  expect([...keyValueStore.values.keys()].some((key) => key.startsWith("usage:"))).toBe(false);

  const userRequest = () => workerRequest("/realtime/session", "POST", { authorization: `Bearer ${signedToken}` });
  const signedToken = await signedSupabaseAccessToken();
  expect(await meterWorkerRequest(userRequest(), env, { enforceAllowance: true })).toBeNull();
  expect((await readUsage(env, USER_ID)).usedCredits).toBe(1);
  await recordUsage(env, USER_ID, PLAN_CATALOG.free.includedCredits);
  expect((await meterWorkerRequest(userRequest(), env, { enforceAllowance: true }))?.status).toBe(402);
  // /chat style: never blocked, still metered.
  expect(await meterWorkerRequest(userRequest(), env, { enforceAllowance: false })).toBeNull();
  expect((await readUsage(env, USER_ID)).usedCredits).toBe(PLAN_CATALOG.free.includedCredits + 2);
});

// ── referrals ─────────────────────────────────────────────────────────────

test("referral codes: generated once, custom codes validated and unique", async () => {
  expect((await callAsUser("/me/referral", "GET")).body).toEqual({ code: null, claimedCode: null, referredCount: 0, bonusCreditsPerReferral: REFERRAL_BONUS_CREDITS });

  const generated = await callAsUser("/me/referral/code", "POST", {});
  expect(generated.response.status).toBe(200);
  expect(generated.body.code).toMatch(/^[A-Z2-9]{8}$/);
  expect((await callAsUser("/me/referral/code", "POST", {})).body.code).toBe(generated.body.code);

  const custom = await callAsUser("/me/referral/code", "POST", { code: " ada-codes " });
  expect(custom.body.code).toBe("ADA-CODES");
  expect(await keyValueStore.get(`referral-code:${generated.body.code}`)).toBeNull();
  expect(await keyValueStore.get("referral-code:ADA-CODES")).toBe(USER_ID);

  expect((await callAsUser("/me/referral/code", "POST", { code: "ab" })).response.status).toBe(400);
  expect((await callAsUser("/me/referral/code", "POST", { code: "has space" })).response.status).toBe(400);
  expect((await callAsUser("/me/referral/code", "POST", { code: "ada-codes" }, makeEnv(), OTHER_USER_ID)).response.status).toBe(409);
});

test("referral claims: no self-claim, unknown code 404, one claim per user, both credited", async () => {
  await callAsUser("/me/referral/code", "POST", { code: "ADA1" });

  const selfClaim = await callAsUser("/me/referral/claim", "POST", { code: "ada1" });
  expect(selfClaim.response.status).toBe(400);
  expect((await callAsUser("/me/referral/claim", "POST", { code: "NOPE" }, makeEnv(), OTHER_USER_ID)).response.status).toBe(404);
  expect((await callAsUser("/me/referral/claim", "POST", {}, makeEnv(), OTHER_USER_ID)).response.status).toBe(400);

  const claim = await callAsUser("/me/referral/claim", "POST", { code: "ada1" }, makeEnv(), OTHER_USER_ID);
  expect(claim.response.status).toBe(200);
  expect(claim.body.claimedCode).toBe("ADA1");
  expect(keyValueStore.json(`plan:${OTHER_USER_ID}`).bonusCredits).toBe(REFERRAL_BONUS_CREDITS);
  expect(keyValueStore.json(`plan:${USER_ID}`).bonusCredits).toBe(REFERRAL_BONUS_CREDITS);
  expect((await callAsUser("/me/referral", "GET")).body.referredCount).toBe(1);
  expect((await callAsUser("/me/plan", "GET", undefined, makeEnv(), OTHER_USER_ID)).body.bonusCredits).toBe(REFERRAL_BONUS_CREDITS);

  const secondClaim = await callAsUser("/me/referral/claim", "POST", { code: "ADA1" }, makeEnv(), OTHER_USER_ID);
  expect(secondClaim.response.status).toBe(409);
  expect(keyValueStore.json(`plan:${USER_ID}`).bonusCredits).toBe(REFERRAL_BONUS_CREDITS);
});

// ── account delete ────────────────────────────────────────────────────────

test("account delete needs the Supabase service role config", async () => {
  expect((await callAsUser("/me/account/delete", "POST", {}, makeEnv({ SUPABASE_SERVICE_ROLE_KEY: "" }))).response.status).toBe(503);
  expect(capturedUpstreamRequests.length).toBe(0);
});

test("account delete cancels Stripe, deletes the Supabase user, then our records", async () => {
  await seedPaidPlan("pro");
  await keyValueStore.put("stripe-customer:cus_1", USER_ID);
  await callAsUser("/me/referral/code", "POST", { code: "ADA1" });
  await recordUsage(makeEnv(), USER_ID, 3);

  const { response, body } = await callAsUser("/me/account/delete", "POST", { reason: "too_expensive" });
  expect(response.status).toBe(200);
  expect(body).toEqual({ ok: true });

  const [stripeCancelRequest, supabaseDeleteRequest] = capturedUpstreamRequests;
  expect(stripeCancelRequest.method).toBe("DELETE");
  expect(stripeCancelRequest.url).toBe(`${STRIPE_API_BASE_URL}/subscriptions/sub_1`);
  expect(supabaseDeleteRequest.method).toBe("DELETE");
  expect(supabaseDeleteRequest.url).toBe(`${SUPABASE_URL}/auth/v1/admin/users/${USER_ID}`);
  expect(supabaseDeleteRequest.headers.get("apikey")).toBe(SERVICE_ROLE_KEY);
  expect(supabaseDeleteRequest.headers.get("authorization")).toBe(`Bearer ${SERVICE_ROLE_KEY}`);

  expect(await keyValueStore.get(`plan:${USER_ID}`)).toBeNull();
  expect(await keyValueStore.get("stripe-customer:cus_1")).toBeNull();
  expect(await keyValueStore.get(`referral:${USER_ID}`)).toBeNull();
  expect(await keyValueStore.get("referral-code:ADA1")).toBeNull();
  expect([...keyValueStore.values.keys()].filter((key) => key.startsWith(`usage:${USER_ID}`))).toEqual([]);
});

test("account delete keeps our records when Supabase fails, and treats 404 as already gone", async () => {
  await keyValueStore.put(`plan:${USER_ID}`, JSON.stringify({ plan: "free", status: "none", cancelAtPeriodEnd: false, bonusCredits: 5 }));
  upstreamResponder = () => jsonResponse({ msg: "boom" }, 500);
  const failed = await callAsUser("/me/account/delete", "POST", { reason: "privacy" });
  expect(failed.response.status).toBe(502);
  expect(failed.body).toEqual({ error: "Account deletion failed (HTTP 500)" });
  expect(await keyValueStore.get(`plan:${USER_ID}`)).not.toBeNull();
  // Free user: no Stripe call was made.
  expect(capturedUpstreamRequests.every((upstreamRequest) => upstreamRequest.url.startsWith(SUPABASE_URL))).toBe(true);

  upstreamResponder = () => jsonResponse({ msg: "User not found" }, 404);
  expect((await callAsUser("/me/account/delete", "POST", {})).response.status).toBe(200);
  expect(await keyValueStore.get(`plan:${USER_ID}`)).toBeNull();
});

test("account delete aborts when the Stripe cancel fails, so the user is never left paying", async () => {
  await seedPaidPlan("max");
  upstreamResponder = (upstreamRequest) => (upstreamRequest.url.includes("stripe.com") ? jsonResponse({ error: { type: "api_error" } }, 500) : jsonResponse({}));
  const { response } = await callAsUser("/me/account/delete", "POST", {});
  expect(response.status).toBe(502);
  expect(capturedUpstreamRequests.some((upstreamRequest) => upstreamRequest.url.startsWith(SUPABASE_URL))).toBe(false);
  expect(keyValueStore.json(`plan:${USER_ID}`).plan).toBe("max");
});

// ── return page ───────────────────────────────────────────────────────────

test("the return page is public static HTML", async () => {
  const response = await worker.fetch(new Request("https://w.example/billing/return?checkout=success"), makeEnv());
  expect(response.status).toBe(200);
  expect(response.headers.get("content-type")).toContain("text/html");
  expect(await response.text()).toContain("Your plan is active");
  expect(capturedUpstreamRequests.length).toBe(0);
});
