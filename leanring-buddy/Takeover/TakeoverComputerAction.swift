//
//  TakeoverComputerAction.swift
//  leanring-buddy
//
//  Pure. Turns one member call of the `computer_toolset_20260801` toolset
//  (a tool_use block whose `name` is the action and whose `input` holds only
//  that action's parameters) into a typed action, and labels it for the
//  status pill. Member list and parameters come from the computer use tool
//  docs referenced by the claude-api skill. `zoom` is turned off in the tool
//  definition, so it is reported as unsupported if it ever arrives.
//

import CoreGraphics
import Foundation

nonisolated enum TakeoverMouseButton: String, Equatable, Sendable {
    case left
    case right
    case middle
}

nonisolated enum TakeoverScrollDirection: String, Equatable, Sendable {
    case up
    case down
    case left
    case right
}

nonisolated enum TakeoverComputerAction: Equatable, Sendable {
    case screenshot
    case cursorPosition
    case mouseMove(screenshotPoint: CGPoint)
    case click(button: TakeoverMouseButton, clickCount: Int, screenshotPoint: CGPoint?, modifiers: Set<TakeoverModifierKey>)
    case leftClickDrag(startScreenshotPoint: CGPoint, endScreenshotPoint: CGPoint, modifiers: Set<TakeoverModifierKey>)
    case leftMouseDown
    case leftMouseUp
    case scroll(direction: TakeoverScrollDirection, wheelClickCount: Int, screenshotPoint: CGPoint?, modifiers: Set<TakeoverModifierKey>)
    case type(text: String)
    case key(keyCombos: [TakeoverKeyCombo], repeatCount: Int)
    case holdKey(keyCombo: TakeoverKeyCombo, durationInSeconds: Double)
    case wait(durationInSeconds: Double)

    /// Short present-tense label for the status pill and `running(lastAction:)`.
    var statusLabel: String {
        switch self {
        case .screenshot: return "Looking at the screen"
        case .cursorPosition: return "Checking the pointer"
        case .mouseMove: return "Moving the pointer"
        case .click(let button, let clickCount, _, _):
            switch (button, clickCount) {
            case (.left, 2): return "Double-clicking"
            case (.left, 3): return "Triple-clicking"
            case (.left, _): return "Clicking"
            case (.right, _): return "Right-clicking"
            case (.middle, _): return "Middle-clicking"
            }
        case .leftClickDrag: return "Dragging"
        case .leftMouseDown: return "Pressing the mouse button"
        case .leftMouseUp: return "Releasing the mouse button"
        case .scroll(let direction, _, _, _): return "Scrolling \(direction.rawValue)"
        case .type: return "Typing"
        case .key(let keyCombos, _): return "Pressing " + keyCombos.map(\.displayName).joined(separator: " ")
        case .holdKey(let keyCombo, _): return "Holding \(keyCombo.displayName)"
        case .wait: return "Waiting"
        }
    }
}

nonisolated enum TakeoverComputerActionParseError: Error, Equatable {
    case unsupportedAction(String)
    case missingField(action: String, field: String)
    case invalidField(action: String, field: String)
    case invalidKey(action: String, keyText: String)

    /// Sent back to the model as the error tool_result text.
    var messageForModel: String {
        switch self {
        case .unsupportedAction(let actionName):
            return "Error: the action \"\(actionName)\" is not available here."
        case .missingField(let actionName, let fieldName):
            return "Error: \(actionName) needs \"\(fieldName)\"."
        case .invalidField(let actionName, let fieldName):
            return "Error: \(actionName) has an invalid \"\(fieldName)\"."
        case .invalidKey(let actionName, let keyText):
            return "Error: \(actionName) could not understand the key \"\(keyText)\". Use names like Return, Tab, Escape, super+c, ctrl+shift+t."
        }
    }
}

nonisolated enum TakeoverComputerActionParser {
    /// Upper bound from the tool docs for `wait` and `hold_key`.
    static let maximumDurationInSeconds: Double = 300
    static let maximumKeyRepeatCount = 100
    /// Our own cap so one call cannot scroll a page into oblivion.
    static let maximumScrollWheelClicks = 50

    static func parse(actionName: String, input: TakeoverJSONValue) throws -> TakeoverComputerAction {
        switch actionName {
        case "screenshot":
            return .screenshot
        case "cursor_position":
            return .cursorPosition
        case "mouse_move":
            return .mouseMove(screenshotPoint: try requiredPoint(input, field: "coordinate", actionName: actionName))
        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            let (mouseButton, clickCount): (TakeoverMouseButton, Int) = {
                switch actionName {
                case "right_click": return (.right, 1)
                case "middle_click": return (.middle, 1)
                case "double_click": return (.left, 2)
                case "triple_click": return (.left, 3)
                default: return (.left, 1)
                }
            }()
            return .click(
                button: mouseButton,
                clickCount: clickCount,
                screenshotPoint: try optionalPoint(input, field: "coordinate", actionName: actionName),
                modifiers: try modifiers(input, actionName: actionName)
            )
        case "left_click_drag":
            return .leftClickDrag(
                startScreenshotPoint: try requiredPoint(input, field: "start_coordinate", actionName: actionName),
                endScreenshotPoint: try requiredPoint(input, field: "coordinate", actionName: actionName),
                modifiers: try modifiers(input, actionName: actionName)
            )
        case "left_mouse_down":
            return .leftMouseDown
        case "left_mouse_up":
            return .leftMouseUp
        case "scroll":
            guard let directionText = input["scroll_direction"]?.stringValue else {
                throw TakeoverComputerActionParseError.missingField(action: actionName, field: "scroll_direction")
            }
            guard let scrollDirection = TakeoverScrollDirection(rawValue: directionText.lowercased()) else {
                throw TakeoverComputerActionParseError.invalidField(action: actionName, field: "scroll_direction")
            }
            let requestedWheelClicks = Int(input["scroll_amount"]?.numberValue ?? 3)
            guard requestedWheelClicks >= 0 else {
                throw TakeoverComputerActionParseError.invalidField(action: actionName, field: "scroll_amount")
            }
            return .scroll(
                direction: scrollDirection,
                wheelClickCount: min(max(requestedWheelClicks, 1), maximumScrollWheelClicks),
                screenshotPoint: try optionalPoint(input, field: "coordinate", actionName: actionName),
                modifiers: try modifiers(input, actionName: actionName)
            )
        case "type":
            guard let textToType = input["text"]?.stringValue else {
                throw TakeoverComputerActionParseError.missingField(action: actionName, field: "text")
            }
            return .type(text: textToType)
        case "key":
            guard let keyText = input["text"]?.stringValue else {
                throw TakeoverComputerActionParseError.missingField(action: actionName, field: "text")
            }
            let keyCombos: [TakeoverKeyCombo]
            do {
                keyCombos = try TakeoverKeyComboParser.parseKeySequence(keyText)
            } catch {
                throw TakeoverComputerActionParseError.invalidKey(action: actionName, keyText: keyText)
            }
            let requestedRepeatCount = Int(input["repeat"]?.numberValue ?? 1)
            guard (1...maximumKeyRepeatCount).contains(requestedRepeatCount) else {
                throw TakeoverComputerActionParseError.invalidField(action: actionName, field: "repeat")
            }
            return .key(keyCombos: keyCombos, repeatCount: requestedRepeatCount)
        case "hold_key":
            guard let keyText = input["text"]?.stringValue else {
                throw TakeoverComputerActionParseError.missingField(action: actionName, field: "text")
            }
            let keyCombo: TakeoverKeyCombo
            do {
                keyCombo = try TakeoverKeyComboParser.parseKeyCombo(keyText)
            } catch {
                throw TakeoverComputerActionParseError.invalidKey(action: actionName, keyText: keyText)
            }
            return .holdKey(keyCombo: keyCombo, durationInSeconds: try duration(input, actionName: actionName))
        case "wait":
            return .wait(durationInSeconds: try duration(input, actionName: actionName))
        default:
            throw TakeoverComputerActionParseError.unsupportedAction(actionName)
        }
    }

    private static func optionalPoint(_ input: TakeoverJSONValue, field: String, actionName: String) throws -> CGPoint? {
        guard let coordinateValue = input[field], coordinateValue != .null else { return nil }
        guard let coordinateArray = coordinateValue.arrayValue, coordinateArray.count == 2,
              let xValue = coordinateArray[0].numberValue, let yValue = coordinateArray[1].numberValue,
              xValue.isFinite, yValue.isFinite, xValue >= 0, yValue >= 0 else {
            throw TakeoverComputerActionParseError.invalidField(action: actionName, field: field)
        }
        return CGPoint(x: xValue, y: yValue)
    }

    private static func requiredPoint(_ input: TakeoverJSONValue, field: String, actionName: String) throws -> CGPoint {
        guard let point = try optionalPoint(input, field: field, actionName: actionName) else {
            throw TakeoverComputerActionParseError.missingField(action: actionName, field: field)
        }
        return point
    }

    private static func modifiers(_ input: TakeoverJSONValue, actionName: String) throws -> Set<TakeoverModifierKey> {
        do {
            return try TakeoverKeyComboParser.parseClickModifiers(input["text"]?.stringValue)
        } catch {
            throw TakeoverComputerActionParseError.invalidField(action: actionName, field: "text")
        }
    }

    private static func duration(_ input: TakeoverJSONValue, actionName: String) throws -> Double {
        guard let durationInSeconds = input["duration"]?.numberValue else {
            throw TakeoverComputerActionParseError.missingField(action: actionName, field: "duration")
        }
        guard durationInSeconds >= 0, durationInSeconds <= maximumDurationInSeconds else {
            throw TakeoverComputerActionParseError.invalidField(action: actionName, field: "duration")
        }
        return durationInSeconds
    }
}
