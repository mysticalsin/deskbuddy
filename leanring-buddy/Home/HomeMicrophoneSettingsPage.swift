//
//  HomeMicrophoneSettingsPage.swift
//  leanring-buddy
//
//  Microphone: permission state, the input device list (follows plug/unplug
//  while open) and a live level meter that runs only while this page is
//  visible. The choice is saved under `deskbuddy.microphoneDeviceUID`; an
//  unplugged choice falls back to the system default until it returns.
//

import AVFoundation
import AppKit
import SwiftUI

struct HomeMicrophoneSettingsPage: View {
    @ObservedObject var settingsStore: HomeSettingsStore

    @StateObject private var deviceProvider = MicrophoneDeviceProvider()
    @StateObject private var levelMonitor = MicrophoneLevelMonitor()
    @State private var microphoneAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)

    private static let microphonePrivacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!

    private var selectionResolution: MicrophoneSelectionResolution {
        MicrophoneDeviceCatalog.resolveSelection(
            savedDeviceUID: settingsStore.microphoneDeviceUID,
            availableDevices: deviceProvider.inputDevices
        )
    }

    var body: some View {
        SettingsPageScaffold(
            String(localized: "Microphone"),
            subtitle: String(localized: "Which microphone Deskbuddy listens to.")
        ) {
            if microphoneAuthorizationStatus != .authorized {
                SettingsGroup {
                    SettingsActionRow(
                        HomeSettingsRowTitle.microphoneAccess,
                        caption: microphoneAuthorizationStatus == .notDetermined
                            ? String(localized: "Deskbuddy needs your permission to hear you.")
                            : String(localized: "Access is off. Turn on Deskbuddy in System Settings → Privacy & Security → Microphone."),
                        buttonTitle: microphoneAuthorizationStatus == .notDetermined
                            ? String(localized: "Allow")
                            : String(localized: "Open System Settings"),
                        action: requestMicrophoneAccess
                    )
                }
            }

            SettingsGroup(HomeSettingsRowTitle.inputDevice) {
                HomeSettingsSelectableRow(
                    String(localized: "System default"),
                    caption: deviceProvider.systemDefaultInputDevice.map { String(localized: "Currently \($0.name)") },
                    isSelected: selectionResolution == .systemDefault
                ) {
                    settingsStore.setMicrophoneDeviceUID(nil)
                }
                ForEach(deviceProvider.inputDevices) { inputDevice in
                    SettingsRowDivider()
                    HomeSettingsSelectableRow(
                        inputDevice.name,
                        caption: inputDevice.transportKind == .bluetooth
                            ? String(localized: "Bluetooth headsets sound worse while their mic is on.")
                            : nil,
                        isSelected: selectionResolution == .device(inputDevice)
                    ) {
                        settingsStore.setMicrophoneDeviceUID(inputDevice.uid)
                    }
                }
                if case .unavailable = selectionResolution {
                    SettingsRowDivider()
                    HomeSettingsSelectableRow(
                        String(localized: "Unavailable microphone"),
                        caption: String(localized: "Your chosen microphone isn't connected, so Deskbuddy uses the system default until it's back."),
                        isSelected: true
                    ) {}
                }
            }

            SettingsGroup(
                HomeSettingsRowTitle.inputLevel,
                caption: String(localized: "Speak normally: the bars should move. The meter runs only while this page is open.")
            ) {
                SettingsRow(HomeSettingsRowTitle.inputLevel) {
                    HomeMicrophoneLevelBars(inputLevel: levelMonitor.inputLevel)
                }
                if let levelMonitorErrorMessage = levelMonitor.errorMessage {
                    SettingsRowDivider()
                    HomeSettingsInlineNotice(message: levelMonitorErrorMessage, tone: .warning)
                }
            }
        }
        .onAppear {
            deviceProvider.startObserving()
            restartLevelMeter()
        }
        .onDisappear {
            levelMonitor.stop()
            deviceProvider.stopObserving()
        }
        .onChange(of: settingsStore.microphoneDeviceUID) { _, _ in
            restartLevelMeter()
        }
        .onChange(of: deviceProvider.inputDevices) { _, _ in
            restartLevelMeter()
        }
        // Permission can be granted in System Settings while the window is open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAuthorizationStatus()
        }
    }

    /// Meters the device capture will actually use: the saved one when it's
    /// connected, otherwise the system default.
    private func restartLevelMeter() {
        let captureDeviceUID = MicrophoneDeviceCatalog.captureDeviceUID(
            savedDeviceUID: settingsStore.microphoneDeviceUID,
            availableDevices: deviceProvider.inputDevices
        )
        levelMonitor.start(deviceUID: captureDeviceUID)
    }

    private func refreshAuthorizationStatus() {
        let currentAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        guard currentAuthorizationStatus != microphoneAuthorizationStatus else { return }
        microphoneAuthorizationStatus = currentAuthorizationStatus
        restartLevelMeter()
    }

    private func requestMicrophoneAccess() {
        guard microphoneAuthorizationStatus == .notDetermined else {
            NSWorkspace.shared.open(Self.microphonePrivacySettingsURL)
            return
        }
        Task {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            refreshAuthorizationStatus()
        }
    }
}
