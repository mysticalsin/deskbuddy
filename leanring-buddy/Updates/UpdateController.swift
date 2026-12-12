//
//  UpdateController.swift
//  leanring-buddy
//
//  Owns the Sparkle 2 updater. It only starts when the bundle has an https
//  feed URL (`SUFeedURL`) and an EdDSA public key (`SUPublicEDKey`); a
//  developer build without them publishes `updatesUnavailableReason`
//  instead. All Sparkle code sits behind `#if canImport(Sparkle)` so the
//  app still compiles where the package is not resolved.
//

import AppKit
import Combine
import Foundation
import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    /// True while a manual check is allowed (updater running and idle).
    @Published private(set) var canCheckForUpdates = false
    /// Mirrors Sparkle's scheduled-check setting.
    @Published private(set) var automaticallyChecksForUpdates = false
    /// Why updates are off in this build, or nil when the updater runs.
    @Published private(set) var updatesUnavailableReason: String?
    @Published private(set) var lastUpdateCheckDate: Date?
    /// Version found by a scheduled (background) check that still waits for
    /// the user, so the panel or the notch can show "Update available".
    @Published private(set) var availableUpdateVersion: String?

    #if canImport(Sparkle)
    private var sparkleUpdaterController: SPUStandardUpdaterController?
    private var sparkleDelegateBridge: SparkleUpdaterDelegateBridge?
    private var canCheckForUpdatesObservation: AnyCancellable?
    #endif

    private init() {}

    /// Short status for diagnostics ("running", or the reason it is off).
    var updatesStatusDescription: String {
        updatesUnavailableReason ?? "Sparkle running, automatic checks \(automaticallyChecksForUpdates ? "on" : "off")"
    }

    /// Starts the updater once at launch. Safe to call again; a running
    /// updater is left alone.
    func start() {
        #if canImport(Sparkle)
        guard sparkleUpdaterController == nil else { return }

        let feedConfigurationStatus = UpdateFeedConfiguration.evaluate(
            feedURLString: AppBundleConfiguration.sparkleFeedURL,
            publicEDKey: AppBundleConfiguration.sparklePublicEDKey
        )
        guard case .ready(let feedURL, _) = feedConfigurationStatus else {
            if case .unavailable(let unavailableReason) = feedConfigurationStatus {
                markUnavailable(unavailableReason)
            }
            return
        }

        let delegateBridge = SparkleUpdaterDelegateBridge(feedURLString: feedURL.absoluteString, updateController: self)
        let updaterController = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: delegateBridge,
            userDriverDelegate: delegateBridge
        )
        do {
            try updaterController.updater.start()
        } catch {
            markUnavailable(.updaterFailedToStart(errorDescription: error.localizedDescription))
            return
        }

        sparkleDelegateBridge = delegateBridge
        sparkleUpdaterController = updaterController
        updatesUnavailableReason = nil
        automaticallyChecksForUpdates = updaterController.updater.automaticallyChecksForUpdates
        lastUpdateCheckDate = updaterController.updater.lastUpdateCheckDate
        // `canCheckForUpdates` is KVO-observable and flips to false while a
        // check or an update session is in progress.
        canCheckForUpdatesObservation = updaterController.updater
            .publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isCheckAllowed in
                self?.canCheckForUpdates = isCheckAllowed
            }
        #else
        markUnavailable(.sparkleNotLinked)
        #endif
    }

    /// User-initiated check. Sparkle shows its own "up to date" / "new
    /// version" window; the app is activated first because Deskbuddy is a
    /// menu bar app and the window would otherwise open behind others.
    func checkForUpdates() {
        #if canImport(Sparkle)
        guard let sparkleUpdaterController, canCheckForUpdates else { return }
        ClickyAnalytics.trackUpdateCheckRequested()
        NSApp.activate()
        sparkleUpdaterController.checkForUpdates(nil)
        #endif
    }

    func setAutomaticallyChecksForUpdates(_ isAutomaticCheckingEnabled: Bool) {
        #if canImport(Sparkle)
        guard let sparkleUpdaterController else { return }
        sparkleUpdaterController.updater.automaticallyChecksForUpdates = isAutomaticCheckingEnabled
        automaticallyChecksForUpdates = sparkleUpdaterController.updater.automaticallyChecksForUpdates
        #endif
    }

    /// Binding for a settings toggle.
    var automaticallyChecksForUpdatesBinding: Binding<Bool> {
        Binding(
            get: { self.automaticallyChecksForUpdates },
            set: { isAutomaticCheckingEnabled in self.setAutomaticallyChecksForUpdates(isAutomaticCheckingEnabled) }
        )
    }

    private func markUnavailable(_ unavailableReason: UpdateUnavailableReason) {
        updatesUnavailableReason = unavailableReason.userFacingMessage
        canCheckForUpdates = false
        print("ℹ️ Updates: \(unavailableReason.userFacingMessage)")
    }

    // MARK: - Sparkle callbacks (forwarded by the delegate bridge)

    fileprivate func updateCycleDidFinish() {
        #if canImport(Sparkle)
        lastUpdateCheckDate = sparkleUpdaterController?.updater.lastUpdateCheckDate
        #endif
    }

    fileprivate func scheduledUpdateFound(displayVersion: String) {
        availableUpdateVersion = displayVersion
    }

    fileprivate func updateReceivedUserAttention() {
        availableUpdateVersion = nil
    }
}

#if canImport(Sparkle)
/// Sparkle's delegate protocols are plain Objective-C protocols. Sparkle
/// calls them on the main thread, so the nonisolated entry points hop onto
/// the main actor with `assumeIsolated` and forward to `UpdateController`.
@MainActor
private final class SparkleUpdaterDelegateBridge: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private nonisolated let feedURLString: String
    private weak var updateController: UpdateController?

    init(feedURLString: String, updateController: UpdateController) {
        self.feedURLString = feedURLString
        self.updateController = updateController
    }

    /// Supplies the feed from `AppBundleConfiguration` so a UserDefaults
    /// override (staging feed) works; Info.plist alone would not allow that.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        feedURLString
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        MainActor.assumeIsolated {
            updateController?.updateCycleDidFinish()
        }
    }

    /// A menu bar app is rarely frontmost, so Sparkle asks for "gentle"
    /// reminders: scheduled updates are still shown by Sparkle, and the
    /// version is published for an in-app badge.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool {
        true
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !state.userInitiated else { return }
        let displayVersion = update.displayVersionString
        MainActor.assumeIsolated {
            updateController?.scheduledUpdateFound(displayVersion: displayVersion)
        }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated {
            updateController?.updateReceivedUserAttention()
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            updateController?.updateReceivedUserAttention()
        }
    }
}
#endif
