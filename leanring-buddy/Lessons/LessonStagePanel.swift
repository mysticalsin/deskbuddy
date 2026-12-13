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
