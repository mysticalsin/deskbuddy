//
//  EscapeInterruptMonitor.swift
//  leanring-buddy
//
//  Listen-only CGEvent tap that is on only while a takeover runs. It reports
//  the user pressing Esc and the user's own mouse moves and clicks, so the
//  session can hand control back. Events Deskbuddy posts itself carry
//  `ComputerActionExecutor.syntheticEventMarker` in `eventSourceUserData`
//  and are skipped, so the agent's own Escape presses and cursor moves never
//  end the session. Listen-only: the user's events are never swallowed.
//

import AppKit
import CoreGraphics
import Foundation

final class EscapeInterruptMonitor {
    /// Called on the main thread when the user presses Esc.
    var onEscapePressed: (() -> Void)?
    /// Called on the main thread for each user (not agent) mouse event, with
    /// its location in CGEvent global coordinates.
    var onUserMouseEvent: ((TakeoverUserMouseEventKind, CGPoint) -> Void)?

    private static let escapeVirtualKeyCode: Int64 = 0x35

    private var interruptEventTap: CFMachPort?
    private var interruptEventTapRunLoopSource: CFRunLoopSource?

    var isRunning: Bool { interruptEventTap != nil }

    deinit {
        stop()
    }

    /// Returns false when the tap could not be created (no Accessibility /
    /// Input Monitoring grant); the session must not drive without it,
    /// because Esc would not work.
    @discardableResult
    func start() -> Bool {
        guard interruptEventTap == nil else { return true }

        let monitoredEventTypes: [CGEventType] = [
            .keyDown,
            .mouseMoved,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseDown, .rightMouseDown, .otherMouseDown
        ]
        let eventMask = monitoredEventTypes.reduce(CGEventMask(0)) { currentMask, eventType in
            currentMask | (CGEventMask(1) << eventType.rawValue)
        }

        let eventTapCallback: CGEventTapCallBack = { _, eventType, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let escapeInterruptMonitor = Unmanaged<EscapeInterruptMonitor>
                .fromOpaque(userInfo)
                .takeUnretainedValue()
            // The tap's run loop source is on the main run loop.
            MainActor.assumeIsolated {
                escapeInterruptMonitor.handleTappedEvent(eventType: eventType, event: event)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let interruptEventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            print("⚠️ Takeover: couldn't create the Esc / mouse interrupt event tap")
            return false
        }

        guard let interruptEventTapRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, interruptEventTap, 0) else {
            CFMachPortInvalidate(interruptEventTap)
            print("⚠️ Takeover: couldn't create the interrupt event tap run loop source")
            return false
        }

        self.interruptEventTap = interruptEventTap
        self.interruptEventTapRunLoopSource = interruptEventTapRunLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), interruptEventTapRunLoopSource, .commonModes)
        CGEvent.tapEnable(tap: interruptEventTap, enable: true)
        return true
    }

    func stop() {
        if let interruptEventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), interruptEventTapRunLoopSource, .commonModes)
            self.interruptEventTapRunLoopSource = nil
        }
        if let interruptEventTap {
            CFMachPortInvalidate(interruptEventTap)
            self.interruptEventTap = nil
        }
    }

    private func handleTappedEvent(eventType: CGEventType, event: CGEvent) {
        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            if let interruptEventTap {
                CGEvent.tapEnable(tap: interruptEventTap, enable: true)
            }
            return
        }

        // Our own synthetic events are tagged; only the user's count.
        if event.getIntegerValueField(.eventSourceUserData) == ComputerActionExecutor.syntheticEventMarker {
            return
        }

        switch eventType {
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventKeycode) == Self.escapeVirtualKeyCode {
                onEscapePressed?()
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            onUserMouseEvent?(.click, event.location)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            onUserMouseEvent?(.move, event.location)
        default:
            break
        }
    }
}
