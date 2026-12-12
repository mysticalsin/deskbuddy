// Standalone logic tests for billing (Billing/BillingModels.swift): `/me/plan`, referral,
// redirect and 402 decoding (tolerant of missing and unknown fields), usage meter math,
// plan formatting, the typed "DELETE" confirmation, referral code rules, deletion reasons
// matching the worker, and the per-user plan snapshot round trip.
// Compiled with the sources in sources.txt (see ../run.sh).

import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

func decodePlanSummary(_ jsonText: String) -> PlanSummary? {
    try? BillingJSON.decoder.decode(PlanSummary.self, from: Data(jsonText.utf8))
}

// MARK: - /me/plan decoding

print("Plan decoding")
let fullPlanJSON = """
{"plan":"pro","status":"active","renewsAt":"2027-02-07T11:33:20.000Z","cancelAtPeriodEnd":true,
 "usage":{"usedCredits":120,"includedCredits":2650,"resetsAt":"2027-01-01T00:00:00.000Z"},
 "bonusCredits":150,"billingAvailable":true,
 "plans":[{"id":"free","displayName":"Free","monthlyPriceUSD":0,"includedCredits":40,"allowancePeriod":"day"},
          {"id":"pro","displayName":"Pro","monthlyPriceUSD":15,"includedCredits":2500,"allowancePeriod":"month"},
          {"id":"max","displayName":"Max","monthlyPriceUSD":50,"includedCredits":12000,"allowancePeriod":"month"}]}
"""
let fullPlan = decodePlanSummary(fullPlanJSON)
check(fullPlan?.plan == .pro, "plan decodes")
check(fullPlan?.status == "active", "status decodes")
check(fullPlan?.cancelAtPeriodEnd == true, "cancelAtPeriodEnd decodes")
check(fullPlan?.renewsAt == BillingJSON.parseISO8601Date("2027-02-07T11:33:20Z"), "renewsAt with fractional seconds decodes")
check(fullPlan?.usage.resetsAt == BillingJSON.parseISO8601Date("2027-01-01T00:00:00Z"), "usage.resetsAt decodes")
check(fullPlan?.usage.usedCredits == 120 && fullPlan?.usage.includedCredits == 2650, "usage counts decode")
check(fullPlan?.bonusCredits == 150 && fullPlan?.billingAvailable == true, "bonus + billingAvailable decode")
check(fullPlan?.plans.map(\.id) == [.free, .pro, .max], "plan catalog decodes in order")
check(fullPlan?.currentPlanEntry?.displayName == "Pro", "current plan entry found")
check(fullPlan?.upgradeOptions.map(\.id) == [.max], "a Pro user can only move to Max")

let minimalPlan = decodePlanSummary(#"{"plan":"free","usage":{"usedCredits":3,"includedCredits":40,"resetsAt":"2026-12-11T00:00:00Z"}}"#)
check(minimalPlan != nil, "minimal contract body decodes")
check(minimalPlan?.status == "none" && minimalPlan?.cancelAtPeriodEnd == false && minimalPlan?.renewsAt == nil, "missing optional fields default")
check(minimalPlan?.plans.isEmpty == true && minimalPlan?.billingAvailable == false, "missing catalog → empty, billing unavailable")

let unknownPlan = decodePlanSummary(#"{"plan":"team","usage":{"usedCredits":0,"includedCredits":10},"plans":[{"id":"free","displayName":"Free","monthlyPriceUSD":0,"includedCredits":40,"allowancePeriod":"fortnight"}]}"#)
check(unknownPlan?.plan == .free, "unknown plan name decodes as free")
check(unknownPlan?.usage.resetsAt == nil, "usage without resetsAt decodes")
check(unknownPlan?.plans.first?.allowancePeriod == .month, "unknown allowance period falls back to month")
check(decodePlanSummary(#"{"status":"active"}"#) == nil, "body without plan/usage is rejected")

let freeWithCatalog = decodePlanSummary(fullPlanJSON.replacingOccurrences(of: #""plan":"pro""#, with: #""plan":"free""#))
check(freeWithCatalog?.upgradeOptions.map(\.id) == [.pro, .max], "a Free user can pick Pro or Max")
let pastDuePlan = decodePlanSummary(fullPlanJSON.replacingOccurrences(of: #""status":"active""#, with: #""status":"past_due""#))
check(pastDuePlan?.hasPaymentProblem == true, "past_due is a payment problem")
check(fullPlan?.hasPaymentProblem == false, "active is not a payment problem")

// MARK: - Usage meter

print("Usage meter")
check(PlanUsage(usedCredits: 10, includedCredits: 40, resetsAt: nil).usedFraction == 0.25, "fraction is used / included")
check(PlanUsage(usedCredits: 55, includedCredits: 40, resetsAt: nil).usedFraction == 1, "fraction clamps at 1")
check(PlanUsage(usedCredits: 0, includedCredits: 0, resetsAt: nil).usedFraction == 1, "an empty allowance reads as full")
check(PlanUsage(usedCredits: 39, includedCredits: 40, resetsAt: nil).isAllowanceUsedUp == false, "39/40 is not used up")
check(PlanUsage(usedCredits: 40, includedCredits: 40, resetsAt: nil).isAllowanceUsedUp, "40/40 is used up")
check(PlanUsage(usedCredits: 45, includedCredits: 40, resetsAt: nil).remainingCredits == 0, "remaining never goes negative")
check(PlanFormatting.usageCaption(for: PlanUsage(usedCredits: 1200, includedCredits: 2500, resetsAt: nil)) == "1,200 of 2,500 credits used", "usage caption groups thousands")

// MARK: - Plan formatting

print("Plan formatting")
let proEntry = fullPlan!.plans[1]
check(proEntry.formattedMonthlyPrice == "$15/month", "whole-dollar price")
check(fullPlan!.plans[0].formattedMonthlyPrice == "Free", "zero price reads Free")
check(PlanCatalogEntry(id: .pro, displayName: "Pro", monthlyPriceUSD: 12.5, includedCredits: 1, allowancePeriod: .month).formattedMonthlyPrice == "$12.50/month", "cents price")
check(proEntry.formattedAllowance == "2,500 credits a month", "monthly allowance text")
check(fullPlan!.plans[0].formattedAllowance == "40 credits a day", "daily allowance text")

// MARK: - Referral, redirect and error bodies

print("Referral and redirects")
let referral = try? BillingJSON.decoder.decode(ReferralSummary.self, from: Data(#"{"code":"ADA-1","claimedCode":null,"referredCount":2,"bonusCreditsPerReferral":150}"#.utf8))
check(referral?.code == "ADA-1" && referral?.referredCount == 2 && referral?.bonusCreditsPerReferral == 150, "referral summary decodes")
check(referral?.hasClaimedAnInvite == false, "null claimedCode → not claimed")
let freshReferral = try? BillingJSON.decoder.decode(ReferralSummary.self, from: Data(#"{"code":null,"claimedCode":"BOB1","referredCount":0,"bonusCreditsPerReferral":150}"#.utf8))
check(freshReferral?.code == nil && freshReferral?.hasClaimedAnInvite == true, "no code yet, but claimed")

let checkoutRedirect = try? BillingJSON.decoder.decode(BillingRedirectResponse.self, from: Data(#"{"url":"https://checkout.stripe.com/c/pay/cs_1"}"#.utf8))
check(checkoutRedirect?.validatedURL?.host == "checkout.stripe.com", "https redirect is accepted")
check(BillingRedirectResponse(url: "http://checkout.stripe.com/x").validatedURL == nil, "plain http redirect is refused")
check(BillingRedirectResponse(url: "javascript:alert(1)").validatedURL == nil, "non-web scheme is refused")

print("402 bodies")
let paymentRequiredBody = Data(#"{"error":"You've used all of your included Deskbuddy credits for now.","upgradeUrl":"deskbuddy://settings/billing","usage":{"usedCredits":40,"includedCredits":40,"resetsAt":"2026-12-11T00:00:00.000Z"}}"#.utf8)
let paymentRequired = PaymentRequiredResponse.decodeIfPaymentRequired(statusCode: 402, responseBody: paymentRequiredBody)
check(paymentRequired?.upgradeUrl == "deskbuddy://settings/billing", "402 upgradeUrl decodes")
check(paymentRequired?.usage?.isAllowanceUsedUp == true, "402 usage decodes")
check(PaymentRequiredResponse.decodeIfPaymentRequired(statusCode: 200, responseBody: paymentRequiredBody) == nil, "non-402 is not a paywall")
check(PaymentRequiredResponse.decodeIfPaymentRequired(statusCode: 402, responseBody: Data("oops".utf8)) != nil, "402 with a junk body still triggers the paywall")
let usedUpPlan = PlanSummary(plan: .free, status: "none", renewsAt: nil, cancelAtPeriodEnd: false, usage: PlanUsage(usedCredits: 5, includedCredits: 40, resetsAt: nil), bonusCredits: 0, billingAvailable: true, plans: [])
check(PaywallContent.usageToShow(paymentRequired: paymentRequired, planSummary: usedUpPlan)?.usedCredits == 40, "paywall prefers the 402's usage snapshot")
check(PaywallContent.usageToShow(paymentRequired: nil, planSummary: usedUpPlan)?.usedCredits == 5, "paywall falls back to the loaded plan usage")
check(PaywallContent.usageToShow(paymentRequired: nil, planSummary: nil) == nil, "paywall shows no usage when nothing is known")
check(PaywallContent.upgradePlanIdentifiers(planSummary: nil) == [.pro, .max], "paywall offers Pro and Max before the plan loads")
let workerError = try? BillingJSON.decoder.decode(BillingWorkerErrorResponse.self, from: Data(#"{"error":"That code is taken. Try another one."}"#.utf8))
check(workerError?.error == "That code is taken. Try another one.", "worker {error} decodes")

// MARK: - Account deletion

print("Account deletion")
check(AccountDeletionConfirmation.isConfirmed(typedText: "DELETE"), "DELETE confirms")
check(AccountDeletionConfirmation.isConfirmed(typedText: "  DELETE \n"), "surrounding whitespace is ignored")
check(!AccountDeletionConfirmation.isConfirmed(typedText: "delete"), "lowercase does not confirm")
check(!AccountDeletionConfirmation.isConfirmed(typedText: "DELET"), "a prefix does not confirm")
check(!AccountDeletionConfirmation.isConfirmed(typedText: "DELETE ME"), "extra words do not confirm")
check(AccountDeletionReason.allCases.map(\.rawValue) == ["too_expensive", "too_buggy", "not_useful", "privacy", "found_alternative", "other"], "reasons match the worker's list")
check(AccountDeletionReason.allCases.allSatisfy { !$0.displayTitle.isEmpty }, "every reason has a title")

// MARK: - Referral code rules

print("Referral code rules")
check(ReferralCodeRules.normalizedCode(" ada-codes ") == "ADA-CODES", "trims and uppercases")
check(ReferralCodeRules.normalizedCode("ADA1") == "ADA1", "4 characters is the minimum")
check(ReferralCodeRules.normalizedCode("ab") == nil, "too short is refused")
check(ReferralCodeRules.normalizedCode(String(repeating: "A", count: 21)) == nil, "too long is refused")
check(ReferralCodeRules.normalizedCode("has space") == nil, "spaces are refused")
check(ReferralCodeRules.normalizedCode("-ADA") == nil && ReferralCodeRules.normalizedCode("ADA-") == nil, "edge dashes are refused")
check(ReferralCodeRules.normalizedCode("ÄDA1") == nil, "non-ASCII letters are refused")

// MARK: - Plan snapshot store

print("Plan snapshot store")
let snapshotSuiteName = "deskbuddy.billing.logic-tests.\(UUID().uuidString)"
let snapshotDefaults = UserDefaults(suiteName: snapshotSuiteName)!
let snapshotStore = PlanSnapshotStore(userDefaults: snapshotDefaults)
check(snapshotStore.load(forUserID: "user-a") == nil, "nothing stored yet")
snapshotStore.save(fullPlan!, forUserID: "user-a")
let reloadedPlan = snapshotStore.load(forUserID: "user-a")
check(reloadedPlan == fullPlan, "snapshot round-trips exactly")
check(snapshotStore.load(forUserID: "user-b") == nil, "snapshots are per user")
check(PlanSnapshotStore.storageKey(forUserID: "user-a") == "deskbuddy.billing.lastKnownPlan.v1.user-a", "storage key uses the deskbuddy prefix")
snapshotStore.remove(forUserID: "user-a")
check(snapshotStore.load(forUserID: "user-a") == nil, "remove clears the snapshot")
snapshotDefaults.removePersistentDomain(forName: snapshotSuiteName)

// MARK: - Result

print("\n\(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    print("Failed: \(failedCheckNames.joined(separator: ", "))")
    exit(1)
}
