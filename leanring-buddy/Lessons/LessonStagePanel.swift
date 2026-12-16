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
        // No box and no shadow of any kind: the object separates from the desktop by the scene's cool rim light.
        lessonPanel.hasShadow = false
        lessonPanel.hidesOnDeactivate = false
        lessonPanel.isReleasedWhenClosed = false
        lessonPanel.isExcludedFromWindowsMenu = true
        lessonPanel.isMovable = true
        // A left-drag on the object orbits it; a left-drag on the empty space around it,
        // on the grab bar, or Option + drag anywhere moves the panel, all started by the app with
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
    /// under it, and the empty space just around it is the grab area for moving the panel; the grab bar and the
    /// close button count as interactive too. Beyond that the panel stays click-through. While a mouse button is held the state
    /// is frozen, so an orbit drag that leaves the object is not cut off, and a drag that starts outside is not
    /// grabbed half way. Outside the panel nothing reaches it, so the state is left alone.
    static func shouldIgnoreMouseEvents(
        isPointerInsidePanel: Bool,
        isPointerOverObject: Bool,
        isPointerNearObject: Bool,
        isPointerOverControls: Bool,
        isMouseButtonHeld: Bool,
        isCurrentlyIgnoring: Bool
    ) -> Bool {
        guard isPointerInsidePanel, !isMouseButtonHeld else { return isCurrentlyIgnoring }
        return !(isPointerOverObject || isPointerNearObject || isPointerOverControls)
    }

    /// View point (AppKit, origin bottom-left unless the view is flipped) to page CSS pixels (origin top-left).
    static func pagePoint(fromViewPoint viewPoint: CGPoint, viewHeight: CGFloat, isViewFlipped: Bool) -> CGPoint {
        CGPoint(x: viewPoint.x, y: isViewFlipped ? viewPoint.y : viewHeight - viewPoint.y)
    }

    /// The hover controls: the grab bar (centred on the top edge) and the close button in the top-right corner
    /// (a 26 pt button with 10 pt padding, so 56 x 46 pt of corner is generous). Window coordinates, origin bottom-left.
    static func controlsRegions(moveHandleFrame: CGRect, panelSize: CGSize) -> [CGRect] {
        let closeCornerSize = CGSize(width: 56, height: 46)
        let closeCorner = CGRect(x: panelSize.width - closeCornerSize.width, y: panelSize.height - closeCornerSize.height, width: closeCornerSize.width, height: closeCornerSize.height)
        return [moveHandleFrame, closeCorner]
    }
}
