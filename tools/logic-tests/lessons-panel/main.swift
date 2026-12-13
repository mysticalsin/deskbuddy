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

print("")
print("lessons-panel: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    for failedCheckName in failedCheckNames { print("  FAILED: \(failedCheckName)") }
    exit(1)
}
