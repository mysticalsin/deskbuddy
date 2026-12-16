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
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: true, isPointerNearObject: true, isPointerOverControls: false, isMouseButtonHeld: false, isCurrentlyIgnoring: true) == false, "over the object the panel takes mouse events")
    // Pointer over the transparent area: scroll and clicks go to the app underneath.
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: false, isPointerNearObject: false, isPointerOverControls: false, isMouseButtonHeld: false, isCurrentlyIgnoring: false) == true, "over empty panel the events pass through to the app underneath")
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: false, isPointerNearObject: false, isPointerOverControls: true, isMouseButtonHeld: false, isCurrentlyIgnoring: true) == false, "the close and move controls stay clickable over empty panel")
    // Empty space around the object is the grab area for moving the panel: it takes events there, and is click-through beyond it.
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: false, isPointerNearObject: true, isPointerOverControls: false, isMouseButtonHeld: false, isCurrentlyIgnoring: true) == false, "the empty space around the object takes the press, so a drag there can move the panel")
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: false, isPointerNearObject: false, isPointerOverControls: false, isMouseButtonHeld: false, isCurrentlyIgnoring: false) == true, "far from the object the panel is still click-through")
    // Mid-drag the state is frozen, so an orbit that leaves the object is not cut off.
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: false, isPointerNearObject: false, isPointerOverControls: false, isMouseButtonHeld: true, isCurrentlyIgnoring: false) == false, "a held button keeps the current state (not ignoring)")
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: true, isPointerOverObject: true, isPointerNearObject: true, isPointerOverControls: false, isMouseButtonHeld: true, isCurrentlyIgnoring: true) == true, "a held button keeps the current state (ignoring)")
    // Outside the panel nothing reaches it anyway: leave the state alone.
    check(LessonPanelHitTesting.shouldIgnoreMouseEvents(isPointerInsidePanel: false, isPointerOverObject: false, isPointerNearObject: false, isPointerOverControls: false, isMouseButtonHeld: false, isCurrentlyIgnoring: false) == false, "outside the panel the state is unchanged")
    // Window point (origin bottom-left) to page CSS pixels (origin top-left).
    let unflipped = LessonPanelHitTesting.pagePoint(fromViewPoint: CGPoint(x: 100, y: 40), viewHeight: 600, isViewFlipped: false)
    check(unflipped == CGPoint(x: 100, y: 560), "bottom-left view coordinates are flipped to top-left page coordinates")
    let flipped = LessonPanelHitTesting.pagePoint(fromViewPoint: CGPoint(x: 100, y: 40), viewHeight: 600, isViewFlipped: true)
    check(flipped == CGPoint(x: 100, y: 40), "a flipped view already has a top-left origin")
    // The controls: the grab bar (centred on the top edge) and the close button (top-right corner).
    let grabBarFrame = CGRect(x: 459, y: 575, width: 72, height: 20)
    let controlsRegions = LessonPanelHitTesting.controlsRegions(moveHandleFrame: grabBarFrame, panelSize: CGSize(width: 990, height: 600))
    func isOverControls(_ point: CGPoint) -> Bool { controlsRegions.contains { $0.contains(point) } }
    check(isOverControls(CGPoint(x: 495, y: 585)), "the grab bar is a control")
    check(isOverControls(CGPoint(x: 970, y: 585)), "the close button, in the top-right corner, is a control")
    check(!isOverControls(CGPoint(x: 700, y: 585)), "the top edge between the grab bar and the close button is not")
    check(!isOverControls(CGPoint(x: 500, y: 300)), "the middle of the panel is not")
}

print("")
print("lessons-panel: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    for failedCheckName in failedCheckNames { print("  FAILED: \(failedCheckName)") }
    exit(1)
}
