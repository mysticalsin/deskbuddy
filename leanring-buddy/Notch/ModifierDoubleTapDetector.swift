//
//  ModifierDoubleTapDetector.swift
//  leanring-buddy
//
//  Pure state machine that recognises a double-tap of the Control key on its
//  own. It knows nothing about CGEvent: ControlDoubleTapMonitor converts each
//  tapped event into a ModifierKeyboardInput and feeds it here, which keeps the
//  timing rules unit-testable (see tools/logic-tests/notch).
//
//  Rules:
//  - two Control press-release cycles, first press to second release within
//    `maximumTotalDuration` (350 ms);
//  - each press is released within `maximumPressDuration` (250 ms);
//  - no other modifier and no other key is involved at any point. In
//    particular Ctrl+Option (push-to-talk) and Ctrl+<key> never count.
//

import Foundation

enum ModifierKey: Hashable {
    case control
    case option
    case command
    case shift
    case function
}

/// One keyboard event as seen by the detector.
struct ModifierKeyboardInput {
    /// Seconds on a monotonic clock (for example the CGEvent timestamp).
    var timestamp: TimeInterval
    /// Modifiers held after this event. Caps Lock is deliberately not a
    /// member: it is a latched toggle, not a key the user is holding.
    var activeModifiers: Set<ModifierKey>
    /// True for any non-modifier key event (keyDown). Pressing a regular key
    /// while Control is held makes it a shortcut, not a tap.
    var isOtherKeyEvent: Bool
}

struct ModifierDoubleTapDetector {
    var maximumTotalDuration: TimeInterval = 0.35
    var maximumPressDuration: TimeInterval = 0.25

    private var isControlCurrentlyPressedAlone = false
    private var currentControlPressStartTime: TimeInterval = 0
    private var firstControlPressStartTime: TimeInterval = 0
    private var completedControlTapCount = 0

    /// Set when another modifier or key joined in. Everything is ignored until
    /// every modifier is released, so that letting go of Option during
    /// Ctrl+Option does not look like a fresh Control press.
    private var isWaitingForAllModifiersToBeReleased = false

    /// Feeds one event. Returns true exactly when this event completes a
    /// valid Control double-tap.
    mutating func process(_ keyboardInput: ModifierKeyboardInput) -> Bool {
        if keyboardInput.isOtherKeyEvent {
            discardTapSequence(waitForAllModifiersToBeReleased: !keyboardInput.activeModifiers.isEmpty)
            return false
        }

        let activeModifiers = keyboardInput.activeModifiers

        if isWaitingForAllModifiersToBeReleased {
            if activeModifiers.isEmpty {
                isWaitingForAllModifiersToBeReleased = false
            }
            return false
        }

        if activeModifiers == [.control] {
            handleControlPressedAlone(at: keyboardInput.timestamp)
            return false
        }

        if activeModifiers.isEmpty {
            return handleAllModifiersReleased(at: keyboardInput.timestamp)
        }

        // Any other combination (Ctrl+Option, Shift, Command…) breaks the tap.
        discardTapSequence(waitForAllModifiersToBeReleased: true)
        return false
    }

    private mutating func handleControlPressedAlone(at timestamp: TimeInterval) {
        // Repeated flagsChanged events while Control stays down are ignored.
        guard !isControlCurrentlyPressedAlone else { return }

        let isFirstPressOfSequence = completedControlTapCount == 0
        let isSecondPressTooLate = !isFirstPressOfSequence
            && timestamp - firstControlPressStartTime > maximumTotalDuration

        if isFirstPressOfSequence || isSecondPressTooLate {
            // A late second press starts a new sequence instead of being lost.
            completedControlTapCount = 0
            firstControlPressStartTime = timestamp
        }

        isControlCurrentlyPressedAlone = true
        currentControlPressStartTime = timestamp
    }

    private mutating func handleAllModifiersReleased(at timestamp: TimeInterval) -> Bool {
        guard isControlCurrentlyPressedAlone else { return false }
        isControlCurrentlyPressedAlone = false

        let controlPressDuration = timestamp - currentControlPressStartTime
        if controlPressDuration > maximumPressDuration {
            discardTapSequence(waitForAllModifiersToBeReleased: false)
            return false
        }

        completedControlTapCount += 1
        guard completedControlTapCount >= 2 else { return false }

        let totalDoubleTapDuration = timestamp - firstControlPressStartTime
        if totalDoubleTapDuration <= maximumTotalDuration {
            discardTapSequence(waitForAllModifiersToBeReleased: false)
            return true
        }

        // The pair was too slow, but this tap was valid on its own: keep it as
        // the first tap of a new sequence so tap-pause-tap-tap still fires.
        completedControlTapCount = 1
        firstControlPressStartTime = currentControlPressStartTime
        return false
    }

    private mutating func discardTapSequence(waitForAllModifiersToBeReleased: Bool) {
        isControlCurrentlyPressedAlone = false
        completedControlTapCount = 0
        if waitForAllModifiersToBeReleased {
            isWaitingForAllModifiersToBeReleased = true
        }
    }
}
