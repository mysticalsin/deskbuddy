//
//  BillingModels.swift
//  leanring-buddy
//
//  Pure (Foundation-only) models for plans, usage, referrals and account
//  deletion, decoded from the worker's billing routes (P5 contract §3):
//  `GET /me/plan`, `POST /billing/checkout|portal`, `GET /me/referral`,
//  `POST /me/referral/code|claim`, `POST /me/account/delete`, and the 402
//  `{error, upgradeUrl}` body any metered route returns. Prices and
//  allowances come from the worker's plan table, so the app never hardcodes
//  them. Covered by `tools/logic-tests/billing`.
//

import Foundation

nonisolated enum DeskbuddyPlanIdentifier: String, Codable, CaseIterable, Sendable {
    case free
    case pro
    case max

    /// Unknown plan names (a future "team" plan) decode as free so the UI never breaks.
    init(from decoder: Decoder) throws {
        let rawPlanName = try decoder.singleValueContainer().decode(String.self)
        self = DeskbuddyPlanIdentifier(rawValue: rawPlanName) ?? .free
    }

    var isPaid: Bool { self != .free }
}

nonisolated enum PlanAllowancePeriod: String, Codable, Sendable {
    case day
    case month

    init(from decoder: Decoder) throws {
        let rawPeriodName = try decoder.singleValueContainer().decode(String.self)
        self = PlanAllowancePeriod(rawValue: rawPeriodName) ?? .month
    }
}

nonisolated struct PlanUsage: Codable, Equatable, Sendable {
    let usedCredits: Int
    let includedCredits: Int
    let resetsAt: Date?

    /// 0…1 for the meter. An empty allowance reads as full so it never divides by zero.
    var usedFraction: Double {
        guard includedCredits > 0 else { return 1 }
        return min(1, max(0, Double(usedCredits) / Double(includedCredits)))
    }

    var remainingCredits: Int { max(0, includedCredits - usedCredits) }

    var isAllowanceUsedUp: Bool { usedCredits >= includedCredits }
}

nonisolated struct PlanCatalogEntry: Codable, Equatable, Identifiable, Sendable {
    let id: DeskbuddyPlanIdentifier
    let displayName: String
    let monthlyPriceUSD: Double
    let includedCredits: Int
    let allowancePeriod: PlanAllowancePeriod

    /// "$15/month", or "Free".
    var formattedMonthlyPrice: String {
        guard monthlyPriceUSD > 0 else { return String(localized: "Free") }
        let wholeDollars = monthlyPriceUSD.rounded() == monthlyPriceUSD
        let priceText = wholeDollars ? String(Int(monthlyPriceUSD)) : String(format: "%.2f", monthlyPriceUSD)
        return String(localized: "$\(priceText)/month")
    }

    /// "40 credits a day" / "2,500 credits a month".
    var formattedAllowance: String {
        let creditCountText = PlanFormatting.formattedCreditCount(includedCredits)
        switch allowancePeriod {
        case .day: return String(localized: "\(creditCountText) credits a day")
        case .month: return String(localized: "\(creditCountText) credits a month")
        }
    }
}

/// `GET /me/plan`.
nonisolated struct PlanSummary: Codable, Equatable, Sendable {
    let plan: DeskbuddyPlanIdentifier
    /// Stripe subscription status (`active`, `trialing`, `past_due`, …) or `none`.
    let status: String
    let renewsAt: Date?
    let cancelAtPeriodEnd: Bool
    let usage: PlanUsage
    let bonusCredits: Int
    let billingAvailable: Bool
    let plans: [PlanCatalogEntry]

    private enum CodingKeys: String, CodingKey {
        case plan, status, renewsAt, cancelAtPeriodEnd, usage, bonusCredits, billingAvailable, plans
    }

    init(
        plan: DeskbuddyPlanIdentifier,
        status: String,
        renewsAt: Date?,
        cancelAtPeriodEnd: Bool,
        usage: PlanUsage,
        bonusCredits: Int,
        billingAvailable: Bool,
        plans: [PlanCatalogEntry]
    ) {
        self.plan = plan
        self.status = status
        self.renewsAt = renewsAt
        self.cancelAtPeriodEnd = cancelAtPeriodEnd
        self.usage = usage
        self.bonusCredits = bonusCredits
        self.billingAvailable = billingAvailable
        self.plans = plans
    }

    /// Tolerant: only `plan` and `usage` are required; everything newer is optional.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        plan = try container.decode(DeskbuddyPlanIdentifier.self, forKey: .plan)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "none"
        renewsAt = try container.decodeIfPresent(Date.self, forKey: .renewsAt)
        cancelAtPeriodEnd = try container.decodeIfPresent(Bool.self, forKey: .cancelAtPeriodEnd) ?? false
        usage = try container.decode(PlanUsage.self, forKey: .usage)
        bonusCredits = try container.decodeIfPresent(Int.self, forKey: .bonusCredits) ?? 0
        billingAvailable = try container.decodeIfPresent(Bool.self, forKey: .billingAvailable) ?? false
        plans = (try? container.decodeIfPresent([PlanCatalogEntry].self, forKey: .plans)) ?? []
    }

    var currentPlanEntry: PlanCatalogEntry? { plans.first { $0.id == plan } }

    /// Paid plans the user could move to (both, for Free; the other one, for a paid user).
    var upgradeOptions: [PlanCatalogEntry] { plans.filter { $0.id.isPaid && $0.id != plan } }

    /// Stripe is retrying a failed payment; paid features stay on meanwhile.
    var hasPaymentProblem: Bool { status == "past_due" || status == "unpaid" }
}

/// `GET /me/referral` and the bodies of `POST /me/referral/code|claim`.
nonisolated struct ReferralSummary: Codable, Equatable, Sendable {
    let code: String?
    let claimedCode: String?
    let referredCount: Int
    let bonusCreditsPerReferral: Int

    var hasClaimedAnInvite: Bool { claimedCode != nil }
}

/// `{url}` from checkout and portal.
nonisolated struct BillingRedirectResponse: Codable, Equatable, Sendable {
    let url: String

    /// Only an https Stripe page is ever opened in the browser.
    var validatedURL: URL? {
        guard let parsedURL = URL(string: url), parsedURL.scheme?.lowercased() == "https" else { return nil }
        return parsedURL
    }
}

nonisolated struct BillingWorkerErrorResponse: Codable, Equatable, Sendable {
    let error: String
}

/// The 402 body: `{error, upgradeUrl, usage?}`.
nonisolated struct PaymentRequiredResponse: Codable, Equatable, Sendable {
    let error: String
    let upgradeUrl: String?
    let usage: PlanUsage?

    /// Decodes a worker response body when (and only when) the status is 402.
    static func decodeIfPaymentRequired(statusCode: Int, responseBody: Data) -> PaymentRequiredResponse? {
        guard statusCode == 402 else { return nil }
        if let decodedResponse = try? BillingJSON.decoder.decode(PaymentRequiredResponse.self, from: responseBody) {
            return decodedResponse
        }
        // A 402 with an unexpected body still means "out of credits".
        return PaymentRequiredResponse(error: String(localized: "You've used all of your included credits."), upgradeUrl: nil, usage: nil)
    }
}

/// Which usage numbers the paywall shows: the 402's own snapshot is the freshest, then the loaded plan.
nonisolated enum PaywallContent {
    static func usageToShow(paymentRequired: PaymentRequiredResponse?, planSummary: PlanSummary?) -> PlanUsage? {
        paymentRequired?.usage ?? planSummary?.usage
    }

    /// Paid plans to offer, in catalog order. Falls back to Pro and Max (no price) while `/me/plan` is unloaded.
    static func upgradePlanIdentifiers(planSummary: PlanSummary?) -> [DeskbuddyPlanIdentifier] {
        guard let planSummary, !planSummary.plans.isEmpty else { return [.pro, .max] }
        return planSummary.upgradeOptions.map(\.id)
    }
}

/// Survey reasons sent with `POST /me/account/delete`; raw values match the worker.
nonisolated enum AccountDeletionReason: String, Codable, CaseIterable, Identifiable, Sendable {
    case tooExpensive = "too_expensive"
    case tooBuggy = "too_buggy"
    case notUseful = "not_useful"
    case privacy = "privacy"
    case foundAlternative = "found_alternative"
    case other = "other"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .tooExpensive: return String(localized: "It's too expensive")
        case .tooBuggy: return String(localized: "It's too buggy")
        case .notUseful: return String(localized: "It isn't useful for me")
        case .privacy: return String(localized: "Privacy concerns")
        case .foundAlternative: return String(localized: "I found something better")
        case .other: return String(localized: "Something else")
        }
    }
}

nonisolated enum AccountDeletionConfirmation {
    /// The word the user must type, exactly, before the delete button enables.
    static let requiredConfirmationWord = "DELETE"

    static func isConfirmed(typedText: String) -> Bool {
        typedText.trimmingCharacters(in: .whitespacesAndNewlines) == requiredConfirmationWord
    }
}

/// Mirrors the worker's referral code rule: 4–20 of A–Z, 0–9 and inner dashes, case-insensitive.
nonisolated enum ReferralCodeRules {
    static func normalizedCode(_ rawCode: String) -> String? {
        let uppercasedCode = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard (4...20).contains(uppercasedCode.count) else { return nil }
        let allowedCharacters = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        guard uppercasedCode.allSatisfy({ allowedCharacters.contains($0) }) else { return nil }
        guard uppercasedCode.first != "-", uppercasedCode.last != "-" else { return nil }
        return uppercasedCode
    }
}

nonisolated enum PlanFormatting {
    static func formattedCreditCount(_ creditCount: Int) -> String {
        let numberFormatter = NumberFormatter()
        numberFormatter.numberStyle = .decimal
        numberFormatter.locale = Locale(identifier: "en_US")
        return numberFormatter.string(from: NSNumber(value: creditCount)) ?? String(creditCount)
    }

    /// "12 of 40 credits used".
    static func usageCaption(for planUsage: PlanUsage) -> String {
        let usedText = formattedCreditCount(planUsage.usedCredits)
        let includedText = formattedCreditCount(planUsage.includedCredits)
        return String(localized: "\(usedText) of \(includedText) credits used")
    }
}

/// ISO-8601 dates with or without fractional seconds (the worker sends `toISOString()`).
nonisolated enum BillingJSON {
    static var decoder: JSONDecoder {
        let jsonDecoder = JSONDecoder()
        jsonDecoder.dateDecodingStrategy = .custom { decoder in
            let dateText = try decoder.singleValueContainer().decode(String.self)
            if let parsedDate = parseISO8601Date(dateText) { return parsedDate }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO-8601 date"))
        }
        return jsonDecoder
    }

    static var encoder: JSONEncoder {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.dateEncodingStrategy = .iso8601
        return jsonEncoder
    }

    static func parseISO8601Date(_ dateText: String) -> Date? {
        let fractionalSecondsFormatter = ISO8601DateFormatter()
        fractionalSecondsFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsedDate = fractionalSecondsFormatter.date(from: dateText) { return parsedDate }
        return ISO8601DateFormatter().date(from: dateText)
    }
}

/// Last known plan per user in UserDefaults, so pages render instantly while `/me/plan` refreshes.
nonisolated struct PlanSnapshotStore {
    let userDefaults: UserDefaults

    static func storageKey(forUserID userID: String) -> String {
        "deskbuddy.billing.lastKnownPlan.v1.\(userID)"
    }

    func save(_ planSummary: PlanSummary, forUserID userID: String) {
        guard let encodedSummary = try? BillingJSON.encoder.encode(planSummary) else { return }
        userDefaults.set(encodedSummary, forKey: Self.storageKey(forUserID: userID))
    }

    func load(forUserID userID: String) -> PlanSummary? {
        guard let storedData = userDefaults.data(forKey: Self.storageKey(forUserID: userID)) else { return nil }
        return try? BillingJSON.decoder.decode(PlanSummary.self, from: storedData)
    }

    func remove(forUserID userID: String) {
        userDefaults.removeObject(forKey: Self.storageKey(forUserID: userID))
    }
}
