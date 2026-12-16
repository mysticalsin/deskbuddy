//
//  leanring_buddyApp.swift
//  leanring-buddy
//
//  Menu bar-only companion app. No dock icon, no main window — just an
//  always-available status item in the macOS menu bar. Clicking the icon
//  opens a floating panel with companion voice controls.
//

import ServiceManagement
import SwiftUI

@main
struct leanring_buddyApp: App {
    @NSApplicationDelegateAdaptor(CompanionAppDelegate.self) var appDelegate

    var body: some Scene {
        // The app lives entirely in the menu bar panel managed by the AppDelegate.
        // This empty Settings scene satisfies SwiftUI's requirement for at least
        // one scene but is never shown (LSUIElement=true removes the app menu).
        Settings {
            EmptyView()
        }
    }
}

/// Manages the companion lifecycle: creates the menu bar panel and starts
/// the companion voice pipeline on launch.
@MainActor
final class CompanionAppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarPanelManager: MenuBarPanelManager?
    private let companionManager = CompanionManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("🎯 Clicky: Starting...")
        print("🎯 Clicky: Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown")")

        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 0])

        // Registers the Settings defaults and applies "Show in Dock" before
        // any window exists.
        HomeSettingsStore.shared.applyLaunchSettings()

        ClickyAnalytics.configure()
        ClickyAnalytics.trackAppOpened()

        // Restores a saved sign-in (and its worker access token) before any
        // worker request goes out.
        _ = AuthManager.shared

        menuBarPanelManager = MenuBarPanelManager(companionManager: companionManager)
        companionManager.start()
        if companionManager.onboardingCoordinator.needsOnboarding {
            // First run: the guided tour replaces the panel's start button.
            companionManager.beginGuidedOnboarding()
        } else if !companionManager.hasCompletedOnboarding || !companionManager.allPermissionsGranted {
            // Onboarded before, but a permission was revoked: the panel shows what to fix.
            menuBarPanelManager?.showPanelOnLaunch()
        }
        registerAsLoginItemIfNeeded()
        // The one and only updater (Sparkle 2); stays off without a feed URL and key.
        UpdateController.shared.start()
    }

    /// Handles `deskbuddy://` links, e.g. the sign-in link from the email
    /// code message, which carries the code for finishing sign-in.
    func application(_ application: NSApplication, open urls: [URL]) {
        for openedURL in urls {
            if AuthManager.shared.handleOpenURL(openedURL) { continue }
            // deskbuddy://lesson/sample/<turbofan|lru> opens a bundled live lesson.
            if companionManager.handleLessonDeepLink(openedURL) { continue }
            // deskbuddy://settings/<page> (the browser extension's "Open Deskbuddy"
            // uses settings/browser; the paywall uses settings/billing).
            if companionManager.handleSettingsDeepLink(openedURL) { continue }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        companionManager.stop()
    }

    /// Registers the app as a login item so it launches automatically on
    /// startup. Uses SMAppService which shows the app in System Settings >
    /// General > Login Items, letting the user toggle it off if they want.
    private func registerAsLoginItemIfNeeded() {
        let loginItemService = SMAppService.mainApp
        if loginItemService.status != .enabled {
            do {
                try loginItemService.register()
                print("🎯 Clicky: Registered as login item")
            } catch {
                print("⚠️ Clicky: Failed to register as login item: \(error)")
            }
        }
    }
}
