//
//  HomeWindowManager.swift
//  leanring-buddy
//
//  The Home window ("Deskbuddy"): one normal titled window with the settings
//  sidebar and the selected page. At most one window; asking again brings it
//  to the front on the requested page. Other features plug their pages in
//  through `HomeSettingsPageProviders`; a page without a provider is hidden.
//

import AppKit
import Combine
import SwiftUI

/// Views for pages built by other features. Filled by the integrator.
struct HomeSettingsPageProviders {
    var account: (() -> AnyView)?
    var billing: (() -> AnyView)?
    var referral: (() -> AnyView)?
    var routines: (() -> AnyView)?
    var memory: (() -> AnyView)?
    var integrations: (() -> AnyView)?
    /// "What agents can reach" block inside the Agents page.
    var agentPermissions: (() -> AnyView)?

    func pageProvider(for page: HomeSettingsPage) -> (() -> AnyView)? {
        switch page {
        case .account: return account
        case .billing: return billing
        case .referral: return referral
        case .routines: return routines
        case .memory: return memory
        case .integrations: return integrations
        case .general, .language, .voice, .microphone, .dictation, .shortcuts,
             .cursor, .agents, .developer:
            return nil
        }
    }

    var providerBackedPagesWithProviders: Set<HomeSettingsPage> {
        Set(HomeSettingsPage.allCases.filter { $0.isProviderBacked && pageProvider(for: $0) != nil })
    }
}

/// App-level actions some rows trigger. A nil action hides its row (Check
/// for updates) or falls back to a built-in behaviour (noted per action).
struct HomeSettingsActions {
    /// "Check for updates" on General. Hidden when nil.
    var checkForUpdates: (() -> Void)?
    /// "Report a bug" on General. Nil opens the GitHub issues page.
    var reportBug: (() -> Void)?
    /// "Replay the welcome tour" on General. Nil calls `CompanionManager.replayOnboarding()`.
    var replayWelcomeTour: (() -> Void)?
}

/// Shared between the manager (which opens pages) and the window's views.
@MainActor
final class HomeWindowNavigationModel: ObservableObject {
    @Published var selectedPage: HomeSettingsPage = .general
    @Published var searchQuery: String = ""
    /// Sub-section from a deep link (e.g. `browser`), for pages that understand it.
    @Published var selectedAnchor: String?
    @Published var pageProviders: HomeSettingsPageProviders
    @Published var actions: HomeSettingsActions

    init(pageProviders: HomeSettingsPageProviders, actions: HomeSettingsActions) {
        self.pageProviders = pageProviders
        self.actions = actions
    }

    func availability(isDeveloperPageVisible: Bool) -> HomeSettingsPageAvailability {
        HomeSettingsPageAvailability(
            providerBackedPagesWithProviders: pageProviders.providerBackedPagesWithProviders,
            isDeveloperPageVisible: isDeveloperPageVisible,
            hasAgentPermissionsSection: pageProviders.agentPermissions != nil
        )
    }
}

@MainActor
final class HomeWindowManager: NSObject, NSWindowDelegate {
    private let companionManager: CompanionManager
    private let settingsStore: HomeSettingsStore
    private let navigationModel: HomeWindowNavigationModel
    private var homeWindow: NSWindow?

    /// Fires with the page each time the window shows one (analytics).
    var onPageShown: ((HomeSettingsPage) -> Void)?
    private var selectedPageCancellable: AnyCancellable?

    init(
        companionManager: CompanionManager,
        pageProviders: HomeSettingsPageProviders = HomeSettingsPageProviders(),
        actions: HomeSettingsActions = HomeSettingsActions(),
        settingsStore: HomeSettingsStore? = nil
    ) {
        self.companionManager = companionManager
        // Optional rather than defaulted: default arguments are evaluated
        // outside the main actor, and `shared` is main-actor isolated.
        self.settingsStore = settingsStore ?? HomeSettingsStore.shared
        self.navigationModel = HomeWindowNavigationModel(pageProviders: pageProviders, actions: actions)
        super.init()

        selectedPageCancellable = navigationModel.$selectedPage
            .removeDuplicates()
            .sink { [weak self] newlySelectedPage in
                guard let self, self.homeWindow != nil else { return }
                self.onPageShown?(newlySelectedPage)
            }
    }

    /// Can be set after creation (e.g. once other features exist); an open
    /// window updates its sidebar right away.
    var pageProviders: HomeSettingsPageProviders {
        get { navigationModel.pageProviders }
        set { navigationModel.pageProviders = newValue }
    }

    var actions: HomeSettingsActions {
        get { navigationModel.actions }
        set { navigationModel.actions = newValue }
    }

    var isWindowVisible: Bool {
        homeWindow?.isVisible ?? false
    }

    /// Opens (or focuses) the window. Nil keeps the current page; a hidden
    /// page (no provider, developer off) falls back to General.
    func show(page requestedPage: HomeSettingsPage? = nil, anchor: String? = nil) {
        let currentAvailability = navigationModel.availability(isDeveloperPageVisible: settingsStore.isDeveloperPageVisible)
        let wasAlreadyOpen = homeWindow != nil
        let previouslySelectedPage = navigationModel.selectedPage
        if let requestedPage {
            navigationModel.searchQuery = ""
            navigationModel.selectedAnchor = anchor
            navigationModel.selectedPage = currentAvailability.resolvedPage(forRequestedPage: requestedPage)
        } else if !currentAvailability.isPageVisible(navigationModel.selectedPage) {
            navigationModel.selectedPage = .general
        }

        let windowToShow = homeWindow ?? makeHomeWindow()
        homeWindow = windowToShow

        // A menu bar app has to activate itself for a regular window to come
        // to the front and take typing.
        NSApp.activate()
        windowToShow.makeKeyAndOrderFront(nil)

        // The sink reports page changes in an open window. A window that was
        // just created, or an open one asked for the page it already shows,
        // publishes nothing there, so report those here.
        if !wasAlreadyOpen || navigationModel.selectedPage == previouslySelectedPage {
            onPageShown?(navigationModel.selectedPage)
        }
    }

    /// Handles `deskbuddy://settings[/<page>[/<anchor>]]`. Returns false for
    /// any other URL so the caller can route it elsewhere.
    @discardableResult
    func show(deepLinkURL: URL) -> Bool {
        guard let deepLinkTarget = HomeSettingsDeepLink.target(from: deepLinkURL) else { return false }
        show(page: deepLinkTarget.page, anchor: deepLinkTarget.anchor)
        return true
    }

    func close() {
        homeWindow?.close()
    }

    private func makeHomeWindow() -> NSWindow {
        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.title = String(localized: "Deskbuddy")
        newWindow.titlebarAppearsTransparent = true
        newWindow.isReleasedWhenClosed = false
        newWindow.minSize = NSSize(width: 720, height: 480)
        newWindow.level = .normal
        newWindow.appearance = NSAppearance(named: .darkAqua)
        newWindow.backgroundColor = NSColor(DS.Colors.background)
        newWindow.delegate = self
        newWindow.contentView = NSHostingView(rootView: HomeWindowRootView(
            companionManager: companionManager,
            settingsStore: settingsStore,
            navigationModel: navigationModel
        ))
        newWindow.center()
        // Remembers size and position across launches (after center(), so a
        // saved frame wins over the centred default).
        newWindow.setFrameAutosaveName("DeskbuddyHomeWindow")
        settingsStore.registerWindowForScreenRecordingVisibility(newWindow)
        return newWindow
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow, closingWindow === homeWindow else { return }
        // Dropping the hosting view ends every page's onDisappear, which is
        // what stops the microphone meter if the Microphone page was open.
        closingWindow.contentView = nil
        homeWindow = nil
    }
}
