//
//  HomeSettingsStore.swift
//  leanring-buddy
//
//  The settings the Home window owns end to end (Show in Dock, Show in screen
//  recordings, microphone, cursor colour, voice speed, app language, agent
//  folder and agent toggles, analytics, developer flag). One shared,
//  published store so the pages and the code that applies each setting see
//  the same value. Keys and value rules live in `DeskbuddySettingsKeys.swift`.
//

import AppKit
import Combine
import Foundation
import SwiftUI

extension Notification.Name {
    /// Posted after the microphone choice changes, so capture engines can rebuild.
    static let deskbuddyMicrophoneSelectionDidChange = Notification.Name("deskbuddyMicrophoneSelectionDidChange")
}

@MainActor
final class HomeSettingsStore: ObservableObject {
    static let shared = HomeSettingsStore()

    @Published private(set) var isShownInDock: Bool
    @Published private(set) var isShownInScreenRecordings: Bool
    /// Nil = follow the macOS default input.
    @Published private(set) var microphoneDeviceUID: String?
    @Published private(set) var cursorColorHex: String
    @Published private(set) var voiceSpeed: Double
    @Published private(set) var appLanguageCode: String
    /// Nil = the default projects folder.
    @Published private(set) var agentWorkingDirectoryPath: String?
    @Published private(set) var isAgentVoiceAnnouncementsEnabled: Bool
    @Published private(set) var isAgentCursorTextAnnouncementsEnabled: Bool
    @Published private(set) var isProactiveSuggestionsEnabled: Bool
    @Published private(set) var isAlwaysApproveFileUploadsEnabled: Bool
    @Published private(set) var isAnalyticsEnabled: Bool
    @Published private(set) var isDeveloperSettingsFlagEnabled: Bool

    /// Windows that follow "Show in screen recordings". Weak so a closed
    /// window simply drops out.
    private let screenRecordingVisibilityWindows = NSHashTable<NSWindow>.weakObjects()
    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        DeskbuddySettingsKeys.registerDefaults(in: userDefaults)

        isShownInDock = userDefaults.bool(forKey: DeskbuddySettingsKeys.showInDock)
        isShownInScreenRecordings = userDefaults.bool(forKey: DeskbuddySettingsKeys.showInScreenRecordings)
        let storedMicrophoneDeviceUID = userDefaults.string(forKey: DeskbuddySettingsKeys.microphoneDeviceUID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        microphoneDeviceUID = (storedMicrophoneDeviceUID?.isEmpty ?? true) ? nil : storedMicrophoneDeviceUID
        cursorColorHex = DeskbuddyCursorColorPalette.storedHex(in: userDefaults)
        voiceSpeed = DeskbuddyVoiceSpeed.storedSpeed(in: userDefaults)
        appLanguageCode = userDefaults.string(forKey: DeskbuddySettingsKeys.appLanguageCode) ?? DeskbuddyAppLanguages.automaticCode
        let storedAgentWorkingDirectoryPath = userDefaults.string(forKey: DeskbuddySettingsKeys.agentWorkingDirectoryPath)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        agentWorkingDirectoryPath = (storedAgentWorkingDirectoryPath?.isEmpty ?? true) ? nil : storedAgentWorkingDirectoryPath
        isAgentVoiceAnnouncementsEnabled = userDefaults.bool(forKey: DeskbuddySettingsKeys.agentVoiceAnnouncements)
        isAgentCursorTextAnnouncementsEnabled = userDefaults.bool(forKey: DeskbuddySettingsKeys.agentCursorTextAnnouncements)
        isProactiveSuggestionsEnabled = userDefaults.bool(forKey: DeskbuddySettingsKeys.proactiveSuggestionsEnabled)
        isAlwaysApproveFileUploadsEnabled = userDefaults.bool(forKey: DeskbuddySettingsKeys.alwaysApproveFileUploads)
        isAnalyticsEnabled = userDefaults.bool(forKey: DeskbuddySettingsKeys.analyticsEnabled)
        isDeveloperSettingsFlagEnabled = userDefaults.bool(forKey: DeskbuddySettingsKeys.developerSettingsVisible)
    }

    // MARK: - Launch

    /// Call once at launch, before any window is created: registers the
    /// defaults (done by `init`) and applies the Dock setting.
    func applyLaunchSettings() {
        applyActivationPolicy()
    }

    // MARK: - General

    func setShownInDock(_ isShown: Bool) {
        isShownInDock = isShown
        userDefaults.set(isShown, forKey: DeskbuddySettingsKeys.showInDock)
        applyActivationPolicy()
        // Switching to accessory deactivates the app and drops our windows
        // behind others; bring the Settings window back to the front.
        NSApp.activate()
    }

    private func applyActivationPolicy() {
        NSApp.setActivationPolicy(isShownInDock ? .regular : .accessory)
    }

    func setShownInScreenRecordings(_ isShown: Bool) {
        isShownInScreenRecordings = isShown
        userDefaults.set(isShown, forKey: DeskbuddySettingsKeys.showInScreenRecordings)
        for registeredWindow in screenRecordingVisibilityWindows.allObjects {
            applyScreenRecordingVisibility(to: registeredWindow)
        }
    }

    /// The sharing type every Deskbuddy window should use: `.none` keeps it
    /// out of screen recordings and screen sharing, `.readOnly` lets them see it.
    var windowSharingType: NSWindow.SharingType {
        isShownInScreenRecordings ? .readOnly : .none
    }

    func applyScreenRecordingVisibility(to window: NSWindow) {
        window.sharingType = windowSharingType
    }

    /// Applies the setting now and again whenever it changes. Call once for
    /// each window or panel the app creates.
    func registerWindowForScreenRecordingVisibility(_ window: NSWindow) {
        screenRecordingVisibilityWindows.add(window)
        applyScreenRecordingVisibility(to: window)
    }

    func setAnalyticsEnabled(_ isEnabled: Bool) {
        isAnalyticsEnabled = isEnabled
        userDefaults.set(isEnabled, forKey: DeskbuddySettingsKeys.analyticsEnabled)
        ClickyAnalytics.setAnalyticsEnabled(isEnabled)
    }

    // MARK: - Microphone

    func setMicrophoneDeviceUID(_ newMicrophoneDeviceUID: String?) {
        let trimmedDeviceUID = newMicrophoneDeviceUID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDeviceUID = (trimmedDeviceUID?.isEmpty ?? true) ? nil : trimmedDeviceUID
        guard normalizedDeviceUID != microphoneDeviceUID else { return }
        microphoneDeviceUID = normalizedDeviceUID
        if let normalizedDeviceUID {
            userDefaults.set(normalizedDeviceUID, forKey: DeskbuddySettingsKeys.microphoneDeviceUID)
        } else {
            userDefaults.removeObject(forKey: DeskbuddySettingsKeys.microphoneDeviceUID)
        }
        NotificationCenter.default.post(name: .deskbuddyMicrophoneSelectionDidChange, object: nil)
    }

    // MARK: - Cursor and voice

    func setCursorColorHex(_ newCursorColorHex: String) {
        guard let normalizedHex = DeskbuddyCursorColorPalette.normalizedHex(newCursorColorHex) else { return }
        cursorColorHex = normalizedHex
        userDefaults.set(normalizedHex, forKey: DeskbuddySettingsKeys.cursorColorHex)
    }

    var cursorColor: Color {
        Self.color(fromHex: cursorColorHex)
    }

    /// For code that can't observe the store (overlay views built elsewhere).
    static var storedCursorColor: Color {
        color(fromHex: DeskbuddyCursorColorPalette.storedHex())
    }

    static func color(fromHex hex: String) -> Color {
        guard let rgbComponents = DeskbuddyCursorColorPalette.rgbComponents(ofHex: hex) else {
            return DS.Colors.overlayCursorBlue
        }
        return Color(red: rgbComponents.red, green: rgbComponents.green, blue: rgbComponents.blue)
    }

    func setVoiceSpeed(_ newVoiceSpeed: Double) {
        let clampedVoiceSpeed = DeskbuddyVoiceSpeed.clampedSpeed(newVoiceSpeed)
        voiceSpeed = clampedVoiceSpeed
        userDefaults.set(clampedVoiceSpeed, forKey: DeskbuddySettingsKeys.voiceSpeed)
    }

    // MARK: - App language

    /// Writes the per-app `AppleLanguages` override (or removes it for
    /// "automatic"). Foundation reads it at launch, so it applies after a relaunch.
    func setAppLanguageCode(_ chosenLanguageCode: String) {
        let validLanguageCode = DeskbuddyAppLanguages.supportedLanguageCodes.contains(chosenLanguageCode)
            ? chosenLanguageCode
            : DeskbuddyAppLanguages.automaticCode
        appLanguageCode = validLanguageCode
        userDefaults.set(validLanguageCode, forKey: DeskbuddySettingsKeys.appLanguageCode)
        if let appleLanguagesOverride = DeskbuddyAppLanguages.appleLanguagesOverride(forChosenCode: validLanguageCode) {
            userDefaults.set(appleLanguagesOverride, forKey: DeskbuddySettingsKeys.appleLanguages)
        } else {
            userDefaults.removeObject(forKey: DeskbuddySettingsKeys.appleLanguages)
        }
    }

    /// Starts a fresh copy of the app a moment after this one quits. A shell
    /// waits so the new copy doesn't overlap the old one's menu bar item and
    /// event taps; the bundle path is passed as an argument, never spliced
    /// into the script.
    func relaunchApplication() {
        let relaunchProcess = Process()
        relaunchProcess.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunchProcess.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        do {
            try relaunchProcess.run()
            NSApp.terminate(nil)
        } catch {
            print("⚠️ Deskbuddy: couldn't schedule the relaunch: \(error.localizedDescription)")
        }
    }

    // MARK: - Agents

    func setAgentWorkingDirectoryPath(_ newAgentWorkingDirectoryPath: String?) {
        let trimmedPath = newAgentWorkingDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPath = (trimmedPath?.isEmpty ?? true) ? nil : trimmedPath
        agentWorkingDirectoryPath = normalizedPath
        if let normalizedPath {
            userDefaults.set(normalizedPath, forKey: DeskbuddySettingsKeys.agentWorkingDirectoryPath)
        } else {
            userDefaults.removeObject(forKey: DeskbuddySettingsKeys.agentWorkingDirectoryPath)
        }
    }

    /// Where new jobs are created: the chosen folder when it still exists,
    /// otherwise `AgentJobsController`'s default.
    var resolvedAgentWorkingDirectoryURL: URL {
        DeskbuddyAgentWorkingDirectory.resolvedDirectoryURL(
            customPath: agentWorkingDirectoryPath,
            defaultDirectoryURL: Self.defaultAgentWorkingDirectoryURL
        )
    }

    static var defaultAgentWorkingDirectoryURL: URL {
        AgentHarnessProcess.deskbuddyApplicationSupportURL.appendingPathComponent("projects", isDirectory: true)
    }

    func setAgentVoiceAnnouncementsEnabled(_ isEnabled: Bool) {
        isAgentVoiceAnnouncementsEnabled = isEnabled
        userDefaults.set(isEnabled, forKey: DeskbuddySettingsKeys.agentVoiceAnnouncements)
    }

    func setAgentCursorTextAnnouncementsEnabled(_ isEnabled: Bool) {
        isAgentCursorTextAnnouncementsEnabled = isEnabled
        userDefaults.set(isEnabled, forKey: DeskbuddySettingsKeys.agentCursorTextAnnouncements)
    }

    func setProactiveSuggestionsEnabled(_ isEnabled: Bool) {
        isProactiveSuggestionsEnabled = isEnabled
        userDefaults.set(isEnabled, forKey: DeskbuddySettingsKeys.proactiveSuggestionsEnabled)
    }

    func setAlwaysApproveFileUploadsEnabled(_ isEnabled: Bool) {
        isAlwaysApproveFileUploadsEnabled = isEnabled
        userDefaults.set(isEnabled, forKey: DeskbuddySettingsKeys.alwaysApproveFileUploads)
    }

    // MARK: - Developer

    /// DEBUG builds always show the Developer page; release builds need the flag.
    var isDeveloperPageVisible: Bool {
        #if DEBUG
        return true
        #else
        return isDeveloperSettingsFlagEnabled
        #endif
    }

    func setDeveloperSettingsFlagEnabled(_ isEnabled: Bool) {
        isDeveloperSettingsFlagEnabled = isEnabled
        userDefaults.set(isEnabled, forKey: DeskbuddySettingsKeys.developerSettingsVisible)
    }

    /// Clears every preference in `keysClearedByResetAllSettings` and reloads
    /// this store. Other features re-read their keys on next use or launch;
    /// the caller tells the user a relaunch finishes the reset.
    func resetAllSettingsToDefaults() {
        for settingsKey in DeskbuddySettingsKeys.keysClearedByResetAllSettings {
            userDefaults.removeObject(forKey: settingsKey)
        }
        let reloadedStore = HomeSettingsStore(userDefaults: userDefaults)
        isShownInDock = reloadedStore.isShownInDock
        isShownInScreenRecordings = reloadedStore.isShownInScreenRecordings
        microphoneDeviceUID = reloadedStore.microphoneDeviceUID
        cursorColorHex = reloadedStore.cursorColorHex
        voiceSpeed = reloadedStore.voiceSpeed
        appLanguageCode = reloadedStore.appLanguageCode
        agentWorkingDirectoryPath = reloadedStore.agentWorkingDirectoryPath
        isAgentVoiceAnnouncementsEnabled = reloadedStore.isAgentVoiceAnnouncementsEnabled
        isAgentCursorTextAnnouncementsEnabled = reloadedStore.isAgentCursorTextAnnouncementsEnabled
        isProactiveSuggestionsEnabled = reloadedStore.isProactiveSuggestionsEnabled
        isAlwaysApproveFileUploadsEnabled = reloadedStore.isAlwaysApproveFileUploadsEnabled
        isAnalyticsEnabled = reloadedStore.isAnalyticsEnabled
        // Resetting removed the stored choice, so put the analytics SDK back in step with the default.
        ClickyAnalytics.setAnalyticsEnabled(reloadedStore.isAnalyticsEnabled)
        applyActivationPolicy()
        for registeredWindow in screenRecordingVisibilityWindows.allObjects {
            applyScreenRecordingVisibility(to: registeredWindow)
        }
        NotificationCenter.default.post(name: .deskbuddyMicrophoneSelectionDidChange, object: nil)
    }
}
