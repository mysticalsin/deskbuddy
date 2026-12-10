//
//  TakeoverOverlayWindowManager.swift
//  leanring-buddy
//
//  The visual frame shown while Deskbuddy drives the Mac: one click-through
//  borderless panel per screen at the overlay window level (102), drawing a
//  soft glowing edge, plus a status pill on the screen being driven
//  ("Deskbuddy is using your Mac · Esc to stop" and the current action).
//  Panels fade in and out; with Reduce Motion the glow stays still and the
//  fades are shorter. Screenshots exclude Deskbuddy's windows, so the model
//  never sees the frame.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class TakeoverOverlayModel: ObservableObject {
    @Published var currentActionLabel: String = TakeoverConsentGate.startingActionLabel
}

/// Click-through panel that never takes focus.
private final class TakeoverOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class TakeoverOverlayWindowManager {
    /// kCGOverlayWindowLevelKey: above app windows and the notch (26), below
    /// the cursor overlay and drawings.
    static let takeoverWindowLevel = NSWindow.Level(rawValue: 102)

    private static let fadeInDuration: TimeInterval = 0.35
    private static let fadeOutDuration: TimeInterval = 0.3
    private static let reducedMotionFadeDuration: TimeInterval = 0.15

    let overlayModel = TakeoverOverlayModel()

    private var overlayPanels: [TakeoverOverlayPanel] = []
    private var statusDisplayIdentifier: CGDirectDisplayID?
    private var screenParametersObserver: NSObjectProtocol?

    var isVisible: Bool { !overlayPanels.isEmpty }

    func show(statusDisplayIdentifier: CGDirectDisplayID?) {
        self.statusDisplayIdentifier = statusDisplayIdentifier
        closeAllPanelsImmediately()
        buildPanelsForAllScreens()

        let fadeDuration = Self.isReduceMotionEnabled ? Self.reducedMotionFadeDuration : Self.fadeInDuration
        for overlayPanel in overlayPanels {
            overlayPanel.alphaValue = 0
            overlayPanel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { animationContext in
            animationContext.duration = fadeDuration
            animationContext.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for overlayPanel in overlayPanels {
                overlayPanel.animator().alphaValue = 1
            }
        }

        if screenParametersObserver == nil {
            screenParametersObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.rebuildAfterScreenChange()
                }
            }
        }
    }

    func updateCurrentAction(_ currentActionLabel: String) {
        overlayModel.currentActionLabel = currentActionLabel
    }

    func hide() {
        removeScreenParametersObserver()

        // Detach the panels first: a show() during the fade builds fresh ones
        // and the completion below only ever closes these.
        let panelsToFadeOut = overlayPanels
        overlayPanels = []
        guard !panelsToFadeOut.isEmpty else { return }

        let fadeDuration = Self.isReduceMotionEnabled ? Self.reducedMotionFadeDuration : Self.fadeOutDuration
        NSAnimationContext.runAnimationGroup({ animationContext in
            animationContext.duration = fadeDuration
            animationContext.timingFunction = CAMediaTimingFunction(name: .easeIn)
            for overlayPanel in panelsToFadeOut {
                overlayPanel.animator().alphaValue = 0
            }
        }, completionHandler: {
            MainActor.assumeIsolated {
                for overlayPanel in panelsToFadeOut {
                    overlayPanel.orderOut(nil)
                    overlayPanel.close()
                }
            }
        })
    }

    // MARK: - Panels

    private func buildPanelsForAllScreens() {
        for screen in NSScreen.screens {
            let displayIdentifier = TakeoverScreenshotProvider.displayIdentifier(of: screen)
            let showsStatusPill = displayIdentifier == statusDisplayIdentifier
                || (statusDisplayIdentifier == nil && screen == NSScreen.main)
            overlayPanels.append(makeOverlayPanel(for: screen, showsStatusPill: showsStatusPill))
        }
    }

    private func makeOverlayPanel(for screen: NSScreen, showsStatusPill: Bool) -> TakeoverOverlayPanel {
        let overlayPanel = TakeoverOverlayPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        overlayPanel.level = Self.takeoverWindowLevel
        overlayPanel.isOpaque = false
        overlayPanel.backgroundColor = .clear
        overlayPanel.hasShadow = false
        overlayPanel.ignoresMouseEvents = true
        overlayPanel.hidesOnDeactivate = false
        overlayPanel.isReleasedWhenClosed = false
        overlayPanel.isExcludedFromWindowsMenu = true
        overlayPanel.isMovable = false
        overlayPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        // Keep the pill below the menu bar and the camera notch.
        let topInsetInPoints = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let overlayRootView = TakeoverOverlayRootView(
            overlayModel: overlayModel,
            showsStatusPill: showsStatusPill,
            statusPillTopInset: topInsetInPoints + 10
        )
        let hostingView = NSHostingView(rootView: overlayRootView)
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: screen.frame.size)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear
        overlayPanel.contentView = hostingView
        overlayPanel.setFrame(screen.frame, display: false)
        return overlayPanel
    }

    private func rebuildAfterScreenChange() {
        guard isVisible else { return }
        closeAllPanelsImmediately()
        buildPanelsForAllScreens()
        for overlayPanel in overlayPanels {
            overlayPanel.alphaValue = 1
            overlayPanel.orderFrontRegardless()
        }
    }

    private func closeAllPanelsImmediately() {
        for overlayPanel in overlayPanels {
            overlayPanel.orderOut(nil)
            overlayPanel.close()
        }
        overlayPanels = []
    }

    private func removeScreenParametersObserver() {
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
    }

    private static var isReduceMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

// MARK: - Views

private struct TakeoverOverlayRootView: View {
    @ObservedObject var overlayModel: TakeoverOverlayModel
    let showsStatusPill: Bool
    let statusPillTopInset: CGFloat

    var body: some View {
        ZStack(alignment: .top) {
            TakeoverEdgeGlowView()
            if showsStatusPill {
                TakeoverStatusPillView(currentActionLabel: overlayModel.currentActionLabel)
                    .padding(.top, statusPillTopInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

/// A soft frame hugging the screen edges: a crisp inner line plus a blurred
/// halo. It breathes and its gradient drifts slowly unless Reduce Motion is on.
private struct TakeoverEdgeGlowView: View {
    @Environment(\.accessibilityReduceMotion) private var isReduceMotionEnabled
    @State private var isGlowBreathingIn = false
    @State private var gradientRotationDegrees: Double = 0

    private var glowGradient: AngularGradient {
        AngularGradient(
            colors: [
                DS.Colors.overlayCursorBlue,
                DS.Colors.info,
                DS.Colors.floatingGradientPurple,
                DS.Colors.overlayCursorBlue
            ],
            center: .center,
            angle: .degrees(gradientRotationDegrees)
        )
    }

    var body: some View {
        ZStack {
            Rectangle()
                .strokeBorder(glowGradient, lineWidth: 18)
                .blur(radius: 22)
                .opacity(isReduceMotionEnabled ? 0.55 : (isGlowBreathingIn ? 0.75 : 0.4))
            Rectangle()
                .strokeBorder(glowGradient, lineWidth: 3)
                .opacity(0.9)
        }
        .ignoresSafeArea()
        .onAppear {
            guard !isReduceMotionEnabled else { return }
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                isGlowBreathingIn = true
            }
            withAnimation(.linear(duration: 8).repeatForever(autoreverses: false)) {
                gradientRotationDegrees = 360
            }
        }
    }
}

private struct TakeoverStatusPillView: View {
    let currentActionLabel: String

    var body: some View {
        HStack(spacing: DS.Spacing.sm) {
            Image(systemName: "cursorarrow.motionlines")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.accentText)
            Text("Deskbuddy is using your Mac")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            Text("·")
                .foregroundColor(DS.Colors.textTertiary)
            Text("Esc to stop")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DS.Colors.textSecondary)
            Rectangle()
                .fill(DS.Colors.borderSubtle)
                .frame(width: 1, height: 12)
            Text(currentActionLabel)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 260, alignment: .leading)
                .animation(.easeOut(duration: DS.Animation.fast), value: currentActionLabel)
        }
        .padding(.horizontal, DS.Spacing.md)
        .padding(.vertical, DS.Spacing.sm)
        .background(
            Capsule()
                .fill(DS.Colors.background.opacity(0.92))
                .overlay(Capsule().strokeBorder(DS.Colors.borderSubtle, lineWidth: 1))
        )
        .shadow(color: Color.black.opacity(0.35), radius: 12, y: 4)
    }
}
