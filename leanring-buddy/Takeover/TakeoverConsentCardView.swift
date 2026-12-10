//
//  TakeoverConsentCardView.swift
//  leanring-buddy
//
//  The consent card: "Let Deskbuddy use your Mac for: <task>?" with Allow and
//  Not now. It is the only way a takeover can start. It sits top-centre just
//  under the notch / menu bar on the screen with the pointer, in a
//  non-activating panel that takes keyboard focus while it is shown so Return
//  (Allow) and Esc (Not now) work, then hands focus back to the previous
//  app. An unanswered card counts as Not now after a minute.
//

import AppKit
import SwiftUI

/// Borderless non-activating panel that can still become key, so the card's
/// keyboard shortcuts work without bringing Deskbuddy to the front.
private final class TakeoverConsentCardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class TakeoverConsentCardPanelController {
    /// One above the notch panel (26) so the expanded notch never covers the card.
    static let consentCardWindowLevel = NSWindow.Level(rawValue: 27)
    static let unansweredCardTimeout: Duration = .seconds(60)
    private static let cardWidth: CGFloat = 360
    private static let gapBelowTopInset: CGFloat = 10

    private var consentCardPanel: TakeoverConsentCardPanel?
    private var pendingDecisionHandler: ((Bool) -> Void)?
    private var previouslyFrontmostApplication: NSRunningApplication?
    private var unansweredCardTimeoutTask: Task<Void, Never>?

    var isPresented: Bool { consentCardPanel != nil }

    /// Shows the card for `task`. `onDecision(true)` = Allow, `false` = Not
    /// now (button, Esc or timeout). Called at most once per card.
    func present(task: String, onDecision: @escaping (Bool) -> Void) {
        dismiss()
        pendingDecisionHandler = onDecision
        previouslyFrontmostApplication = NSWorkspace.shared.frontmostApplication

        let consentCardView = TakeoverConsentCardView(
            task: task,
            onAllow: { [weak self] in self?.deliverDecision(true) },
            onDecline: { [weak self] in self?.deliverDecision(false) }
        )
        let hostingView = NSHostingView(rootView: consentCardView)
        let cardSize = hostingView.fittingSize
        hostingView.frame = NSRect(origin: .zero, size: cardSize)

        let consentCardPanel = TakeoverConsentCardPanel(
            contentRect: NSRect(origin: .zero, size: cardSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        consentCardPanel.level = Self.consentCardWindowLevel
        consentCardPanel.isFloatingPanel = true
        consentCardPanel.isOpaque = false
        consentCardPanel.backgroundColor = .clear
        consentCardPanel.hasShadow = true
        consentCardPanel.hidesOnDeactivate = false
        consentCardPanel.isReleasedWhenClosed = false
        consentCardPanel.isExcludedFromWindowsMenu = true
        consentCardPanel.isMovable = false
        consentCardPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        consentCardPanel.contentView = hostingView
        consentCardPanel.setFrameOrigin(Self.cardOrigin(forCardSize: cardSize))

        consentCardPanel.alphaValue = 0
        consentCardPanel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { animationContext in
            animationContext.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.1 : 0.2
            consentCardPanel.animator().alphaValue = 1
        }
        self.consentCardPanel = consentCardPanel

        unansweredCardTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.unansweredCardTimeout)
            guard !Task.isCancelled else { return }
            self?.deliverDecision(false)
        }
    }

    /// Removes the card without reporting a decision.
    func dismiss() {
        unansweredCardTimeoutTask?.cancel()
        unansweredCardTimeoutTask = nil
        pendingDecisionHandler = nil
        guard let consentCardPanel else { return }
        self.consentCardPanel = nil
        consentCardPanel.orderOut(nil)
        consentCardPanel.close()
        // Give keyboard focus back to the app the user was in.
        if let previouslyFrontmostApplication, !previouslyFrontmostApplication.isTerminated,
           previouslyFrontmostApplication != NSRunningApplication.current {
            previouslyFrontmostApplication.activate()
        }
        previouslyFrontmostApplication = nil
    }

    private func deliverDecision(_ didAllow: Bool) {
        guard let decisionHandler = pendingDecisionHandler else { return }
        pendingDecisionHandler = nil
        dismiss()
        decisionHandler(didAllow)
    }

    /// Top-centre of the pointer's screen, just under the notch / menu bar.
    private static func cardOrigin(forCardSize cardSize: CGSize) -> CGPoint {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return .zero }
        let topInset = max(targetScreen.safeAreaInsets.top, NSStatusBar.system.thickness)
        return CGPoint(
            x: targetScreen.frame.midX - cardSize.width / 2,
            y: targetScreen.frame.maxY - topInset - gapBelowTopInset - cardSize.height
        )
    }
}

// MARK: - Card view

struct TakeoverConsentCardView: View {
    let task: String
    let onAllow: () -> Void
    let onDecline: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .top, spacing: DS.Spacing.md) {
                Image(systemName: "cursorarrow.motionlines")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(DS.Colors.accentText)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(DS.Colors.accentSubtle))

                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text("Let Deskbuddy use your Mac for:")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textSecondary)
                    Text(task + "?")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(DS.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineLimit(4)
                    Text("Press Esc, talk, or move the mouse to take back control at any time.")
                        .font(.system(size: 11))
                        .foregroundColor(DS.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }

            HStack(spacing: DS.Spacing.sm) {
                Spacer(minLength: 0)
                Button("Not now", action: onDecline)
                    .buttonStyle(TakeoverConsentCardButtonStyle(isProminent: false))
                    .keyboardShortcut(.cancelAction)
                    .pointerCursor()
                Button("Allow", action: onAllow)
                    .buttonStyle(TakeoverConsentCardButtonStyle(isProminent: true))
                    .keyboardShortcut(.defaultAction)
                    .pointerCursor()
            }
        }
        .padding(DS.Spacing.lg)
        .frame(width: 360, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(DS.Colors.surface1)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
                )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Let Deskbuddy use your Mac for \(task)?")
    }
}

/// Compact pill button with hover and press feedback. Prominent = accent fill.
private struct TakeoverConsentCardButtonStyle: ButtonStyle {
    let isProminent: Bool
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(isProminent ? DS.Colors.textOnAccent : DS.Colors.textPrimary)
            .padding(.horizontal, DS.Spacing.lg)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(backgroundColor(isPressed: configuration.isPressed))
            )
            .overlay(
                Capsule().strokeBorder(isProminent ? Color.clear : DS.Colors.borderStrong, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .onHover { hovering in
                withAnimation(.easeOut(duration: DS.Animation.fast)) {
                    isHovered = hovering
                }
            }
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        if isProminent {
            if isPressed { return DS.Colors.accentHover.blendedWithWhite(fraction: DS.StateLayer.pressed) }
            return isHovered ? DS.Colors.accentHover : DS.Colors.accent
        }
        if isPressed { return DS.Colors.surface4 }
        return isHovered ? DS.Colors.surface3 : DS.Colors.surface2
    }
}
