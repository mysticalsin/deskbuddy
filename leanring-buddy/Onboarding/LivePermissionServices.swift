//
//  LivePermissionServices.swift
//  leanring-buddy
//
//  The real TCC side of onboarding: reads each permission's status
//  (`LivePermissionStatusProbe`), triggers the system request, opens the
//  exact System Settings pane, and relaunches the app (Screen Recording is
//  often only seen by a fresh process). The step machine in
//  OnboardingModels.swift stays free of these APIs so it can be tested.
//

import AppKit
import AVFoundation
import ScreenCaptureKit

/// Reads live permission status. `nonisolated` because every API used here
/// is a thread-safe status read, and the protocol is used from pure code.
nonisolated struct LivePermissionStatusProbe: PermissionStatusProbing {
    /// The key `CompanionManager` already uses for the test screenshot result.
    static let screenContentGrantedUserDefaultsKey = "hasScreenContentPermission"

    func currentStatus(of permissionKind: PermissionKind) -> PermissionAuthorizationStatus {
        switch permissionKind {
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        case .screenRecording:
            // macOS only answers yes/no here; whether the one-time alert was
            // already used is tracked by the flow (`requestedPermissionKinds`).
            return CGPreflightScreenCaptureAccess() ? .granted : .notDetermined
        case .screenContent:
            return UserDefaults.standard.bool(forKey: LivePermissionStatusProbe.screenContentGrantedUserDefaultsKey) ? .granted : .notDetermined
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .notDetermined
        }
    }
}

/// How a request was presented, so the coordinator knows whether to attach
/// the floating guide to System Settings.
enum PermissionRequestOutcome: Equatable {
    case alreadyGranted
    case presentedSystemPrompt
    case openedSystemSettings
    /// The test screenshot came back with real pixels.
    case testCaptureSucceeded
    case testCaptureFailed
}

@MainActor
enum LivePermissionRequester {
    /// Asks macOS for a permission. Accessibility and Screen Recording reuse
    /// `WindowPositionManager`, which shows the system alert once per launch
    /// and then opens Settings, so the old panel and onboarding share state.
    static func requestAccess(for permissionKind: PermissionKind) async -> PermissionRequestOutcome {
        switch permissionKind {
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                return .alreadyGranted
            case .notDetermined:
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                return .presentedSystemPrompt
            default:
                openSystemSettings(for: .microphone)
                return .openedSystemSettings
            }
        case .screenRecording:
            return outcome(from: WindowPositionManager.requestScreenRecordingPermission())
        case .accessibility:
            return outcome(from: WindowPositionManager.requestAccessibilityPermission())
        case .screenContent:
            let didCaptureRealPixels = await takeTestScreenshot()
            if didCaptureRealPixels {
                UserDefaults.standard.set(true, forKey: LivePermissionStatusProbe.screenContentGrantedUserDefaultsKey)
                return .testCaptureSucceeded
            }
            return .testCaptureFailed
        }
    }

    private static func outcome(from presentationDestination: PermissionRequestPresentationDestination) -> PermissionRequestOutcome {
        switch presentationDestination {
        case .alreadyGranted: return .alreadyGranted
        case .systemPrompt: return .presentedSystemPrompt
        case .systemSettings: return .openedSystemSettings
        }
    }

    /// One small ScreenCaptureKit capture of the first display. The first
    /// call is what makes macOS show its own screen-content confirmation, and
    /// a non-empty image proves capture really works for this process.
    private static func takeTestScreenshot() async -> Bool {
        do {
            let shareableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let firstDisplay = shareableContent.displays.first else { return false }
            let displayFilter = SCContentFilter(display: firstDisplay, excludingWindows: [])
            let streamConfiguration = SCStreamConfiguration()
            streamConfiguration.width = 320
            streamConfiguration.height = 240
            let capturedImage = try await SCScreenshotManager.captureImage(contentFilter: displayFilter, configuration: streamConfiguration)
            return capturedImage.width > 0 && capturedImage.height > 0
        } catch {
            print("⚠️ Onboarding: test screenshot failed: \(error)")
            return false
        }
    }

    static func openSystemSettings(for privacyPane: SystemSettingsPrivacyPane) {
        guard let deepLinkURL = privacyPane.deepLinkURL else { return }
        NSWorkspace.shared.open(deepLinkURL)
    }

    static func revealAppBundleInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Quits and reopens Deskbuddy. A detached `sh` waits (up to 30 s) for
    /// this process to exit, then `open`s the bundle, so the new process does
    /// not collide with the old one's single-instance state.
    static func relaunchApplication() {
        let relaunchScript = """
        attempt=0
        while kill -0 "$1" 2>/dev/null; do
          attempt=$((attempt + 1))
          [ "$attempt" -lt 300 ] || exit 1
          sleep 0.1
        done
        exec /usr/bin/open "$2"
        """
        let relaunchProcess = Process()
        relaunchProcess.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunchProcess.arguments = [
            "-c", relaunchScript,
            "deskbuddy-relaunch",
            String(ProcessInfo.processInfo.processIdentifier),
            Bundle.main.bundleURL.path,
        ]
        do {
            try relaunchProcess.run()
        } catch {
            print("⚠️ Onboarding: could not start the relaunch helper: \(error)")
            return
        }
        NSApp.terminate(nil)
    }
}
