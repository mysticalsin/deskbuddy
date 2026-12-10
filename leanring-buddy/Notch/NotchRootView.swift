//
//  NotchRootView.swift
//  leanring-buddy
//
//  Root SwiftUI view of one screen's notch panel. Draws a black surface that
//  reads as an extension of the hardware notch: collapsed it hugs the notch
//  (or a 200x32 virtual notch), expanded it grows downwards out of it and
//  shows the activity, the live waveform, the streamed reply and the chat
//  composer. The panel around it is a transparent, click-through canvas.
//

import SwiftUI

struct NotchRootView: View {
    @ObservedObject var viewModel: NotchViewModel
    @ObservedObject var screenPresentation: NotchScreenPresentation

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionEnabled

    var body: some View {
        surface
            .onGeometryChange(for: CGSize.self) { geometryProxy in
                geometryProxy.size
            } action: { renderedSurfaceSize in
                screenPresentation.reportRenderedSurfaceSize(renderedSurfaceSize)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // The panel overlaps the camera housing; the surface must be drawn
            // right up to the top edge instead of below the notch safe area.
            .ignoresSafeArea()
    }

    // MARK: - Surface

    private var isShowingExpandedSurface: Bool {
        viewModel.isExpanded && screenPresentation.isSelectedForExpandedSurface
    }

    @ViewBuilder
    private var surface: some View {
        if isReduceMotionEnabled {
            // Reduce Motion: no growing shape. The collapsed and expanded
            // surfaces cross-dissolve in place instead.
            ZStack(alignment: .top) {
                if isShowingExpandedSurface {
                    expandedContent
                        .frame(width: expandedSurfaceBodyWidth, alignment: .top)
                        .modifier(NotchSurfaceBackground(shapeMetrics: .expanded))
                        .transition(.opacity)
                } else {
                    collapsedPill
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: DS.Animation.normal), value: isShowingExpandedSurface)
        } else {
            // One continuous black shape whose frame and corner radii animate
            // between the notch and the expanded card, so it grows out of the
            // notch rather than appearing beside it.
            ZStack(alignment: .top) {
                if isShowingExpandedSurface {
                    expandedContent
                        .transition(.asymmetric(
                            insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.12)),
                            removal: .opacity.animation(.easeIn(duration: 0.1))
                        ))
                } else {
                    // Fixed size so the outgoing pill never stretches the
                    // surface while the expanded content takes over.
                    collapsedPillContent
                        .frame(width: collapsedPillBodyWidth, height: screenPresentation.notchSize.height)
                        .transition(.opacity.animation(.easeInOut(duration: 0.12)))
                }
            }
            .frame(
                width: isShowingExpandedSurface ? expandedSurfaceBodyWidth : collapsedPillBodyWidth,
                height: isShowingExpandedSurface ? nil : screenPresentation.notchSize.height,
                alignment: .top
            )
            .modifier(NotchSurfaceBackground(
                shapeMetrics: isShowingExpandedSurface ? .expanded : collapsedShapeMetrics
            ))
            .contentShape(Rectangle())
            // Only the collapsed pill is clickable as a whole; when expanded
            // the gesture is masked off so it cannot steal clicks from the
            // composer field or the buttons.
            .gesture(
                TapGesture().onEnded { screenPresentation.onCollapsedPillClicked?() },
                including: isShowingExpandedSurface ? .subviews : .all
            )
            .modifier(CollapsedPillHoverFeedback(isEnabled: !isShowingExpandedSurface, isReduceMotionEnabled: false))
            .animation(.spring(response: 0.42, dampingFraction: 0.8), value: isShowingExpandedSurface)
            .animation(.easeOut(duration: DS.Animation.normal), value: collapsedPillBodyWidth)
        }
    }

    /// Standalone collapsed pill, used by the Reduce Motion path.
    private var collapsedPill: some View {
        collapsedPillContent
            .frame(width: collapsedPillBodyWidth, height: screenPresentation.notchSize.height)
            .modifier(NotchSurfaceBackground(shapeMetrics: collapsedShapeMetrics))
            .contentShape(Rectangle())
            .onTapGesture {
                screenPresentation.onCollapsedPillClicked?()
            }
            .modifier(CollapsedPillHoverFeedback(isEnabled: true, isReduceMotionEnabled: true))
    }

    private var expandedContent: some View {
        NotchExpandedContentView(viewModel: viewModel)
            .padding(.top, screenPresentation.notchSize.height)
    }

    // MARK: - Collapsed pill

    /// The glyph shown in the collapsed pill. On a hardware notch the idle
    /// pill has no glyph at all so it disappears into the camera housing.
    private var collapsedStatusGlyph: NotchCollapsedStatusGlyph? {
        if viewModel.isChatComposerOpen { return .composerOpenElsewhere }
        switch viewModel.activity {
        case .listening: return .listening
        case .thinking: return .thinking
        case .speaking: return .speaking
        case .copiedReplyBecauseMuted: return .muted
        case .error: return .error
        case .idle:
            return screenPresentation.hasHardwareNotch ? nil : .idlePresence
        }
    }

    /// Width of the side "ear" that carries a glyph next to a hardware notch.
    private let hardwareNotchGlyphEarWidth: CGFloat = 28

    private var collapsedPillBodyWidth: CGFloat {
        let notchWidth = screenPresentation.notchSize.width
        guard screenPresentation.hasHardwareNotch, collapsedStatusGlyph != nil else { return notchWidth }
        return notchWidth + hardwareNotchGlyphEarWidth * 2
    }

    private var collapsedShapeMetrics: NotchSurfaceShapeMetrics {
        screenPresentation.hasHardwareNotch ? .collapsedHardwareNotch : .collapsedVirtualNotch
    }

    @ViewBuilder
    private var collapsedPillContent: some View {
        if let collapsedStatusGlyph {
            if screenPresentation.hasHardwareNotch {
                // The camera sits in the middle, so the glyph goes in the left ear.
                HStack(spacing: 0) {
                    NotchCollapsedStatusGlyphView(statusGlyph: collapsedStatusGlyph)
                        .frame(width: hardwareNotchGlyphEarWidth)
                    Spacer(minLength: 0)
                }
            } else {
                NotchCollapsedStatusGlyphView(statusGlyph: collapsedStatusGlyph)
            }
        } else {
            Color.clear
        }
    }

    private var expandedSurfaceBodyWidth: CGFloat {
        max(380, screenPresentation.notchSize.width + 140)
    }
}

// MARK: - Surface shape

struct NotchSurfaceShapeMetrics: Equatable {
    var bottomCornerRadius: CGFloat
    var topFilletRadius: CGFloat

    static let collapsedHardwareNotch = NotchSurfaceShapeMetrics(bottomCornerRadius: 9, topFilletRadius: 4)
    static let collapsedVirtualNotch = NotchSurfaceShapeMetrics(bottomCornerRadius: 12, topFilletRadius: 6)
    static let expanded = NotchSurfaceShapeMetrics(bottomCornerRadius: 24, topFilletRadius: 12)
}

/// A notch silhouette: flush with the top edge, concave fillets flaring into
/// the top corners (like the hardware notch meeting the bezel) and rounded
/// bottom corners. The fillets sit inside the shape's rect, one radius wide on
/// each side, so callers pad their content horizontally by `topFilletRadius`.
struct NotchSurfaceShape: Shape {
    var bottomCornerRadius: CGFloat
    var topFilletRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(bottomCornerRadius, topFilletRadius) }
        set {
            bottomCornerRadius = newValue.first
            topFilletRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let bodyMinX = rect.minX + topFilletRadius
        let bodyMaxX = rect.maxX - topFilletRadius
        let clampedBottomCornerRadius = min(bottomCornerRadius, (bodyMaxX - bodyMinX) / 2, rect.height / 2)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: bodyMinX, y: rect.minY + topFilletRadius),
            control: CGPoint(x: bodyMinX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: bodyMinX, y: rect.maxY - clampedBottomCornerRadius))
        path.addQuadCurve(
            to: CGPoint(x: bodyMinX + clampedBottomCornerRadius, y: rect.maxY),
            control: CGPoint(x: bodyMinX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: bodyMaxX - clampedBottomCornerRadius, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: bodyMaxX, y: rect.maxY - clampedBottomCornerRadius),
            control: CGPoint(x: bodyMaxX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: bodyMaxX, y: rect.minY + topFilletRadius))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: bodyMaxX, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

/// Pads the content for the fillets, fills it with the notch black and clips
/// to the notch silhouette.
private struct NotchSurfaceBackground: ViewModifier {
    let shapeMetrics: NotchSurfaceShapeMetrics

    func body(content: Content) -> some View {
        let notchSurfaceShape = NotchSurfaceShape(
            bottomCornerRadius: shapeMetrics.bottomCornerRadius,
            topFilletRadius: shapeMetrics.topFilletRadius
        )
        content
            .padding(.horizontal, shapeMetrics.topFilletRadius)
            // Pure black, not a DS surface colour: it has to match the
            // physical notch so the two read as one object.
            .background(notchSurfaceShape.fill(Color.black))
            .clipShape(notchSurfaceShape)
    }
}

/// Hover feedback for the clickable collapsed pill: a slight swell out of the
/// notch, or (with Reduce Motion) a faint rim instead of any movement.
private struct CollapsedPillHoverFeedback: ViewModifier {
    let isEnabled: Bool
    let isReduceMotionEnabled: Bool

    @State private var isHovered = false

    func body(content: Content) -> some View {
        let isShowingHover = isEnabled && isHovered
        content
            .scaleEffect(isShowingHover && !isReduceMotionEnabled ? 1.06 : 1, anchor: .top)
            .overlay(alignment: .bottom) {
                if isShowingHover && isReduceMotionEnabled {
                    Capsule()
                        .fill(DS.Colors.borderStrong)
                        .frame(width: 24, height: 2)
                        .padding(.bottom, 3)
                }
            }
            .animation(.easeOut(duration: DS.Animation.fast), value: isShowingHover)
            .pointerCursor(isEnabled: isEnabled)
            .onHover { isHovering in
                isHovered = isHovering
            }
    }
}
