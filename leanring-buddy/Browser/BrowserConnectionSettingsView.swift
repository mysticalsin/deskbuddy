//
//  BrowserConnectionSettingsView.swift
//  leanring-buddy
//
//  "Browser" section of the Integrations window: whether the Deskbuddy Chrome
//  extension is connected, which Chrome profile receives the agent's commands,
//  and a button that registers the native-messaging host with every installed
//  Chromium browser (BrowserHostInstaller). Setup is: build + install the host
//  (scripts/build-browser-host.sh --install), load the extension, then press
//  "Connect browsers" here.
//

import AppKit
import SwiftUI

struct BrowserConnectionSettingsView: View {
    @ObservedObject var browserBridge: BrowserBridge

    @State private var extensionIDsText: String = UserDefaults.standard.string(forKey: BrowserHostInstaller.extensionIDsUserDefaultsKey) ?? ""
    @State private var setupResultMessage: String?
    @State private var setupResultIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Browser")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                Text("Let background jobs use your signed-in Chrome through the Deskbuddy extension.")
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.textTertiary)
            }

            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                connectionStatusRow

                if browserBridge.profileStatuses.count > 1 {
                    profilePicker
                }

                Divider().overlay(DS.Colors.borderSubtle.opacity(0.6))

                if BrowserHostInstaller.defaultExtensionID.isEmpty {
                    VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                        Text("Extension ID")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(DS.Colors.textSecondary)
                        TextField("From chrome://extensions after loading extension/", text: $extensionIDsText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                }

                HStack(spacing: DS.Spacing.md) {
                    Button("Connect browsers") {
                        registerNativeHostWithBrowsers()
                    }
                    .buttonStyle(DSSecondaryButtonStyle(isFullWidth: false))

                    Button("Disconnect") {
                        let unregisteredBrowserNames = BrowserHostInstaller().uninstallManifests()
                        setupResultIsError = false
                        setupResultMessage = unregisteredBrowserNames.isEmpty
                            ? "No browser had Deskbuddy registered."
                            : "Removed from \(unregisteredBrowserNames.joined(separator: ", "))."
                    }
                    .buttonStyle(DSTertiaryButtonStyle())
                }

                if let setupResultMessage {
                    Text(setupResultMessage)
                        .font(.system(size: 12))
                        .foregroundColor(setupResultIsError ? DS.Colors.destructiveText : DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(DS.Spacing.lg)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                    .fill(DS.Colors.surface1)
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                            .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
                    )
            )
        }
    }

    private var connectionStatusRow: some View {
        HStack(spacing: DS.Spacing.sm) {
            Circle()
                .fill(browserBridge.isExtensionConnected ? DS.Colors.success : DS.Colors.textTertiary)
                .frame(width: 8, height: 8)
            Text(browserBridge.isExtensionConnected ? "Extension connected" : "Extension not connected")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
            Spacer()
        }
    }

    private var profilePicker: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            Text("Chrome profiles")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
            ForEach(browserBridge.profileStatuses, id: \.profileID) { profileStatus in
                HStack(spacing: DS.Spacing.sm) {
                    Text(String(profileStatus.profileID.prefix(8)))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(profileStatus.isReachable ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                    Spacer()
                    if profileStatus.isSelected {
                        Text("In use")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(DS.Colors.textSecondary)
                    } else {
                        Button("Use this profile") {
                            browserBridge.selectProfile(profileStatus.profileID)
                        }
                        .buttonStyle(DSTertiaryButtonStyle())
                    }
                }
            }
        }
    }

    private func registerNativeHostWithBrowsers() {
        UserDefaults.standard.set(
            extensionIDsText.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: BrowserHostInstaller.extensionIDsUserDefaultsKey
        )
        let browserHostInstaller = BrowserHostInstaller()
        do {
            let registeredBrowserNames = try browserHostInstaller.installManifests(
                hostBinaryPath: browserHostInstaller.hostBinaryPath(),
                extensionIDs: browserHostInstaller.configuredExtensionIDs()
            )
            setupResultIsError = false
            setupResultMessage = "Registered with \(registeredBrowserNames.joined(separator: ", ")). Reload the extension if it was already open."
        } catch BrowserHostInstaller.InstallError.hostBinaryNotFound {
            setupResultIsError = true
            setupResultMessage = "The browser host isn't installed. Run scripts/build-browser-host.sh --install, then try again."
        } catch {
            setupResultIsError = true
            setupResultMessage = error.localizedDescription
        }
    }
}
