// Standalone logic tests for the notch: NotchGeometry and ModifierDoubleTapDetector.
// Compiled together with the app sources listed in sources.txt (see ../run.sh).

import CoreGraphics
import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

func isApproximatelyEqual(_ firstRect: CGRect, _ secondRect: CGRect) -> Bool {
    let tolerance: CGFloat = 0.001
    return abs(firstRect.minX - secondRect.minX) < tolerance
        && abs(firstRect.minY - secondRect.minY) < tolerance
        && abs(firstRect.width - secondRect.width) < tolerance
        && abs(firstRect.height - secondRect.height) < tolerance
}

// MARK: - NotchGeometry

print("NotchGeometry")

// 14-inch MacBook Pro: 1512x982 points, 32 pt notch inset, ~185 pt notch.
let macBookScreenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
let macBookMetrics = NotchScreenMetrics(
    screenFrame: macBookScreenFrame,
    safeAreaTopInset: 32,
    auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 663, height: 32),
    auxiliaryTopRightArea: CGRect(x: 849, y: 950, width: 663, height: 32)
)
let macBookLayout = NotchGeometry.layout(for: macBookMetrics)
check(macBookLayout.hasHardwareNotch, "notched MacBook: detects hardware notch")
check(isApproximatelyEqual(macBookLayout.notchRect, CGRect(x: 663, y: 950, width: 186, height: 32)),
      "notched MacBook: notch rect is the gap between the auxiliary areas")
check(abs(macBookLayout.panelFrame.midX - macBookLayout.notchRect.midX) < 0.001,
      "notched MacBook: panel centred on the notch")
check(macBookLayout.panelFrame.maxY == macBookScreenFrame.maxY,
      "notched MacBook: panel top-aligned with the screen")
check(macBookLayout.panelFrame.size == NotchGeometry.defaultPanelCanvasSize,
      "notched MacBook: panel uses the canvas size")

// External 2560x1440 display without a notch.
let externalScreenFrame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
let externalMetrics = NotchScreenMetrics(
    screenFrame: externalScreenFrame,
    safeAreaTopInset: 0,
    auxiliaryTopLeftArea: nil,
    auxiliaryTopRightArea: nil
)
let externalLayout = NotchGeometry.layout(for: externalMetrics)
check(!externalLayout.hasHardwareNotch, "external display: no hardware notch")
check(isApproximatelyEqual(externalLayout.notchRect, CGRect(x: 1180, y: 1408, width: 200, height: 32)),
      "external display: synthetic 200x32 pill centred at the top")

// Inset reported but auxiliary areas missing: still treated as no notch.
let insetOnlyMetrics = NotchScreenMetrics(
    screenFrame: externalScreenFrame,
    safeAreaTopInset: 24,
    auxiliaryTopLeftArea: nil,
    auxiliaryTopRightArea: nil
)
check(!NotchGeometry.layout(for: insetOnlyMetrics).hasHardwareNotch,
      "inset without auxiliary areas: falls back to synthetic pill")

// Secondary display left of and above the primary display.
let secondaryScreenFrame = CGRect(x: -1920, y: 300, width: 1920, height: 1080)
let secondaryMetrics = NotchScreenMetrics(
    screenFrame: secondaryScreenFrame,
    safeAreaTopInset: 0,
    auxiliaryTopLeftArea: nil,
    auxiliaryTopRightArea: nil
)
let secondaryLayout = NotchGeometry.layout(for: secondaryMetrics)
check(isApproximatelyEqual(secondaryLayout.notchRect, CGRect(x: -1060, y: 1348, width: 200, height: 32)),
      "secondary screen offset: pill uses the screen's own origin")
check(secondaryLayout.panelFrame.maxY == secondaryScreenFrame.maxY,
      "secondary screen offset: panel top-aligned with that screen")
check(secondaryScreenFrame.contains(secondaryLayout.panelFrame),
      "secondary screen offset: panel stays on that screen")

// Notched laptop placed as a secondary display with a global origin offset,
// auxiliary areas reported in screen-local coordinates.
let offsetMacBookMetrics = NotchScreenMetrics(
    screenFrame: CGRect(x: 2560, y: -200, width: 1512, height: 982),
    safeAreaTopInset: 32,
    auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 663, height: 32),
    auxiliaryTopRightArea: CGRect(x: 849, y: 950, width: 663, height: 32)
)
check(isApproximatelyEqual(NotchGeometry.layout(for: offsetMacBookMetrics).notchRect,
                           CGRect(x: 3223, y: 750, width: 186, height: 32)),
      "offset notched screen: notch rect follows the screen origin")

let surfaceFrame = NotchGeometry.surfaceFrameInScreenCoordinates(
    surfaceSize: CGSize(width: 220, height: 32),
    panelFrame: macBookLayout.panelFrame
)
check(abs(surfaceFrame.midX - macBookLayout.notchRect.midX) < 0.001 && surfaceFrame.maxY == macBookScreenFrame.maxY,
      "surface frame: top-centred on the notch")

// MARK: - ModifierDoubleTapDetector

print("ModifierDoubleTapDetector")

func flagsChanged(_ timestamp: TimeInterval, _ activeModifiers: Set<ModifierKey>) -> ModifierKeyboardInput {
    ModifierKeyboardInput(timestamp: timestamp, activeModifiers: activeModifiers, isOtherKeyEvent: false)
}

func keyDown(_ timestamp: TimeInterval, _ activeModifiers: Set<ModifierKey>) -> ModifierKeyboardInput {
    ModifierKeyboardInput(timestamp: timestamp, activeModifiers: activeModifiers, isOtherKeyEvent: true)
}

/// Feeds every input and returns how many double-taps were detected.
func detectedDoubleTapCount(_ keyboardInputs: [ModifierKeyboardInput]) -> Int {
    var modifierDoubleTapDetector = ModifierDoubleTapDetector()
    return keyboardInputs.filter { modifierDoubleTapDetector.process($0) }.count
}

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.06, []),
    flagsChanged(10.15, [.control]),
    flagsChanged(10.22, []),
]) == 1, "double-tap positive: two quick Control taps fire once")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.08, []),
    flagsChanged(10.30, [.control]),
    flagsChanged(10.40, []),
]) == 0, "too slow: 400 ms total does not fire")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.08, []),
    flagsChanged(10.30, [.control]),
    flagsChanged(10.40, []),
    flagsChanged(10.50, [.control]),
    flagsChanged(10.56, []),
]) == 1, "too slow then quick: a late tap starts a new sequence")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.03, [.control, .option]),
    flagsChanged(10.60, [.control]),
    flagsChanged(10.62, []),
    flagsChanged(10.70, [.control]),
    flagsChanged(10.75, []),
]) == 0, "Ctrl+Option push-to-talk: never fires, even with a Control tap after it")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.04, [.control, .option]),
    flagsChanged(10.08, [.option]),
    flagsChanged(10.10, []),
    flagsChanged(10.15, [.control]),
    flagsChanged(10.20, []),
]) == 0, "quick Ctrl+Option chord followed by one Control tap: does not fire")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    keyDown(10.03, [.control]),
    flagsChanged(10.06, []),
    flagsChanged(10.12, [.control]),
    flagsChanged(10.18, []),
]) == 0, "Ctrl+key: a shortcut is not a tap")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.30, []),
]) == 0, "single long press: does not fire")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.27, []),
    flagsChanged(10.29, [.control]),
    flagsChanged(10.33, []),
]) == 0, "first press held over 250 ms: does not fire")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.05, []),
    keyDown(10.08, []),
    flagsChanged(10.12, [.control]),
    flagsChanged(10.17, []),
]) == 0, "key typed between taps: does not fire")

check(detectedDoubleTapCount([
    flagsChanged(10.00, [.control]),
    flagsChanged(10.05, []),
    flagsChanged(10.10, [.control]),
    flagsChanged(10.15, []),
    flagsChanged(10.20, [.control]),
    flagsChanged(10.25, []),
]) == 1, "triple tap: fires once, the third tap starts a new sequence")

// MARK: - Summary

let totalCheckCount = passedCheckCount + failedCheckNames.count
print("\nnotch logic tests: \(passedCheckCount)/\(totalCheckCount) passed")
if !failedCheckNames.isEmpty {
    print("failed: \(failedCheckNames.joined(separator: "; "))")
    exit(1)
}
