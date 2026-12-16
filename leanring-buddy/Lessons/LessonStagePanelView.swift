//
//  LessonStagePanelView.swift
//  leanring-buddy
//
//  Hologram mode: the panel has no box and no text. Only the lesson's object
//  floats over the user's real screen (the page itself is transparent; see
//  `lesson-hologram.js`). This view adds exactly two things on top of it:
//    - the step's photo, when the lesson has one: borderless, no caption, a
//      soft shadow, in the lower-right corner;
//    - a pill-shaped grab bar centred on the top edge and a close "x" in the
//      top-right corner, both fading in only while the pointer is over the lesson.
//      The bar moves the whole panel (so does a plain drag on the empty space
//      around the object); it shows an open hand, and a closed one while dragging.
//  The page fades in over 250 ms when it is ready (a plain cross-fade, with no
//  scale, under Reduce Motion).
//

import AppKit
import Combine
import SwiftUI
import WebKit

/// Whether the pointer is over the lesson panel. Fed by the panel manager,
/// which polls the pointer position: SwiftUI hover tracking only works while
/// the app is active, and this panel never activates the app.
@MainActor
final class LessonPointerHoverModel: ObservableObject {
    @Published var isPointerOverLesson = false
    /// The move handle's AppKit view, so the panel manager can tell whether a
    /// mouse-down landed on it (by frame, not hit testing) and start the drag.
    weak var moveHandleView: NSView?
}

struct LessonStagePanelView: View {
    @ObservedObject var narrator: LessonNarrator
    @ObservedObject var pointerHover: LessonPointerHoverModel
    let webView: WKWebView
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let pageFadeInDuration: Double = 0.25
    private static let photoFadeDuration: Double = 0.35

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LessonWebViewHost(webView: webView)
                    .opacity(narrator.isPageReady ? 1 : 0)
                    // A touch of scale-in on top of the fade, only when motion is welcome.
                    .scaleEffect(narrator.isPageReady || reduceMotion ? 1 : 0.985)
                    .animation(.easeInOut(duration: Self.pageFadeInDuration), value: narrator.isPageReady)

                if let stepImage = narrator.stepImage {
                    LessonFloatingPhotoView(image: stepImage, maximumWidth: geometry.size.width * 0.26)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(24)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }

                LessonHoverControlsView(isVisible: pointerHover.isPointerOverLesson, pointerHover: pointerHover, onClose: onClose)
            }
            .animation(.easeInOut(duration: Self.photoFadeDuration), value: narrator.stepImage.map(ObjectIdentifier.init))
        }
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

// MARK: - Photo

/// A real photo beside the object: no frame, no caption, only a soft shadow so
/// it separates from a busy screen.
private struct LessonFloatingPhotoView: View {
    let image: NSImage
    let maximumWidth: CGFloat

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: maximumWidth, maxHeight: maximumWidth * 0.8)
            .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 16, x: 0, y: 8)
            .accessibilityHidden(true)
    }
}

// MARK: - Hover controls

/// The grab bar (centred on the top edge) and the close button (top-right corner). Invisible (and click-through)
/// until the pointer is over the lesson, so the object is all that shows.
private struct LessonHoverControlsView: View {
    let isVisible: Bool
    let pointerHover: LessonPointerHoverModel
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .top) {
            LessonGrabBarView(pointerHover: pointerHover)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .dsIconButtonStyle(size: 26, isDestructiveOnHover: true, tooltip: "Close", tooltipAlignment: .trailing)
            .accessibilityLabel("Close lesson")
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .opacity(isVisible ? 1 : 0)
        .allowsHitTesting(isVisible)
        .animation(.easeOut(duration: DS.Animation.fast), value: isVisible)
    }
}

/// A wide pill with a grip that moves the whole panel when dragged (the drag itself is started by the panel
/// manager's mouse-down monitor, which finds the pill by its frame). Brightens on hover and shows an open hand.
private struct LessonGrabBarView: View {
    let pointerHover: LessonPointerHoverModel
    @State private var isHovered = false

    private static let barWidth: CGFloat = 76
    private static let barHeight: CGFloat = 20

    var body: some View {
        Capsule()
            .fill(isHovered ? DS.Colors.surface4 : DS.Colors.surface3)
            .overlay(Capsule().stroke(DS.Colors.borderSubtle, lineWidth: 1))
            .overlay(
                // Three short grip lines: reads as "hold and drag".
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule()
                            .fill(isHovered ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                            .frame(width: 14, height: 3)
                    }
                }
            )
            .frame(width: Self.barWidth, height: Self.barHeight)
            // Marks where the bar is, so the panel manager's mouse-down monitor can start the
            // window drag when it is pressed, and gives it the open-hand cursor.
            .background(LessonMoveHandleFrameMarker(pointerHover: pointerHover))
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
            .help("Drag to move")
            .accessibilityLabel("Move lesson")
    }
}

/// An invisible AppKit view the size of the grab bar. It does not take the press itself (`mouseDownCanMoveWindow`
/// is ignored for this panel, and SwiftUI hit-tests on its own); it gives the manager the bar's frame, and shows an
/// open hand over it. A tracking area with `.activeAlways` is used for the cursor because SwiftUI's hover and
/// ordinary cursor rects only work while the app is active, and this panel never activates it.
private struct LessonMoveHandleFrameMarker: NSViewRepresentable {
    let pointerHover: LessonPointerHoverModel

    func makeNSView(context: Context) -> NSView {
        let markerView = OpenHandCursorView()
        pointerHover.moveHandleView = markerView
        return markerView
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        pointerHover.moveHandleView = nsView
    }

    private final class OpenHandCursorView: NSView {
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        }

        override func cursorUpdate(with event: NSEvent) { NSCursor.openHand.set() }
        override func mouseEntered(with event: NSEvent) { NSCursor.openHand.set() }
    }
}
