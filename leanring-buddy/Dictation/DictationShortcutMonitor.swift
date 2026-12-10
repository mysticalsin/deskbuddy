//
//  DictationShortcutMonitor.swift
//  leanring-buddy
//
//  System-wide hold-to-dictate shortcut. Uses its own listen-only CGEvent tap
//  on flagsChanged (same lifecycle as GlobalPushToTalkShortcutMonitor) so the
//  dictation combo works while any other app is frontmost. The active combo
//  is read from UserDefaults (`dictationShortcut`, JSON) and reloaded when
//  defaults change.
//

import AppKit
import Combine
import CoreGraphics
import Foundation

@MainActor
final class DictationShortcutMonitor: ObservableObject {
    /// Called on the main thread when the combo goes down.
    var onDictationPressed: (() -> Void)?
    /// Called on the main thread when any key of the combo is released.
    var onDictationReleased: (() -> Void)?

    @Published private(set) var isShortcutCurrentlyPressed = false
    @Published private(set) var activeShortcut: DictationShortcut

    private let userDefaults: UserDefaults
    private var globalEventTap: CFMachPort?
    private var globalEventTapRunLoopSource: CFRunLoopSource?
    private var userDefaultsChangeObserver: NSObjectProtocol?

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        self.activeShortcut = DictationShortcut.loadFromUserDefaults(userDefaults)
    }

    var isRunning: Bool {
        globalEventTap != nil
    }

    func start() {
        // Same guard as the push-to-talk monitor: a permission poller may call
        // start() repeatedly, and recreating the tap would drop a held press.
        guard globalEventTap == nil else { return }

        reloadShortcutFromUserDefaults()

        let eventMask = CGEventMask(1) << CGEventType.flagsChanged.rawValue

        // The tap is added to the main run loop below, so this C callback
        // always runs on the main thread.
        let eventTapCallback: CGEventTapCallBack = { _, eventType, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }

            let eventFlagsRawValue = event.flags.rawValue
            MainActor.assumeIsolated {
                let dictationShortcutMonitor = Unmanaged<DictationShortcutMonitor>
                    .fromOpaque(userInfo)
                    .takeUnretainedValue()
                dictationShortcutMonitor.handleGlobalEventTap(
                    eventType: eventType,
                    eventFlagsRawValue: eventFlagsRawValue
                )
            }

            return Unmanaged.passUnretained(event)
        }

        guard let globalEventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            print("⚠️ Dictation shortcut: couldn't create CGEvent tap")
            return
        }

        guard let globalEventTapRunLoopSource = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            globalEventTap,
            0
        ) else {
            CFMachPortInvalidate(globalEventTap)
            print("⚠️ Dictation shortcut: couldn't create event tap run loop source")
            return
        }

        self.globalEventTap = globalEventTap
        self.globalEventTapRunLoopSource = globalEventTapRunLoopSource

        CFRunLoopAddSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
        CGEvent.tapEnable(tap: globalEventTap, enable: true)

        userDefaultsChangeObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadShortcutFromUserDefaults()
            }
        }
    }

    func stop() {
        if isShortcutCurrentlyPressed {
            isShortcutCurrentlyPressed = false
            onDictationReleased?()
        }

        if let userDefaultsChangeObserver {
            NotificationCenter.default.removeObserver(userDefaultsChangeObserver)
            self.userDefaultsChangeObserver = nil
        }

        if let globalEventTapRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), globalEventTapRunLoopSource, .commonModes)
            self.globalEventTapRunLoopSource = nil
        }

        if let globalEventTap {
            CFMachPortInvalidate(globalEventTap)
            self.globalEventTap = nil
        }
    }

    /// Re-reads `dictationShortcut`. If the combo changes mid-press, the
    /// current press is released so the controller never gets stuck recording.
    func reloadShortcutFromUserDefaults() {
        let savedShortcut = DictationShortcut.loadFromUserDefaults(userDefaults)
        guard savedShortcut != activeShortcut else { return }

        activeShortcut = savedShortcut
        if isShortcutCurrentlyPressed {
            isShortcutCurrentlyPressed = false
            onDictationReleased?()
        }
    }

    private func handleGlobalEventTap(eventType: CGEventType, eventFlagsRawValue: UInt64) {
        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            if let globalEventTap {
                CGEvent.tapEnable(tap: globalEventTap, enable: true)
            }
            return
        }

        guard eventType == .flagsChanged else { return }

        let shortcutTransition = activeShortcut.transition(
            forModifierFlagsRawValue: eventFlagsRawValue,
            wasShortcutPreviouslyPressed: isShortcutCurrentlyPressed
        )

        switch shortcutTransition {
        case .none:
            break
        case .pressed:
            isShortcutCurrentlyPressed = true
            onDictationPressed?()
        case .released:
            isShortcutCurrentlyPressed = false
            onDictationReleased?()
        }
    }
}
