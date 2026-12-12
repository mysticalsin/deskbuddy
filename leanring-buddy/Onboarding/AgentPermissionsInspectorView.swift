//
//  AgentPermissionsInspectorView.swift
//  leanring-buddy
//
//  "What agents can reach" block for the Agents settings page (the Home
//  window's `agentPermissions` provider). Groups of live permission rows,
//  each with a status pill and a button to the exact System Settings pane.
//  Re-probes on appear and whenever Deskbuddy becomes active again, which is
//  usually right after the user changed something in System Settings.
//

import AppKit
import SwiftUI

struct AgentPermissionsInspectorView: View {
    @StateObject private var agentPermissionsInspector = AgentPermissionsInspector()

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xl) {
            SettingsGroup(
                "What agents can reach",
                caption: "Background jobs run as part of Deskbuddy, so they get exactly the access macOS gives Deskbuddy. When an agent first needs something that isn't allowed yet, macOS asks you."
            ) {
                SettingsRow(
                    agentPermissionsInspector.isRefreshing ? String(localized: "Checking permissions…") : String(localized: "Up to date"),
                    caption: String(localized: "Statuses refresh when you come back from System Settings.")
                ) {
                    SettingsPillButton(String(localized: "Refresh")) {
                        Task { await agentPermissionsInspector.refresh() }
                    }
                    .disabled(agentPermissionsInspector.isRefreshing)
                }
            }

            SettingsGroup(
                "Files & folders",
                caption: "macOS has no silent way to read this setting. Checking a folder for the first time can show a macOS prompt; after that Deskbuddy rechecks it quietly."
            ) {
                permissionRows(agentPermissionsInspector.folderRows, showsCheckButton: true)
            }

            SettingsGroup("Data & devices") {
                permissionRows(agentPermissionsInspector.dataAndDeviceRows, showsCheckButton: false)
            }

            SettingsGroup(
                "Apps agents can control",
                caption: "Only apps installed on this Mac are listed. macOS can only report on an app while it is open."
            ) {
                if agentPermissionsInspector.automationRows.isEmpty {
                    SettingsRow(agentPermissionsInspector.isRefreshing ? String(localized: "Checking apps…") : String(localized: "No scriptable apps found")) {
                        EmptyView()
                    }
                } else {
                    permissionRows(agentPermissionsInspector.automationRows, showsCheckButton: false)
                }
            }
        }
        .task {
            await agentPermissionsInspector.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await agentPermissionsInspector.refresh() }
        }
    }

    @ViewBuilder
    private func permissionRows(_ agentPermissionRows: [AgentPermissionRow], showsCheckButton: Bool) -> some View {
        ForEach(Array(agentPermissionRows.enumerated()), id: \.element.id) { rowIndex, agentPermissionRow in
            if rowIndex > 0 {
                SettingsRowDivider()
            }
            SettingsRow(agentPermissionRow.title, caption: agentPermissionRow.caption) {
                HStack(spacing: DS.Spacing.sm) {
                    AgentPermissionStatusPill(accessState: agentPermissionRow.accessState)
                    if showsCheckButton && agentPermissionRow.accessState == .notChecked {
                        SettingsPillButton(String(localized: "Check")) {
                            Task { await agentPermissionsInspector.checkFolder(identifier: agentPermissionRow.id) }
                        }
                    }
                    SettingsPillButton(String(localized: "Open System Settings")) {
                        LivePermissionRequester.openSystemSettings(for: agentPermissionRow.settingsPane)
                    }
                }
            }
        }
    }
}

/// Read-only status capsule. Not clickable, so it keeps the arrow cursor.
struct AgentPermissionStatusPill: View {
    let accessState: AgentPermissionAccessState

    var body: some View {
        HStack(spacing: 5) {
            if accessState == .checking {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
            }
            Text(statusLabel)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(statusColor)
                .lineLimit(1)
        }
        .padding(.horizontal, DS.Spacing.sm)
        .padding(.vertical, 3)
        .background(Capsule().fill(statusColor.opacity(0.12)))
        .fixedSize()
    }

    private var statusLabel: LocalizedStringKey {
        switch accessState {
        case .allowed: return "Allowed"
        case .partiallyAllowed: return "Partly allowed"
        case .notAllowed: return "Not allowed"
        case .notAskedYet: return "Not asked yet"
        case .restricted: return "Blocked by policy"
        case .targetAppNotRunning: return "Open the app to check"
        case .notChecked: return "Not checked"
        case .checking: return "Checking…"
        case .unknown: return "Unknown"
        }
    }

    private var statusColor: Color {
        switch accessState {
        case .allowed: return DS.Colors.success
        case .partiallyAllowed, .restricted: return DS.Colors.warningText
        case .notAllowed: return DS.Colors.destructiveText
        case .notAskedYet, .targetAppNotRunning, .notChecked, .checking, .unknown: return DS.Colors.textTertiary
        }
    }
}
