//
//  HomeSettingsCatalog.swift
//  leanring-buddy
//
//  Pure (Foundation-only) description of the Home window's settings: the
//  pages, how the sidebar groups them, which rows each page declares for
//  search, the search itself, `deskbuddy://settings/<page>` deep links and the
//  build-info footer label. No SwiftUI here on purpose, so the logic suite
//  (tools/logic-tests/home) compiles it without AppKit.
//
//  Row titles live in `HomeSettingsRowTitle` and are used both by the page
//  views and by search, so a renamed row can never fall out of the index.
//

import Foundation

// MARK: - Pages

nonisolated enum HomeSettingsPage: String, CaseIterable, Identifiable {
    case account, billing, general, language, referral, voice, microphone, dictation,
         shortcuts, cursor, agents, routines, memory, integrations, developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .account: return String(localized: "Account")
        case .billing: return String(localized: "Billing")
        case .general: return String(localized: "General")
        case .language: return String(localized: "Language")
        case .referral: return String(localized: "Invite friends")
        case .voice: return String(localized: "Voice")
        case .microphone: return String(localized: "Microphone")
        case .dictation: return String(localized: "Dictation")
        case .shortcuts: return String(localized: "Shortcuts")
        case .cursor: return String(localized: "Cursor")
        case .agents: return String(localized: "Agents")
        case .routines: return String(localized: "Routines")
        case .memory: return String(localized: "Memory")
        case .integrations: return String(localized: "Integrations")
        case .developer: return String(localized: "Developer")
        }
    }

    var systemImageName: String {
        switch self {
        case .account: return "person.crop.circle"
        case .billing: return "creditcard"
        case .general: return "gearshape"
        case .language: return "globe"
        case .referral: return "gift"
        case .voice: return "waveform"
        case .microphone: return "mic"
        case .dictation: return "text.cursor"
        case .shortcuts: return "command"
        case .cursor: return "cursorarrow"
        case .agents: return "sparkles"
        case .routines: return "clock.arrow.circlepath"
        case .memory: return "brain"
        case .integrations: return "square.grid.2x2"
        case .developer: return "hammer"
        }
    }

    var sidebarGroup: HomeSettingsSidebarGroup {
        switch self {
        case .account, .billing, .referral:
            return .personal
        case .general, .language, .voice, .microphone, .dictation, .shortcuts,
             .cursor, .agents, .routines, .memory, .integrations:
            return .deskbuddy
        case .developer:
            return .internalTools
        }
    }

    /// Pages whose view is supplied by another feature through
    /// `HomeSettingsPageProviders`. Without a provider they are hidden.
    var isProviderBacked: Bool {
        switch self {
        case .account, .billing, .referral, .routines, .memory, .integrations:
            return true
        case .general, .language, .voice, .microphone, .dictation, .shortcuts,
             .cursor, .agents, .developer:
            return false
        }
    }

    /// Row titles the search field can find on this page. Pages built here
    /// use exactly these strings as their row titles; provider pages list
    /// their main rows so a search still lands on the right page.
    var searchableRowTitles: [String] {
        switch self {
        case .account:
            return [HomeSettingsRowTitle.signIn, HomeSettingsRowTitle.signOut, HomeSettingsRowTitle.deleteAccount]
        case .billing:
            return [HomeSettingsRowTitle.plan, HomeSettingsRowTitle.usage, HomeSettingsRowTitle.upgrade, HomeSettingsRowTitle.manageSubscription]
        case .referral:
            return [HomeSettingsRowTitle.inviteCode, HomeSettingsRowTitle.redeemInviteCode]
        case .general:
            return [
                HomeSettingsRowTitle.showInDock,
                HomeSettingsRowTitle.showInScreenRecordings,
                HomeSettingsRowTitle.showNotch,
                HomeSettingsRowTitle.shareAnonymousUsageData,
                HomeSettingsRowTitle.checkForUpdates,
                HomeSettingsRowTitle.replayWelcomeTour,
                HomeSettingsRowTitle.reportBug,
            ]
        case .language:
            return [HomeSettingsRowTitle.appLanguage]
        case .voice:
            return [
                HomeSettingsRowTitle.voiceEngine,
                HomeSettingsRowTitle.replyModel,
                HomeSettingsRowTitle.speakerVoice,
                HomeSettingsRowTitle.alwaysListening,
                HomeSettingsRowTitle.speechSpeed,
            ]
        case .microphone:
            return [HomeSettingsRowTitle.microphoneAccess, HomeSettingsRowTitle.inputDevice, HomeSettingsRowTitle.inputLevel]
        case .dictation:
            return [
                HomeSettingsRowTitle.dictationLanguage,
                HomeSettingsRowTitle.cleanUpDictatedText,
                HomeSettingsRowTitle.personalDictionary,
                HomeSettingsRowTitle.dictationShortcut,
            ]
        case .shortcuts:
            return [
                HomeSettingsRowTitle.pushToTalk,
                HomeSettingsRowTitle.typeToDeskbuddy,
                HomeSettingsRowTitle.dictationShortcut,
                HomeSettingsRowTitle.stopAndDismiss,
                HomeSettingsRowTitle.resetShortcutsToDefaults,
            ]
        case .cursor:
            return [HomeSettingsRowTitle.keepCursorOnScreen, HomeSettingsRowTitle.cursorColor]
        case .agents:
            return [
                HomeSettingsRowTitle.agentFolder,
                HomeSettingsRowTitle.speakJobUpdates,
                HomeSettingsRowTitle.showUpdatesBesideCursor,
                HomeSettingsRowTitle.suggestAgentTasks,
                HomeSettingsRowTitle.backgroundJobModel,
                HomeSettingsRowTitle.screenTakeoverModel,
                HomeSettingsRowTitle.whatAgentsCanReach,
            ]
        case .routines:
            return [HomeSettingsRowTitle.scheduledRoutines]
        case .memory:
            return [HomeSettingsRowTitle.rememberThingsAboutMe, HomeSettingsRowTitle.clearMemory]
        case .integrations:
            return [HomeSettingsRowTitle.connectedApps, HomeSettingsRowTitle.customConnectors, HomeSettingsRowTitle.browserConnection]
        case .developer:
            return [
                HomeSettingsRowTitle.harnessModelOverride,
                HomeSettingsRowTitle.harnessExecutablePath,
                HomeSettingsRowTitle.bunExecutablePath,
                HomeSettingsRowTitle.restartAgentHelper,
                HomeSettingsRowTitle.takeoverModelOverride,
                HomeSettingsRowTitle.resetOnboarding,
                HomeSettingsRowTitle.resetAllSettings,
                HomeSettingsRowTitle.hideDeveloperSettings,
            ]
        }
    }
}

/// Every row title shown on a page built by the home lane (plus the main
/// rows of provider pages). `String(localized:)` so the L10n lane extracts
/// them and the search index matches what the user actually sees.
nonisolated enum HomeSettingsRowTitle {
    // Account, billing, referral (provider pages)
    static let signIn = String(localized: "Sign in")
    static let signOut = String(localized: "Sign out")
    static let deleteAccount = String(localized: "Delete account")
    static let plan = String(localized: "Plan")
    static let usage = String(localized: "Usage")
    static let upgrade = String(localized: "Upgrade")
    static let manageSubscription = String(localized: "Manage subscription")
    static let inviteCode = String(localized: "Invite code")
    static let redeemInviteCode = String(localized: "Redeem an invite code")

    // General
    static let showInDock = String(localized: "Show in Dock")
    static let showInScreenRecordings = String(localized: "Show in screen recordings")
    static let showNotch = String(localized: "Show the notch")
    static let shareAnonymousUsageData = String(localized: "Share anonymous usage data")
    static let checkForUpdates = String(localized: "Check for updates")
    static let replayWelcomeTour = String(localized: "Replay the welcome tour")
    static let reportBug = String(localized: "Report a bug")

    // Language
    static let appLanguage = String(localized: "App language")

    // Voice
    static let voiceEngine = String(localized: "Voice engine")
    static let replyModel = String(localized: "Reply model")
    static let speakerVoice = String(localized: "Speaker voice")
    static let alwaysListening = String(localized: "Always listening")
    static let speechSpeed = String(localized: "Speech speed")

    // Microphone
    static let microphoneAccess = String(localized: "Microphone access")
    static let inputDevice = String(localized: "Input device")
    static let inputLevel = String(localized: "Input level")

    // Dictation
    static let dictationLanguage = String(localized: "Dictation language")
    static let cleanUpDictatedText = String(localized: "Clean up dictated text")
    static let personalDictionary = String(localized: "Personal dictionary")
    static let dictationShortcut = String(localized: "Dictation shortcut")

    // Shortcuts
    static let pushToTalk = String(localized: "Push to talk")
    static let typeToDeskbuddy = String(localized: "Type to Deskbuddy")
    static let stopAndDismiss = String(localized: "Stop and dismiss")
    static let resetShortcutsToDefaults = String(localized: "Reset shortcuts to defaults")

    // Cursor
    static let keepCursorOnScreen = String(localized: "Keep the cursor on screen")
    static let cursorColor = String(localized: "Cursor color")

    // Agents
    static let agentFolder = String(localized: "Agent folder")
    static let alwaysApproveFileUploads = String(localized: "Always approve file uploads")
    static let speakJobUpdates = String(localized: "Speak when a job starts or finishes")
    static let showUpdatesBesideCursor = String(localized: "Show updates beside the cursor")
    static let suggestAgentTasks = String(localized: "Suggest agent tasks")
    static let backgroundJobModel = String(localized: "Background job model")
    static let screenTakeoverModel = String(localized: "Screen takeover model")
    static let whatAgentsCanReach = String(localized: "What agents can reach")

    // Routines, memory, integrations (provider pages)
    static let scheduledRoutines = String(localized: "Scheduled routines")
    static let rememberThingsAboutMe = String(localized: "Remember things about me")
    static let clearMemory = String(localized: "Clear memory")
    static let connectedApps = String(localized: "Connected apps")
    static let customConnectors = String(localized: "Custom connectors")
    static let browserConnection = String(localized: "Browser")

    // Developer
    static let harnessModelOverride = String(localized: "Harness model")
    static let harnessExecutablePath = String(localized: "Harness executable")
    static let bunExecutablePath = String(localized: "Bun executable")
    static let restartAgentHelper = String(localized: "Restart the agent helper")
    static let takeoverModelOverride = String(localized: "Takeover model")
    static let resetOnboarding = String(localized: "Reset onboarding")
    static let resetAllSettings = String(localized: "Reset all settings")
    static let hideDeveloperSettings = String(localized: "Hide developer settings")
}

// MARK: - Sidebar

nonisolated enum HomeSettingsSidebarGroup: String, CaseIterable {
    case personal
    case deskbuddy
    /// "Internal" (developer tools). Not named `internal`, which is a keyword.
    case internalTools

    var title: String {
        switch self {
        case .personal: return String(localized: "Personal")
        case .deskbuddy: return String(localized: "Deskbuddy")
        case .internalTools: return String(localized: "Internal")
        }
    }

    /// Sidebar order inside the group (the page enum's order).
    var pagesInSidebarOrder: [HomeSettingsPage] {
        HomeSettingsPage.allCases.filter { $0.sidebarGroup == self }
    }
}

nonisolated struct HomeSettingsSidebarSection: Equatable {
    let group: HomeSettingsSidebarGroup
    let pages: [HomeSettingsPage]
}

/// Which pages the sidebar shows right now: provider pages need a provider,
/// Developer needs the developer flag (or a DEBUG build).
nonisolated struct HomeSettingsPageAvailability: Equatable {
    var providerBackedPagesWithProviders: Set<HomeSettingsPage>
    var isDeveloperPageVisible: Bool
    /// The Agents page's "What agents can reach" block comes from a provider too.
    var hasAgentPermissionsSection: Bool

    init(
        providerBackedPagesWithProviders: Set<HomeSettingsPage> = [],
        isDeveloperPageVisible: Bool = false,
        hasAgentPermissionsSection: Bool = false
    ) {
        self.providerBackedPagesWithProviders = providerBackedPagesWithProviders
        self.isDeveloperPageVisible = isDeveloperPageVisible
        self.hasAgentPermissionsSection = hasAgentPermissionsSection
    }

    func isPageVisible(_ page: HomeSettingsPage) -> Bool {
        if page == .developer {
            return isDeveloperPageVisible
        }
        if page.isProviderBacked {
            return providerBackedPagesWithProviders.contains(page)
        }
        return true
    }

    var visibleSidebarSections: [HomeSettingsSidebarSection] {
        HomeSettingsSidebarGroup.allCases.compactMap { sidebarGroup in
            let visiblePagesInGroup = sidebarGroup.pagesInSidebarOrder.filter { isPageVisible($0) }
            guard !visiblePagesInGroup.isEmpty else { return nil }
            return HomeSettingsSidebarSection(group: sidebarGroup, pages: visiblePagesInGroup)
        }
    }

    /// The page to actually show for a request: a hidden or missing page
    /// falls back to General, which is always there.
    func resolvedPage(forRequestedPage requestedPage: HomeSettingsPage?) -> HomeSettingsPage {
        guard let requestedPage, isPageVisible(requestedPage) else { return .general }
        return requestedPage
    }

    func searchableRowTitles(on page: HomeSettingsPage) -> [String] {
        guard page == .agents, !hasAgentPermissionsSection else { return page.searchableRowTitles }
        return page.searchableRowTitles.filter { $0 != HomeSettingsRowTitle.whatAgentsCanReach }
    }
}

// MARK: - Search

nonisolated struct HomeSettingsSearchResult: Equatable {
    let page: HomeSettingsPage
    /// True when the query matched the page's own title.
    let pageTitleMatches: Bool
    /// The page's rows whose titles match, in the page's order.
    let matchingRowTitles: [String]
}

nonisolated enum HomeSettingsSearch {
    /// Case- and accent-insensitive words of the query. Empty means "not searching".
    static func queryTokens(from rawQuery: String) -> [String] {
        rawQuery
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .map(foldedForMatching)
    }

    /// Every word of the query has to appear in the title (in any order).
    static func title(_ candidateTitle: String, matchesQueryTokens queryTokens: [String]) -> Bool {
        guard !queryTokens.isEmpty else { return false }
        let foldedCandidateTitle = foldedForMatching(candidateTitle)
        return queryTokens.allSatisfy { foldedCandidateTitle.contains($0) }
    }

    /// A row matches when every word appears in the row title or its page's
    /// title, and at least one word is in the row title itself. That way
    /// "voice speed" finds Voice → "Speech speed" the way people think of it,
    /// while "voice" alone doesn't list every row of the Voice page.
    static func rowTitle(_ rowTitle: String, onPageTitled pageTitle: String, matchesQueryTokens queryTokens: [String]) -> Bool {
        guard !queryTokens.isEmpty else { return false }
        let foldedRowTitle = foldedForMatching(rowTitle)
        let foldedPageTitle = foldedForMatching(pageTitle)
        let everyTokenIsFound = queryTokens.allSatisfy { foldedRowTitle.contains($0) || foldedPageTitle.contains($0) }
        let someTokenIsInRowTitle = queryTokens.contains { foldedRowTitle.contains($0) }
        return everyTokenIsFound && someTokenIsInRowTitle
    }

    /// Visible pages whose title or rows match, in sidebar order. An empty
    /// query returns no results (the sidebar shows its normal list instead).
    static func results(forQuery rawQuery: String, availability: HomeSettingsPageAvailability) -> [HomeSettingsSearchResult] {
        let queryTokens = queryTokens(from: rawQuery)
        guard !queryTokens.isEmpty else { return [] }

        var searchResults: [HomeSettingsSearchResult] = []
        for sidebarSection in availability.visibleSidebarSections {
            for page in sidebarSection.pages {
                let pageTitleMatches = title(page.title, matchesQueryTokens: queryTokens)
                let matchingRowTitles = availability.searchableRowTitles(on: page).filter {
                    rowTitle($0, onPageTitled: page.title, matchesQueryTokens: queryTokens)
                }
                if pageTitleMatches || !matchingRowTitles.isEmpty {
                    searchResults.append(HomeSettingsSearchResult(
                        page: page,
                        pageTitleMatches: pageTitleMatches,
                        matchingRowTitles: matchingRowTitles
                    ))
                }
            }
        }
        return searchResults
    }

    private static func foldedForMatching(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

// MARK: - Deep links

/// Where a `deskbuddy://settings[/<page>[/<anchor>]]` link points. `page` is
/// nil for a bare settings link or an unknown page name (the window still
/// opens, on its current page).
nonisolated struct HomeSettingsDeepLinkTarget: Equatable {
    let page: HomeSettingsPage?
    /// Sub-section inside the page, e.g. `browser` or `customConnectors` on
    /// Integrations. Passed through for the page that understands it.
    let anchor: String?
}

nonisolated enum HomeSettingsDeepLink {
    static let urlScheme = "deskbuddy"
    static let settingsHost = "settings"

    /// Older links and section names that open a page other than their own name.
    private static let pageAliases: [String: (page: HomeSettingsPage, anchor: String?)] = [
        "browser": (.integrations, "browser"),
        "customconnectors": (.integrations, "customConnectors"),
        "custom-connectors": (.integrations, "customConnectors"),
        "connectors": (.integrations, "customConnectors"),
        "plan": (.billing, nil),
        "subscription": (.billing, nil),
        "invite": (.referral, nil),
        "keyboard": (.shortcuts, nil),
        "hotkeys": (.shortcuts, nil),
        "mic": (.microphone, nil),
        "jobs": (.agents, nil),
    ]

    /// Nil when the URL is not a Deskbuddy settings link at all.
    static func target(from url: URL) -> HomeSettingsDeepLinkTarget? {
        guard url.scheme?.lowercased() == urlScheme else { return nil }

        // `deskbuddy://settings/voice` has host "settings" and path "/voice";
        // `deskbuddy:settings/voice` has no host and path "settings/voice".
        var pathSegments = url.path
            .split(separator: "/")
            .map { String($0) }
            .filter { !$0.isEmpty }
        if let urlHost = url.host, !urlHost.isEmpty {
            guard urlHost.lowercased() == settingsHost else { return nil }
        } else {
            guard pathSegments.first?.lowercased() == settingsHost else { return nil }
            pathSegments.removeFirst()
        }

        guard let pageSegment = pathSegments.first else {
            return HomeSettingsDeepLinkTarget(page: nil, anchor: nil)
        }
        let explicitAnchor = pathSegments.count > 1 ? pathSegments[1] : url.fragment

        let normalizedPageSegment = pageSegment.lowercased()
        if let directPage = HomeSettingsPage(rawValue: normalizedPageSegment) {
            return HomeSettingsDeepLinkTarget(page: directPage, anchor: explicitAnchor)
        }
        if let pageAlias = pageAliases[normalizedPageSegment] {
            return HomeSettingsDeepLinkTarget(page: pageAlias.page, anchor: explicitAnchor ?? pageAlias.anchor)
        }
        return HomeSettingsDeepLinkTarget(page: nil, anchor: nil)
    }

    static func url(for page: HomeSettingsPage) -> URL {
        URL(string: "\(urlScheme)://\(settingsHost)/\(page.rawValue)")!
    }
}

// MARK: - Build info footer

nonisolated enum HomeBuildInfo {
    /// "Deskbuddy 1.2 (34)". Missing values (unbundled runs) read as "dev".
    static func footerLabel(shortVersion: String?, buildNumber: String?) -> String {
        let trimmedShortVersion = shortVersion?.trimmingCharacters(in: .whitespaces) ?? ""
        let trimmedBuildNumber = buildNumber?.trimmingCharacters(in: .whitespaces) ?? ""
        let displayedVersion = trimmedShortVersion.isEmpty ? "dev" : trimmedShortVersion
        guard !trimmedBuildNumber.isEmpty, trimmedBuildNumber != trimmedShortVersion else {
            return "Deskbuddy \(displayedVersion)"
        }
        return "Deskbuddy \(displayedVersion) (\(trimmedBuildNumber))"
    }

    static func footerLabel(infoDictionary: [String: Any]?) -> String {
        footerLabel(
            shortVersion: infoDictionary?["CFBundleShortVersionString"] as? String,
            buildNumber: infoDictionary?["CFBundleVersion"] as? String
        )
    }
}
