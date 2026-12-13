//
//  LessonStagePanel.swift
//  leanring-buddy
//
//  The window that holds a hologram lesson, and its configuration in one place
//  so the setup is tested (tools/logic-tests/lessons-panel). Borderless and
//  non-activating, fully transparent, on every Space and over full-screen apps,
//  at level 25: under the notch (26) and the consent card (27).
//

import AppKit

/// Borderless non-activating panel that can still become key, so a click on
/// the lesson reaches the page and Esc works while it is focused.
final class LessonStagePanel: NSPanel {
    /// One below the notch panel (26) and two below the consent card (27); the same level as the picture card.
    static let lessonStageWindowLevel = NSWindow.Level(rawValue: 25)

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    /// A panel configured for hologram mode. `level` is set last on purpose:
    /// setting `isFloatingPanel` resets the level to the floating level (3),
    /// which used to leave lessons under other overlays.
    static func makeHologramPanel(contentRect: NSRect) -> LessonStagePanel {
        let lessonPanel = LessonStagePanel(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        lessonPanel.isFloatingPanel = true
        lessonPanel.isOpaque = false
        lessonPanel.backgroundColor = .clear
        // No box, so no window shadow either: the page draws its own soft drop shadow under the object.
        lessonPanel.hasShadow = false
        lessonPanel.hidesOnDeactivate = false
        lessonPanel.isReleasedWhenClosed = false
        lessonPanel.isExcludedFromWindowsMenu = true
        lessonPanel.isMovable = true
        // Plain left-drag on the page orbits the model; moving the panel is
        // Option + drag or the hover move handle, both started by the app with
        // `performDrag` (see `LessonStagePanelManager.installMouseDownMonitor`).
        lessonPanel.isMovableByWindowBackground = false
        lessonPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        lessonPanel.level = lessonStageWindowLevel
        return lessonPanel
    }
}

/// Decides when the transparent panel takes mouse events and when it lets them through to the app underneath
/// (a scroll over empty panel should scroll that app, not be swallowed by the lesson). Pure, so it is tested
/// in tools/logic-tests/lessons-panel; the panel manager feeds it from its pointer poll.
nonisolated enum LessonPanelHitTesting {
    /// The new value for `ignoresMouseEvents`. The pointer is "over" the object when the page says a part is
    /// under it; the close and move controls count as interactive too. While a mouse button is held the state
    /// is frozen, so an orbit drag that leaves the object is not cut off, and a drag that starts outside is not
    /// grabbed half way. Outside the panel nothing reaches it, so the state is left alone.
    static func shouldIgnoreMouseEvents(
        isPointerInsidePanel: Bool,
        isPointerOverObject: Bool,
        isPointerOverControls: Bool,
        isMouseButtonHeld: Bool,
        isCurrentlyIgnoring: Bool
    ) -> Bool {
        guard isPointerInsidePanel, !isMouseButtonHeld else { return isCurrentlyIgnoring }
        return !(isPointerOverObject || isPointerOverControls)
    }

    /// View point (AppKit, origin bottom-left unless the view is flipped) to page CSS pixels (origin top-left).
    static func pagePoint(fromViewPoint viewPoint: CGPoint, viewHeight: CGFloat, isViewFlipped: Bool) -> CGPoint {
        CGPoint(x: viewPoint.x, y: isViewFlipped ? viewPoint.y : viewHeight - viewPoint.y)
    }

    /// The hover controls (move handle, then the close button) sit in the top-right corner: from the handle's
    /// left edge to the panel's right edge, over the handle's height.
    static func controlsRegion(moveHandleFrame: CGRect, panelWidth: CGFloat) -> CGRect {
        CGRect(x: moveHandleFrame.minX, y: moveHandleFrame.minY, width: max(0, panelWidth - moveHandleFrame.minX), height: moveHandleFrame.height)
    }
}
