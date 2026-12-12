//
//  PermissionGuidePanel.swift
//  leanring-buddy
//
//  Small floating card that sits next to System Settings while a permission
//  step waits for the user, showing which switch to flip (spec §4.4). It is a
//  non-activating panel, so clicking or dragging from it never pulls focus
//  away from System Settings. A timer re-finds the Settings window (the
//  window list gives owner and bounds without Screen Recording permission)
//  and keeps the card beside it; the card is only visible while System
//  Settings is the frontmost app, so it never floats over unrelated work.
//

import AppKit
import Combine
import SwiftUI

/// Borderless non-activating panel. It may become key only if a control
/// needs it (`becomesKeyOnlyIfNeeded`), which a plain button never does.
final class PermissionGuidePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PermissionGuideViewModel: ObservableObject {
    @Published var guidedPermissionKind: PermissionKind = .accessibility
}

@MainActor
enum SystemSettingsWindowLocator {
    static let systemSettingsBundleIdentifier = "com.apple.systempreferences"

    static var isSystemSettingsFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == systemSettingsBundleIdentifier
    }

    /// Bounds of System Settings' frontmost regular window in Quartz
    /// coordinates, or nil when it isn't open. The window list is ordered
    /// front to back, so the first match is the one the user sees.
    static func frontmostSettingsWindowQuartzBounds() -> CGRect? {
        guard let systemSettingsApplication = NSRunningApplication
            .runningApplications(withBundleIdentifier: systemSettingsBundleIdentifier).first else {
            return nil
        }
        let systemSettingsProcessIdentifier = systemSettingsApplication.processIdentifier
        guard let windowInfoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            return nil
        }
        for windowInfo in windowInfoList {
            guard let ownerProcessIdentifier = windowInfo[kCGWindowOwnerPID as String] as? Int,
                  ownerProcessIdentifier == Int(systemSettingsProcessIdentifier),
                  let windowLayer = windowInfo[kCGWindowLayer as String] as? Int,
                  windowLayer == 0,
                  let boundsDictionary = windowInfo[kCGWindowBounds as String] as? NSDictionary,
                  let windowBounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  // Skips tiny helper windows (tooltips, popovers).
                  windowBounds.width > 300, windowBounds.height > 300 else {
                continue
            }
            return windowBounds
        }
        return nil
    }
}

@MainActor
final class PermissionGuidePanelController {
    private static let trackingIntervalSeconds: TimeInterval = 0.4
    private static let guidePanelWidth: CGFloat = 320

    private var guidePanel: PermissionGuidePanel?
    private var trackingTimer: Timer?
    private let guideViewModel = PermissionGuideViewModel()

    var isGuiding: Bool { trackingTimer != nil }

    /// Starts following System Settings for this permission. Safe to call
    /// again for another permission; it just swaps the instructions.
    func beginGuiding(permissionKind: PermissionKind) {
        guard permissionKind.usesFloatingGuideInSystemSettings else {
            stopGuiding()
            return
        }
        guideViewModel.guidedPermissionKind = permissionKind
        createGuidePanelIfNeeded()
        resizeGuidePanelToFitContent()
        if trackingTimer == nil {
            trackingTimer = Timer.scheduledTimer(withTimeInterval: PermissionGuidePanelController.trackingIntervalSeconds, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updateGuidePlacementAndVisibility()
                }
            }
        }
        updateGuidePlacementAndVisibility()
    }

    func stopGuiding() {
        trackingTimer?.invalidate()
        trackingTimer = nil
        guidePanel?.orderOut(nil)
    }

    private func createGuidePanelIfNeeded() {
        guard guidePanel == nil else { return }
        let newGuidePanel = PermissionGuidePanel(
            contentRect: NSRect(x: 0, y: 0, width: PermissionGuidePanelController.guidePanelWidth, height: 160),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        // Floating sits above System Settings, which is a normal window.
        newGuidePanel.level = .floating
        newGuidePanel.isOpaque = false
        newGuidePanel.backgroundColor = .clear
        newGuidePanel.hasShadow = true
        newGuidePanel.becomesKeyOnlyIfNeeded = true
        // NSPanel hides on deactivate by default, and Deskbuddy is never the
        // active app while the user is in System Settings.
        newGuidePanel.hidesOnDeactivate = false
        newGuidePanel.isReleasedWhenClosed = false
        newGuidePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        newGuidePanel.appearance = NSAppearance(named: .darkAqua)

        let guideHostingView = NSHostingView(rootView: PermissionGuideCardView(guideViewModel: guideViewModel))
        newGuidePanel.contentView = guideHostingView
        guidePanel = newGuidePanel
    }

    private func resizeGuidePanelToFitContent() {
        guard let guidePanel, let guideHostingView = guidePanel.contentView else { return }
        guideHostingView.layoutSubtreeIfNeeded()
        let fittingHeight = max(120, guideHostingView.fittingSize.height)
        guidePanel.setContentSize(NSSize(width: PermissionGuidePanelController.guidePanelWidth, height: fittingHeight))
    }

    private func updateGuidePlacementAndVisibility() {
        guard let guidePanel else { return }
        guard SystemSettingsWindowLocator.isSystemSettingsFrontmost,
              let settingsWindowQuartzBounds = SystemSettingsWindowLocator.frontmostSettingsWindowQuartzBounds(),
              let primaryScreen = NSScreen.screens.first else {
            if guidePanel.isVisible {
                guidePanel.orderOut(nil)
            }
            return
        }

        let settingsWindowAppKitFrame = PermissionGuidePlacement.appKitFrame(
            fromQuartzWindowBounds: settingsWindowQuartzBounds,
            primaryScreenHeight: primaryScreen.frame.height
        )
        let settingsWindowCenter = NSPoint(x: settingsWindowAppKitFrame.midX, y: settingsWindowAppKitFrame.midY)
        let screenShowingSettings = NSScreen.screens.first { $0.frame.contains(settingsWindowCenter) } ?? primaryScreen

        let guidePanelOrigin = PermissionGuidePlacement.guidePanelOrigin(
            settingsWindowAppKitFrame: settingsWindowAppKitFrame,
            guidePanelSize: guidePanel.frame.size,
            screenVisibleFrame: screenShowingSettings.visibleFrame
        )
        if guidePanel.frame.origin != guidePanelOrigin {
            guidePanel.setFrameOrigin(guidePanelOrigin)
        }
        if !guidePanel.isVisible {
            guidePanel.orderFrontRegardless()
        }
    }
}

// MARK: - Card

private struct PermissionGuideCardView: View {
    @ObservedObject var guideViewModel: PermissionGuideViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .top, spacing: DS.Spacing.md) {
                DraggableAppBundleIcon(isDraggable: guideViewModel.guidedPermissionKind.acceptsDraggedAppBundleInSystemSettingsList)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Switch Deskbuddy on")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(instructionText)
                        .font(.system(size: 12))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ToggleIllustrationRow()

            if guideViewModel.guidedPermissionKind.acceptsDraggedAppBundleInSystemSettingsList {
                HStack(spacing: DS.Spacing.sm) {
                    Text("Not in the list? Drag the icon above into it.")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    SettingsPillButton("Show in Finder") {
                        LivePermissionRequester.revealAppBundleInFinder()
                    }
                }
            }
        }
        .padding(DS.Spacing.lg)
        .frame(width: 320, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .fill(DS.Colors.surface2)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                        .stroke(DS.Colors.accent.opacity(0.6), lineWidth: 1)
                )
        )
    }

    private var instructionText: String {
        switch guideViewModel.guidedPermissionKind {
        case .accessibility:
            return String(localized: "In the Accessibility list, find Deskbuddy and turn its switch on.")
        case .screenRecording:
            return String(localized: "Use the Screen & System Audio Recording list at the top, not the audio-only one, and turn Deskbuddy on.")
        case .microphone:
            return String(localized: "In the Microphone list, find Deskbuddy and turn its switch on.")
        case .screenContent:
            return String(localized: "Allow Deskbuddy when macOS asks about your screen.")
        }
    }
}

/// The app icon. For lists that accept it, dragging the icon drops the app
/// bundle's file URL into System Settings, which adds Deskbuddy to the list.
private struct DraggableAppBundleIcon: View {
    let isDraggable: Bool
    @State private var isHovered = false

    var body: some View {
        let appIconImage = Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path))
            .resizable()
            .frame(width: 40, height: 40)
            .scaleEffect(isHovered && isDraggable ? 1.06 : 1)
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)

        if isDraggable {
            appIconImage
                .onDrag {
                    NSItemProvider(object: Bundle.main.bundleURL as NSURL)
                }
                .onHover { isHovering in
                    isHovered = isHovering
                    // An open hand says "you can pick this up"; a pointing
                    // hand would suggest a click does something.
                    if isHovering { NSCursor.openHand.push() } else { NSCursor.pop() }
                }
                .help(Text("Drag into the list in System Settings"))
        } else {
            appIconImage
        }
    }
}

/// A miniature of the row the user is looking for, with the switch on.
private struct ToggleIllustrationRow: View {
    @Environment(\.accessibilityReduceMotion) private var isReduceMotionEnabled
    @State private var isHighlightPulseExpanded = false

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path))
                .resizable()
                .frame(width: 18, height: 18)
            Text(verbatim: "Deskbuddy")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textPrimary)
            Spacer(minLength: 0)
            ZStack(alignment: .trailing) {
                Capsule()
                    .fill(DS.Colors.accent)
                    .frame(width: 30, height: 18)
                Circle()
                    .fill(Color.white)
                    .frame(width: 14, height: 14)
                    .padding(.trailing, 2)
            }
            .shadow(color: DS.Colors.accent.opacity(isHighlightPulseExpanded ? 0.8 : 0.2), radius: isHighlightPulseExpanded ? 8 : 2)
            Image(systemName: "arrow.left")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(DS.Colors.accentText)
                .offset(x: isHighlightPulseExpanded ? 0 : 4)
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, DS.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .onAppear {
            guard !isReduceMotionEnabled else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                isHighlightPulseExpanded = true
            }
        }
    }
}
