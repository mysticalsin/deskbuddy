//
//  LessonStagePanelView.swift
//  leanring-buddy
//
//  SwiftUI chrome for the lesson panel: a header (title, step dots, play or
//  pause, open in browser, close), the lesson page, and a subtitle strip with
//  the current narration. Before the page is ready a quiet shimmer placeholder
//  fills the stage; when it is ready the page fades in over 250 ms (a plain
//  cross-fade, with no movement, when Reduce Motion is on).
//

import AppKit
import SwiftUI
import WebKit

struct LessonStagePanelView: View {
    @ObservedObject var narrator: LessonNarrator
    let webView: WKWebView
    let onOpenInBrowser: () -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let pageFadeInDuration: Double = 0.25

    var body: some View {
        VStack(spacing: 0) {
            LessonStageHeaderView(narrator: narrator, onOpenInBrowser: onOpenInBrowser, onClose: onClose)
            stage
            LessonSubtitleStripView(narrator: narrator)
        }
        .background(DS.Colors.background)
        .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
    }

    /// The page and its placeholder, cross-faded on `isPageReady`.
    private var stage: some View {
        ZStack {
            LessonWebViewHost(webView: webView)
                .opacity(narrator.isPageReady ? 1 : 0)
                // A touch of scale-in on top of the fade, only when motion is welcome.
                .scaleEffect(narrator.isPageReady || reduceMotion ? 1 : 0.985)

            LessonLoadingPlaceholderView(reduceMotion: reduceMotion, errorMessage: narrator.errorMessage)
                .opacity(narrator.isPageReady ? 0 : 1)
                .allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: Self.pageFadeInDuration), value: narrator.isPageReady)
    }
}

// MARK: - Web view host

/// Puts the lesson's `WKWebView` into SwiftUI. The web view is created and
/// owned by `LessonWebViewController`; this only embeds it.
private struct LessonWebViewHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

// MARK: - Header

private struct LessonStageHeaderView: View {
    @ObservedObject var narrator: LessonNarrator
    let onOpenInBrowser: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(narrator.lessonTitle)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
                .lineLimit(1)

            HStack(spacing: 0) {
                ForEach(narrator.steps, id: \.index) { lessonStep in
                    LessonStepDotButton(
                        stepTitle: lessonStep.title,
                        isCurrentStep: narrator.currentStepIndex == lessonStep.index,
                        onSelect: { narrator.selectStep(lessonStep.index) }
                    )
                }
            }

            Spacer(minLength: 8)

            Button(action: { narrator.isFinished ? narrator.selectStep(0) : narrator.togglePlayPause() }) {
                Image(systemName: playPauseSymbolName)
            }
            .dsIconButtonStyle(size: 26, tooltip: playPauseTooltip, tooltipAlignment: .trailing)
            .disabled(!narrator.isPageReady && narrator.errorMessage != nil)
            .accessibilityLabel(playPauseTooltip)

            Button(action: onOpenInBrowser) {
                Image(systemName: "arrow.up.right.square")
            }
            .dsIconButtonStyle(size: 26, tooltip: "Open in browser", tooltipAlignment: .trailing)
            .accessibilityLabel("Open in browser")

            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .dsIconButtonStyle(size: 26, isDestructiveOnHover: true, tooltip: "Close", tooltipAlignment: .trailing)
            .accessibilityLabel("Close lesson")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(DS.Colors.surface1)
        // Dragging the header moves the panel; the buttons above still get their clicks.
        .background(LessonWindowDragHandle())
    }

    private var playPauseSymbolName: String {
        if narrator.isFinished { return "arrow.counterclockwise" }
        return narrator.isNarrating ? "pause.fill" : "play.fill"
    }

    private var playPauseTooltip: String {
        if narrator.isFinished { return "Replay" }
        return narrator.isNarrating ? "Pause" : "Play"
    }
}

/// One dot per step: click to jump there and hear it. The hit area is larger
/// than the dot, and the dot grows on hover so it reads as clickable.
private struct LessonStepDotButton: View {
    let stepTitle: String
    let isCurrentStep: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .scaleEffect(isHovered ? 1.35 : 1.0)
                .frame(width: 20, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
        .help(stepTitle)
        .accessibilityLabel("Step: \(stepTitle)")
    }

    private var dotColor: Color {
        if isCurrentStep { return DS.Colors.accentText }
        return isHovered ? DS.Colors.textSecondary : DS.Colors.borderStrong
    }
}

/// An invisible view that lets a mouse-down on it drag the whole window.
private struct LessonWindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragHandleNSView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragHandleNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

// MARK: - Placeholder

/// What the stage shows before the page is ready: soft skeleton bars with a
/// shimmer sweep (static under Reduce Motion), or the error if loading failed.
private struct LessonLoadingPlaceholderView: View {
    let reduceMotion: Bool
    let errorMessage: String?

    @State private var shimmerPhase: CGFloat = -1

    var body: some View {
        ZStack {
            DS.Colors.background

            if let errorMessage {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 20))
                        .foregroundColor(DS.Colors.textTertiary)
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundColor(DS.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
            } else {
                skeleton
            }
        }
    }

    private var skeleton: some View {
        GeometryReader { geometry in
            skeletonShapes(stageSize: geometry.size)
                .foregroundColor(DS.Colors.surface2)
                // The sweep only shows where a skeleton shape is, not on the bare background.
                .overlay(shimmerSweep(width: geometry.size.width).mask(skeletonShapes(stageSize: geometry.size)))
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
                shimmerPhase = 1
            }
        }
    }

    /// A big block where the scene will be, and three short lines for the text.
    private func skeletonShapes(stageSize: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: DS.CornerRadius.large)
                .frame(height: stageSize.height * 0.55)
            ForEach([0.7, 0.5, 0.6], id: \.self) { widthFraction in
                RoundedRectangle(cornerRadius: DS.CornerRadius.small)
                    .frame(width: stageSize.width * widthFraction * 0.8, height: 12)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A soft diagonal highlight that sweeps left to right. Absent under Reduce Motion.
    @ViewBuilder
    private func shimmerSweep(width: CGFloat) -> some View {
        if reduceMotion {
            EmptyView()
        } else {
            LinearGradient(
                colors: [.clear, DS.Colors.textPrimary.opacity(0.08), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: width * 0.5)
            .offset(x: shimmerPhase * width)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Subtitle strip

private struct LessonSubtitleStripView: View {
    @ObservedObject var narrator: LessonNarrator

    var body: some View {
        Text(narrator.subtitleText.isEmpty ? " " : narrator.subtitleText)
            .font(.system(size: 14))
            .foregroundColor(narrator.errorMessage == nil ? DS.Colors.textPrimary : DS.Colors.textSecondary)
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(DS.Colors.surface1)
            .animation(.easeOut(duration: DS.Animation.fast), value: narrator.subtitleText)
    }
}
