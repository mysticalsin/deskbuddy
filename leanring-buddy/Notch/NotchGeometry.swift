//
//  NotchGeometry.swift
//  leanring-buddy
//
//  Pure geometry for the notch surfaces. Everything here takes plain values
//  (screen frame, safe-area inset, auxiliary top areas) instead of NSScreen so
//  it can be unit-tested without AppKit (see tools/logic-tests/notch).
//
//  All rects use AppKit's global screen coordinate space: origin at the
//  bottom-left of the primary display, y grows upwards.
//

import CoreGraphics
import Foundation

/// The raw values read from one NSScreen. Built by NotchWindowManager from
/// `NSScreen.frame`, `safeAreaInsets.top`, `auxiliaryTopLeftArea` and
/// `auxiliaryTopRightArea`.
struct NotchScreenMetrics: Equatable {
    var screenFrame: CGRect
    var safeAreaTopInset: CGFloat
    var auxiliaryTopLeftArea: CGRect?
    var auxiliaryTopRightArea: CGRect?
}

/// Where the notch is on a screen, and the frame of the panel that hosts the
/// notch surfaces on that screen.
struct NotchLayout: Equatable {
    /// The hardware notch, or the synthetic pill on screens without one.
    var notchRect: CGRect
    var hasHardwareNotch: Bool
    /// The transparent panel canvas. It is top-aligned with the screen and
    /// horizontally centred on the notch. The visible surface is drawn at its
    /// top centre and grows downwards from the notch.
    var panelFrame: CGRect
}

enum NotchGeometry {
    /// Size of the virtual notch drawn on displays without a camera housing.
    static let syntheticNotchSize = CGSize(width: 200, height: 32)

    /// Size of the transparent panel canvas. Large enough for the expanded
    /// surface plus its window shadow. Only the visible surface is hit-testable.
    static let defaultPanelCanvasSize = CGSize(width: 480, height: 380)

    /// Finds the notch on a screen. A screen has a hardware notch when it
    /// reports a top safe-area inset and both auxiliary top areas: the notch is
    /// the gap between those two areas. Only the widths of the auxiliary areas
    /// are used, so the result does not depend on whether AppKit reports them
    /// in screen-local or global coordinates.
    static func notchRect(for screenMetrics: NotchScreenMetrics) -> (notchRect: CGRect, hasHardwareNotch: Bool) {
        let screenFrame = screenMetrics.screenFrame

        if screenMetrics.safeAreaTopInset > 0,
           let auxiliaryTopLeftArea = screenMetrics.auxiliaryTopLeftArea,
           let auxiliaryTopRightArea = screenMetrics.auxiliaryTopRightArea {
            let hardwareNotchWidth = screenFrame.width - auxiliaryTopLeftArea.width - auxiliaryTopRightArea.width
            if hardwareNotchWidth > 0 {
                let hardwareNotchRect = CGRect(
                    x: screenFrame.minX + auxiliaryTopLeftArea.width,
                    y: screenFrame.maxY - screenMetrics.safeAreaTopInset,
                    width: hardwareNotchWidth,
                    height: screenMetrics.safeAreaTopInset
                )
                return (hardwareNotchRect, true)
            }
        }

        let syntheticNotchRect = CGRect(
            x: screenFrame.midX - syntheticNotchSize.width / 2,
            y: screenFrame.maxY - syntheticNotchSize.height,
            width: syntheticNotchSize.width,
            height: syntheticNotchSize.height
        )
        return (syntheticNotchRect, false)
    }

    /// Computes the notch rect and the panel canvas frame for one screen.
    static func layout(
        for screenMetrics: NotchScreenMetrics,
        panelCanvasSize: CGSize = defaultPanelCanvasSize
    ) -> NotchLayout {
        let (notchRect, hasHardwareNotch) = notchRect(for: screenMetrics)

        // The canvas must never be narrower than the notch itself, otherwise
        // the collapsed pill would be clipped on very wide virtual notches.
        let panelWidth = max(panelCanvasSize.width, notchRect.width)
        let panelHeight = max(panelCanvasSize.height, notchRect.height)

        let panelFrame = CGRect(
            x: notchRect.midX - panelWidth / 2,
            y: screenMetrics.screenFrame.maxY - panelHeight,
            width: panelWidth,
            height: panelHeight
        )

        return NotchLayout(notchRect: notchRect, hasHardwareNotch: hasHardwareNotch, panelFrame: panelFrame)
    }

    /// The on-screen rect of a surface of `surfaceSize` drawn at the top centre
    /// of the panel. Used to decide whether the pointer is over the visible
    /// surface (hit-testable) or over the transparent canvas (click-through).
    static func surfaceFrameInScreenCoordinates(surfaceSize: CGSize, panelFrame: CGRect) -> CGRect {
        let clampedSurfaceWidth = min(surfaceSize.width, panelFrame.width)
        let clampedSurfaceHeight = min(surfaceSize.height, panelFrame.height)
        return CGRect(
            x: panelFrame.midX - clampedSurfaceWidth / 2,
            y: panelFrame.maxY - clampedSurfaceHeight,
            width: clampedSurfaceWidth,
            height: clampedSurfaceHeight
        )
    }
}
