//
//  ControlDoubleTapMonitor.swift
//  leanring-buddy
//
//  System-wide double-tap-Control detector that opens the notch chat composer.
//  Uses its own listen-only CGEvent tap (same lifecycle as
//  GlobalPushToTalkShortcutMonitor) so it works while another app is focused
//  and never swallows or alters the user's key events. The timing rules live
//  in the pure ModifierDoubleTapDetector.
//

import AppKit
import CoreGraphics
import Foundation

final class ControlDoubleTapMonitor {
    /// Called on the main thread each time Control is double-tapped on its own.
    var onControlDoubleTap: (() -> Void)?

    private var globalEventTap: CFMachPort?
    private var globalEventTapRunLoopSource: CFRunLoopSource?
    /// Mutated only from the event tap callback, which runs on
    /// `CFRunLoopGetMain()` and therefore always on the main thread.
    private var modifierDoubleTapDetector = ModifierDoubleTapDetector()

    deinit {
        stop()
    }

    func start() {
        // Restarting would reset the detector mid-sequence, so a running tap is kept.
        guard globalEventTap == nil else { return }

        let monitoredEventTypes: [CGEventType] = [.flagsChanged, .keyDown]
        let eventMask = monitoredEventTypes.reduce(CGEventMask(0)) { currentMask, eventType in
            currentMask | (CGEventMask(1) << eventType.rawValue)
        }

        let eventTapCallback: CGEventTapCallBack = { _, eventType, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let controlDoubleTapMonitor = Unmanaged<ControlDoubleTapMonitor>
                .fromOpaque(userInfo)
                .takeUnretainedValue()

            return controlDoubleTapMonitor.handleGlobalEventTap(
                eventType: eventType,
                event: event
            )
        }

        guard let globalEventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            print("⚠️ Control double-tap: couldn't create CGEvent tap")
            return
        }

        guard let globalEventTapRunLoopSource = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            globalEventTap,
            0
        ) else {
            CFMachPortInvalidate(globalEventTap)
            print("⚠️ Control double-tap: couldn't create event tap run loop source")
            return
        }

        self.globalEventTap = globalEventTap
        self.globalEventTapRunLoopSource = globalEventTapRunLoopSource

        CFRunLoopAddSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
        CGEvent.tapEnable(tap: globalEventTap, enable: true)
    }

    func stop() {
        modifierDoubleTapDetector = ModifierDoubleTapDetector()

        if let globalEventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
            self.globalEventTapRunLoopSource = nil
        }

        if let globalEventTap {
            CFMachPortInvalidate(globalEventTap)
            self.globalEventTap = nil
        }
    }

    private func handleGlobalEventTap(
        eventType: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            if let globalEventTap {
                CGEvent.tapEnable(tap: globalEventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        let modifierKeyboardInput = ModifierKeyboardInput(
            // CGEvent timestamps are nanoseconds on a monotonic clock, so they
            // are immune to wall-clock changes during a tap sequence.
            timestamp: TimeInterval(event.timestamp) / 1_000_000_000,
            activeModifiers: Self.activeModifierKeys(from: event.flags),
            isOtherKeyEvent: eventType == .keyDown
        )

        if modifierDoubleTapDetector.process(modifierKeyboardInput) {
            onControlDoubleTap?()
        }

        return Unmanaged.passUnretained(event)
    }

    /// Maps CGEvent flags to held modifier keys. Caps Lock is left out on
    /// purpose: it is a latched toggle and must not block the double-tap.
    private static func activeModifierKeys(from eventFlags: CGEventFlags) -> Set<ModifierKey> {
        var activeModifierKeys = Set<ModifierKey>()
        if eventFlags.contains(.maskControl) { activeModifierKeys.insert(.control) }
        if eventFlags.contains(.maskAlternate) { activeModifierKeys.insert(.option) }
        if eventFlags.contains(.maskCommand) { activeModifierKeys.insert(.command) }
        if eventFlags.contains(.maskShift) { activeModifierKeys.insert(.shift) }
        if eventFlags.contains(.maskSecondaryFn) { activeModifierKeys.insert(.function) }
        return activeModifierKeys
    }
}
