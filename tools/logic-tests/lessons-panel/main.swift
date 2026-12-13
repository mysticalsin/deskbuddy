// Standalone logic tests for the hologram lesson panel's window setup: the
// level it actually ends up at (setting `isFloatingPanel` after `level` used to
// reset it to the floating level, 3), transparency, Spaces behaviour and focus.
// Compiled together with the app sources listed in sources.txt (see ../run.sh).

import AppKit

var passedCheckCount = 0
var failedCheckNames: [String] = []
func check(_ condition: Bool, _ checkName: String) {
    if condition { passedCheckCount += 1 } else { failedCheckNames.append(checkName) }
}

print("== lesson panel window")
do {
    let lessonPanel = LessonStagePanel.makeHologramPanel(contentRect: NSRect(x: 100, y: 100, width: 990, height: 614))
    check(lessonPanel.level.rawValue == 25, "the panel sits at level 25 (under the notch at 26), not the floating level")
    check(lessonPanel.level == LessonStagePanel.lessonStageWindowLevel, "the level is the documented lesson level")
    check(lessonPanel.styleMask.contains(.nonactivatingPanel) && lessonPanel.styleMask.contains(.borderless), "borderless and non-activating, so showing it never steals focus")
    check(!lessonPanel.isOpaque && lessonPanel.backgroundColor == .clear && !lessonPanel.hasShadow, "fully transparent: no fill, no window shadow")
    check(lessonPanel.collectionBehavior.contains(.canJoinAllSpaces) && lessonPanel.collectionBehavior.contains(.fullScreenAuxiliary), "shows on every Space and over full-screen apps")
    check(lessonPanel.canBecomeKey && !lessonPanel.canBecomeMain, "can take keys for Esc and orbit, never becomes main")
    check(lessonPanel.isMovable && !lessonPanel.isMovableByWindowBackground, "movable, but a plain drag on the object orbits instead of moving")
    check(!lessonPanel.hidesOnDeactivate, "stays up when another app is in front")
}

print("== lesson panel click-through")
do {
    // Pointer over the object: the panel takes mouse events (orbit, Option-drag, click).
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: true, isPointerOverControls: false, isMouseButtonHeld: false, isCurrentlyIgnoring: true) == false, "over the object the panel takes mouse events")
    // Pointer over the transparent area: scroll and clicks go to the app underneath.
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: false, isPointerOverControls: false, isMouseButtonHeld: false, isCurrentlyIgnoring: false) == true, "over empty panel the events pass through to the app underneath")
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: false, isPointerOverControls: true, isMouseButtonHeld: false, isCurrentlyIgnoring: true) == false, "the close and move controls stay clickable over empty panel")
    // Mid-drag the state is frozen, so an orbit that leaves the object is not cut off.
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: false, isPointerOverControls: false, isMouseButtonHeld: true, isCurrentlyIgnoring: false) == false, "a held button keeps the current state (not ignoring)")
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: true, isPointerOverControls: false, isMouseButtonHeld: true, isCurrentlyIgnoring: true) == true, "a held button keeps the current state (ignoring)")
    // Outside the panel nothing reaches it anyway: leave the state alone.
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: false, isPointerOverObject: false, isPointerOverControls: false, isMouseButtonHeld: false, isCurrentlyIgnoring: false) == false, "outside the panel the state is unchanged")
    // Window point (origin bottom-left) to page CSS pixels (origin top-left).
    let unflipped = LessonPanelHitTesting.pagePoint(fromViewPoint: CGPoint(x: 100, y: 40), viewHeight: 600, isViewFlipped: false)
    check(unflipped == CGPoint(x: 100, y: 560), "bottom-left view coordinates are flipped to top-left page coordinates")
    let flipped = LessonPanelHitTesting.pagePoint(fromViewPoint: CGPoint(x: 100, y: 40), viewHeight: 600, isViewFlipped: true)
    check(flipped == CGPoint(x: 100, y: 40), "a flipped view already has a top-left origin")
    // The controls region: the move handle through the panel's right edge, over the handle's own height.
    let controlsRegion = LessonPanelHitTesting.controlsRegion(moveHandleFrame: CGRect(x: 880, y: 560, width: 26, height: 26), panelWidth: 990)
    check(controlsRegion.contains(CGPoint(x: 960, y: 570)), "the close button, right of the handle, is inside the controls region")
    check(!controlsRegion.contains(CGPoint(x: 500, y: 570)), "the middle of the panel is not")
}

print("")
print("lessons-panel: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    for failedCheckName in failedCheckNames { print("  FAILED: \(failedCheckName)") }
    exit(1)
}
