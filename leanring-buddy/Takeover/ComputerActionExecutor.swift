//
//  ComputerActionExecutor.swift
//  leanring-buddy
//
//  Performs one computer-use action with synthetic CGEvents. Coordinates come
//  in as screenshot pixels and go out through TakeoverCoordinateMapping
//  (screenshot px → AppKit via DrawingCoordinateMapper → CGEvent top-left
//  global). Every event is tagged with `syntheticEventMarker` in
//  `eventSourceUserData` so EscapeInterruptMonitor can tell the agent's
//  events from the user's. Screenshots are taken by the session, not here.
//

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

nonisolated enum ComputerActionExecutionResult: Equatable, Sendable {
    /// Text for the tool_result ("OK", "X=512, Y=384").
    case completed(String)
    /// Sent back as an is_error tool_result.
    case failed(String)
    /// The user stopped the session mid-action; nothing goes back to the model.
    case interrupted
}

final class ComputerActionExecutor {
    /// "DESK" in ASCII; marks every event Deskbuddy posts during a takeover.
    static let syntheticEventMarker: Int64 = 0x4445_534B

    /// Called just before the agent moves the cursor (CGEvent global point),
    /// so the hand-back detector can follow it.
    var onAgentWillMoveCursor: ((CGPoint) -> Void)?

    private static let delayBetweenClicks: Duration = .milliseconds(40)
    private static let delayAfterPointerMove: Duration = .milliseconds(60)
    private static let delayBetweenKeyEvents: Duration = .milliseconds(25)
    private static let delayBetweenScrollClicks: Duration = .milliseconds(25)
    private static let dragStepCount = 12
    private static let stopPollInterval: Duration = .milliseconds(100)

    private let syntheticEventSource: CGEventSource?
    /// What the agent is currently holding down, released on stop so the
    /// user never gets a stuck button or key back.
    private var isLeftMouseButtonHeldByAgent = false
    private var keyComboHeldByAgent: TakeoverKeyCombo?

    init() {
        // A private event state keeps keys the user might be physically holding
        // out of our events' modifier flags.
        syntheticEventSource = CGEventSource(stateID: .privateState)
        syntheticEventSource?.userData = Self.syntheticEventMarker
        // Don't mute the user's own hardware events after we post: those are
        // how they take control back.
        syntheticEventSource?.localEventsSuppressionInterval = 0
    }

    // MARK: - Entry point

    /// `shouldStop` is checked between the parts of an action (each click,
    /// typing chunk, wait slice). Returns `.interrupted` once it is true.
    func execute(
        _ computerAction: TakeoverComputerAction,
        coordinateMapping: TakeoverCoordinateMapping,
        shouldStop: () -> Bool
    ) async -> ComputerActionExecutionResult {
        if shouldStop() { return .interrupted }

        switch computerAction {
        case .screenshot:
            return .failed("Screenshots are taken by the session.")

        case .cursorPosition:
            guard let screenshotPoint = coordinateMapping.screenshotPoint(fromCGEventPoint: currentCursorLocation()) else {
                return .completed("The pointer is on another display, outside this screenshot.")
            }
            return .completed("X=\(Int(screenshotPoint.x.rounded())), Y=\(Int(screenshotPoint.y.rounded()))")

        case .mouseMove(let screenshotPoint):
            moveCursor(to: coordinateMapping.cgEventPoint(fromScreenshotPoint: screenshotPoint), modifierFlags: [])
            return .completed("OK")

        case .click(let mouseButton, let clickCount, let screenshotPoint, let modifiers):
            return await click(
                mouseButton: mouseButton,
                clickCount: clickCount,
                targetPoint: screenshotPoint.map(coordinateMapping.cgEventPoint(fromScreenshotPoint:)),
                modifierFlags: Self.eventFlags(for: modifiers),
                shouldStop: shouldStop
            )

        case .leftClickDrag(let startScreenshotPoint, let endScreenshotPoint, let modifiers):
            return await drag(
                from: coordinateMapping.cgEventPoint(fromScreenshotPoint: startScreenshotPoint),
                to: coordinateMapping.cgEventPoint(fromScreenshotPoint: endScreenshotPoint),
                modifierFlags: Self.eventFlags(for: modifiers),
                shouldStop: shouldStop
            )

        case .leftMouseDown:
            postMouseButtonEvent(type: .leftMouseDown, button: .left, at: currentCursorLocation(), clickState: 1, modifierFlags: [])
            isLeftMouseButtonHeldByAgent = true
            return .completed("OK")

        case .leftMouseUp:
            postMouseButtonEvent(type: .leftMouseUp, button: .left, at: currentCursorLocation(), clickState: 1, modifierFlags: [])
            isLeftMouseButtonHeldByAgent = false
            return .completed("OK")

        case .scroll(let scrollDirection, let wheelClickCount, let screenshotPoint, let modifiers):
            return await scroll(
                direction: scrollDirection,
                wheelClickCount: wheelClickCount,
                targetPoint: screenshotPoint.map(coordinateMapping.cgEventPoint(fromScreenshotPoint:)),
                modifierFlags: Self.eventFlags(for: modifiers),
                shouldStop: shouldStop
            )

        case .type(let textToType):
            return await type(textToType, shouldStop: shouldStop)

        case .key(let keyCombos, let repeatCount):
            for _ in 0..<repeatCount {
                for keyCombo in keyCombos {
                    if shouldStop() { return .interrupted }
                    pressKeyCombo(keyCombo)
                    try? await Task.sleep(for: Self.delayBetweenKeyEvents)
                }
            }
            return .completed("OK")

        case .holdKey(let keyCombo, let durationInSeconds):
            postKeyEvent(virtualKeyCode: keyCombo.virtualKeyCode, isKeyDown: true, modifierFlags: keyCombo.eventFlags)
            keyComboHeldByAgent = keyCombo
            let wasInterrupted = await sleepWhileCheckingForStop(durationInSeconds: durationInSeconds, shouldStop: shouldStop)
            releaseHeldKeyIfNeeded()
            return wasInterrupted ? .interrupted : .completed("OK")

        case .wait(let durationInSeconds):
            let wasInterrupted = await sleepWhileCheckingForStop(durationInSeconds: durationInSeconds, shouldStop: shouldStop)
            return wasInterrupted ? .interrupted : .completed("OK")
        }
    }

    /// Lets go of anything the agent is holding. Called whenever a session ends.
    func releaseEverythingHeldByAgent() {
        if isLeftMouseButtonHeldByAgent {
            postMouseButtonEvent(type: .leftMouseUp, button: .left, at: currentCursorLocation(), clickState: 1, modifierFlags: [])
            isLeftMouseButtonHeldByAgent = false
        }
        releaseHeldKeyIfNeeded()
    }

    func currentCursorLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    // MARK: - Mouse

    private func click(
        mouseButton: TakeoverMouseButton,
        clickCount: Int,
        targetPoint: CGPoint?,
        modifierFlags: CGEventFlags,
        shouldStop: () -> Bool
    ) async -> ComputerActionExecutionResult {
        let clickLocation: CGPoint
        if let targetPoint {
            moveCursor(to: targetPoint, modifierFlags: modifierFlags)
            try? await Task.sleep(for: Self.delayAfterPointerMove)
            clickLocation = targetPoint
        } else {
            clickLocation = currentCursorLocation()
        }

        let (downType, upType, cgMouseButton): (CGEventType, CGEventType, CGMouseButton) = {
            switch mouseButton {
            case .left: return (.leftMouseDown, .leftMouseUp, .left)
            case .right: return (.rightMouseDown, .rightMouseUp, .right)
            case .middle: return (.otherMouseDown, .otherMouseUp, .center)
            }
        }()

        // A double or triple click is consecutive down/up pairs whose click
        // state counts up, which is how apps tell it from separate clicks.
        for clickIndex in 1...max(1, clickCount) {
            if shouldStop() { return .interrupted }
            postMouseButtonEvent(type: downType, button: cgMouseButton, at: clickLocation, clickState: Int64(clickIndex), modifierFlags: modifierFlags)
            postMouseButtonEvent(type: upType, button: cgMouseButton, at: clickLocation, clickState: Int64(clickIndex), modifierFlags: modifierFlags)
            if clickIndex < clickCount {
                try? await Task.sleep(for: Self.delayBetweenClicks)
            }
        }
        return .completed("OK")
    }

    private func drag(from startPoint: CGPoint, to endPoint: CGPoint, modifierFlags: CGEventFlags, shouldStop: () -> Bool) async -> ComputerActionExecutionResult {
        moveCursor(to: startPoint, modifierFlags: modifierFlags)
        try? await Task.sleep(for: Self.delayAfterPointerMove)
        postMouseButtonEvent(type: .leftMouseDown, button: .left, at: startPoint, clickState: 1, modifierFlags: modifierFlags)
        isLeftMouseButtonHeldByAgent = true

        // Intermediate drag events so apps that track the drag see motion.
        for dragStepIndex in 1...Self.dragStepCount {
            if shouldStop() {
                releaseEverythingHeldByAgent()
                return .interrupted
            }
            let progress = CGFloat(dragStepIndex) / CGFloat(Self.dragStepCount)
            let intermediatePoint = CGPoint(
                x: startPoint.x + (endPoint.x - startPoint.x) * progress,
                y: startPoint.y + (endPoint.y - startPoint.y) * progress
            )
            onAgentWillMoveCursor?(intermediatePoint)
            postMouseEvent(type: .leftMouseDragged, button: .left, at: intermediatePoint, modifierFlags: modifierFlags)
            try? await Task.sleep(for: .milliseconds(16))
        }

        postMouseButtonEvent(type: .leftMouseUp, button: .left, at: endPoint, clickState: 1, modifierFlags: modifierFlags)
        isLeftMouseButtonHeldByAgent = false
        return .completed("OK")
    }

    private func scroll(
        direction scrollDirection: TakeoverScrollDirection,
        wheelClickCount: Int,
        targetPoint: CGPoint?,
        modifierFlags: CGEventFlags,
        shouldStop: () -> Bool
    ) async -> ComputerActionExecutionResult {
        if let targetPoint {
            moveCursor(to: targetPoint, modifierFlags: [])
            try? await Task.sleep(for: Self.delayAfterPointerMove)
        }

        // Line units: positive wheel1 scrolls up, positive wheel2 scrolls left.
        let (verticalLines, horizontalLines): (Int32, Int32) = {
            switch scrollDirection {
            case .up: return (1, 0)
            case .down: return (-1, 0)
            case .left: return (0, 1)
            case .right: return (0, -1)
            }
        }()

        for _ in 0..<wheelClickCount {
            if shouldStop() { return .interrupted }
            guard let scrollEvent = CGEvent(
                scrollWheelEvent2Source: syntheticEventSource,
                units: .line,
                wheelCount: 2,
                wheel1: verticalLines,
                wheel2: horizontalLines,
                wheel3: 0
            ) else {
                return .failed("Error: couldn't create the scroll event.")
            }
            scrollEvent.flags = modifierFlags
            postTaggedEvent(scrollEvent)
            try? await Task.sleep(for: Self.delayBetweenScrollClicks)
        }
        return .completed("OK")
    }

    private func moveCursor(to cgEventPoint: CGPoint, modifierFlags: CGEventFlags) {
        onAgentWillMoveCursor?(cgEventPoint)
        // While the agent holds the button down a move is a drag.
        if isLeftMouseButtonHeldByAgent {
            postMouseEvent(type: .leftMouseDragged, button: .left, at: cgEventPoint, modifierFlags: modifierFlags)
        } else {
            postMouseEvent(type: .mouseMoved, button: .left, at: cgEventPoint, modifierFlags: modifierFlags)
        }
    }

    private func postMouseButtonEvent(type: CGEventType, button: CGMouseButton, at cgEventPoint: CGPoint, clickState: Int64, modifierFlags: CGEventFlags) {
        onAgentWillMoveCursor?(cgEventPoint)
        guard let mouseEvent = CGEvent(mouseEventSource: syntheticEventSource, mouseType: type, mouseCursorPosition: cgEventPoint, mouseButton: button) else { return }
        mouseEvent.setIntegerValueField(.mouseEventClickState, value: clickState)
        mouseEvent.flags = modifierFlags
        postTaggedEvent(mouseEvent)
    }

    private func postMouseEvent(type: CGEventType, button: CGMouseButton, at cgEventPoint: CGPoint, modifierFlags: CGEventFlags) {
        guard let mouseEvent = CGEvent(mouseEventSource: syntheticEventSource, mouseType: type, mouseCursorPosition: cgEventPoint, mouseButton: button) else { return }
        mouseEvent.flags = modifierFlags
        postTaggedEvent(mouseEvent)
    }

    // MARK: - Keyboard

    private func type(_ textToType: String, shouldStop: () -> Bool) async -> ComputerActionExecutionResult {
        // A secure field (password, payment PIN) has focus: never type there.
        guard !IsSecureEventInputEnabled() else {
            return .failed("Error: secure text entry is on (likely a password field). Deskbuddy does not type into secure fields; ask the user to do this part.")
        }

        for typingSegment in TakeoverKeyComboParser.typingSegments(for: textToType) {
            if shouldStop() { return .interrupted }
            // Focus can move into a secure field mid-text (e.g. after a Tab).
            if IsSecureEventInputEnabled() {
                return .failed("Error: secure text entry turned on while typing, so the rest was not typed. Ask the user to do this part.")
            }
            switch typingSegment {
            case .text(let chunkText):
                postUnicodeText(chunkText)
            case .keyPress(let keyName):
                if let keyCombo = try? TakeoverKeyComboParser.parseKeyCombo(keyName) {
                    pressKeyCombo(keyCombo)
                }
            }
            try? await Task.sleep(for: Self.delayBetweenKeyEvents)
        }
        return .completed("OK")
    }

    private func postUnicodeText(_ chunkText: String) {
        let utf16CodeUnits = Array(chunkText.utf16)
        for isKeyDown in [true, false] {
            // Key code 0 is a placeholder; the unicode string is what gets typed.
            guard let keyboardEvent = CGEvent(keyboardEventSource: syntheticEventSource, virtualKey: 0, keyDown: isKeyDown) else { continue }
            keyboardEvent.flags = []
            utf16CodeUnits.withUnsafeBufferPointer { utf16Buffer in
                keyboardEvent.keyboardSetUnicodeString(stringLength: utf16Buffer.count, unicodeString: utf16Buffer.baseAddress)
            }
            postTaggedEvent(keyboardEvent)
        }
    }

    private func pressKeyCombo(_ keyCombo: TakeoverKeyCombo) {
        postKeyEvent(virtualKeyCode: keyCombo.virtualKeyCode, isKeyDown: true, modifierFlags: keyCombo.eventFlags)
        postKeyEvent(virtualKeyCode: keyCombo.virtualKeyCode, isKeyDown: false, modifierFlags: keyCombo.eventFlags)
    }

    private func postKeyEvent(virtualKeyCode: UInt16, isKeyDown: Bool, modifierFlags: CGEventFlags) {
        guard let keyboardEvent = CGEvent(keyboardEventSource: syntheticEventSource, virtualKey: CGKeyCode(virtualKeyCode), keyDown: isKeyDown) else { return }
        keyboardEvent.flags = modifierFlags
        postTaggedEvent(keyboardEvent)
    }

    private func releaseHeldKeyIfNeeded() {
        guard let keyComboHeldByAgent else { return }
        postKeyEvent(virtualKeyCode: keyComboHeldByAgent.virtualKeyCode, isKeyDown: false, modifierFlags: [])
        self.keyComboHeldByAgent = nil
    }

    // MARK: - Helpers

    private func postTaggedEvent(_ syntheticEvent: CGEvent) {
        // The source's userData already sets this; set it per event as well so
        // the marker survives even if an event was created without the source.
        syntheticEvent.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        syntheticEvent.post(tap: .cghidEventTap)
    }

    /// Sleeps in short slices so a stop is honoured within ~100 ms. Returns
    /// true when it was interrupted.
    private func sleepWhileCheckingForStop(durationInSeconds: Double, shouldStop: () -> Bool) async -> Bool {
        let sleepDeadline = ContinuousClock.now + .milliseconds(Int64(durationInSeconds * 1000))
        while ContinuousClock.now < sleepDeadline {
            if shouldStop() || Task.isCancelled { return true }
            try? await Task.sleep(for: min(Self.stopPollInterval, sleepDeadline - ContinuousClock.now))
        }
        return shouldStop()
    }

    private static func eventFlags(for modifiers: Set<TakeoverModifierKey>) -> CGEventFlags {
        modifiers.reduce(CGEventFlags()) { combinedFlags, modifier in combinedFlags.union(modifier.eventFlag) }
    }
}
