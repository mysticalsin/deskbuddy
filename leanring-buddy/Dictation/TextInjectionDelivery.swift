//
//  TextInjectionDelivery.swift
//  leanring-buddy
//
//  Puts dictated text into the app that had focus when dictation started.
//
//  1. Primary: Accessibility. If the focused element has a settable AXValue
//     and an AXSelectedTextRange, set AXSelectedText so the text replaces
//     the selection (or lands at the caret) without touching the clipboard.
//  2. Fallback: clipboard + Cmd+V. Save every pasteboard item, put the text
//     on the pasteboard, bring the target app forward, post Cmd+V, then
//     restore the saved pasteboard about 600 ms later.
//
//  Blind paste is refused while secure event input is on (a password field
//  or similar has keyboard focus somewhere). The text is then left on the
//  clipboard and the caller is told `.copiedOnly`.
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

struct TextInjectionTarget {
    let processIdentifier: pid_t
    let applicationName: String?
    let bundleIdentifier: String?
    /// The focused UI element at capture time. Nil when Accessibility isn't
    /// granted or the app doesn't expose one; delivery then goes straight to
    /// the paste fallback.
    let focusedElement: AXUIElement?
}

enum TextInjectionResult: Equatable {
    case insertedViaAccessibility
    case pasted
    case copiedOnly(reason: String)
    case failed(reason: String)
}

@MainActor
final class TextInjectionDelivery {
    private static let pasteboardRestoreDelay: Duration = .milliseconds(600)
    private static let targetActivationTimeout: Duration = .milliseconds(600)
    private static let targetActivationPollInterval: Duration = .milliseconds(25)
    /// Clipboard managers that follow the nspasteboard.org convention skip
    /// items marked transient, so the temporary paste doesn't land in the
    /// user's clipboard history.
    private static let transientPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private typealias PasteboardItemSnapshot = [NSPasteboard.PasteboardType: Data]

    private var pendingPasteboardRestoreTask: Task<Void, Never>?

    // MARK: - Target capture

    /// Call when dictation starts, before anything of ours can take focus.
    func captureTarget() -> TextInjectionTarget? {
        guard let frontmostApplication = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        let targetProcessIdentifier = frontmostApplication.processIdentifier
        var focusedElement: AXUIElement?

        if AXIsProcessTrusted() {
            let targetApplicationElement = AXUIElementCreateApplication(targetProcessIdentifier)
            var focusedElementValue: CFTypeRef?
            let copyResult = AXUIElementCopyAttributeValue(
                targetApplicationElement,
                kAXFocusedUIElementAttribute as CFString,
                &focusedElementValue
            )
            if copyResult == .success,
               let focusedElementValue,
               CFGetTypeID(focusedElementValue) == AXUIElementGetTypeID() {
                focusedElement = (focusedElementValue as! AXUIElement)
            }
        }

        return TextInjectionTarget(
            processIdentifier: targetProcessIdentifier,
            applicationName: frontmostApplication.localizedName,
            bundleIdentifier: frontmostApplication.bundleIdentifier,
            focusedElement: focusedElement
        )
    }

    // MARK: - Delivery

    func deliver(_ text: String, to target: TextInjectionTarget?) async -> TextInjectionResult {
        guard !text.isEmpty else {
            return .failed(reason: "nothing to insert")
        }

        // A previous paste may still be waiting to restore the clipboard.
        // Let it finish first so we don't snapshot our own temporary text.
        await pendingPasteboardRestoreTask?.value
        pendingPasteboardRestoreTask = nil

        guard let target else {
            copyTextToPasteboardForUser(text)
            return .copiedOnly(reason: "no app had focus when dictation started")
        }

        if let focusedElement = target.focusedElement {
            if Self.isSecureTextField(focusedElement) {
                copyTextToPasteboardForUser(text)
                return .copiedOnly(reason: "the focused field is a password field")
            }

            if insertTextViaAccessibility(text, into: focusedElement) {
                return .insertedViaAccessibility
            }
        }

        return await pasteTextIntoTarget(text, target: target)
    }

    // MARK: - Primary path: Accessibility

    private func insertTextViaAccessibility(_ text: String, into focusedElement: AXUIElement) -> Bool {
        guard Self.isAttributeSettable(kAXValueAttribute, on: focusedElement) else { return false }
        guard let selectedRangeBeforeInsertion = Self.copySelectedTextRange(of: focusedElement) else { return false }

        let valueBeforeInsertion = Self.copyStringAttribute(kAXValueAttribute, of: focusedElement)

        let setResult = AXUIElementSetAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        guard setResult == .success else { return false }

        // Some apps (many Electron and web views) report success for
        // AXSelectedText without changing anything. If both the value and the
        // selection are unchanged, treat it as a no-op and fall back to paste.
        let valueAfterInsertion = Self.copyStringAttribute(kAXValueAttribute, of: focusedElement)
        let selectedRangeAfterInsertion = Self.copySelectedTextRange(of: focusedElement)
        let valueDidNotChange = valueBeforeInsertion != nil && valueAfterInsertion == valueBeforeInsertion
        let selectionDidNotChange = selectedRangeAfterInsertion.map {
            $0.location == selectedRangeBeforeInsertion.location && $0.length == selectedRangeBeforeInsertion.length
        } ?? false

        if valueDidNotChange && selectionDidNotChange {
            print("⚠️ Dictation: AXSelectedText reported success but nothing changed; falling back to paste")
            return false
        }

        return true
    }

    private static func isSecureTextField(_ element: AXUIElement) -> Bool {
        let elementRole = copyStringAttribute(kAXRoleAttribute, of: element)
        let elementSubrole = copyStringAttribute(kAXSubroleAttribute, of: element)
        return elementSubrole == (kAXSecureTextFieldSubrole as String)
            || elementRole == (kAXSecureTextFieldSubrole as String)
    }

    private static func isAttributeSettable(_ attributeName: String, on element: AXUIElement) -> Bool {
        var isSettable: DarwinBoolean = false
        let result = AXUIElementIsAttributeSettable(element, attributeName as CFString, &isSettable)
        return result == .success && isSettable.boolValue
    }

    private static func copyStringAttribute(_ attributeName: String, of element: AXUIElement) -> String? {
        var attributeValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue)
        guard result == .success else { return nil }
        return attributeValue as? String
    }

    private static func copySelectedTextRange(of element: AXUIElement) -> CFRange? {
        var attributeValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &attributeValue
        )
        guard result == .success,
              let attributeValue,
              CFGetTypeID(attributeValue) == AXValueGetTypeID() else {
            return nil
        }

        let rangeAXValue = attributeValue as! AXValue
        var selectedRange = CFRange(location: 0, length: 0)
        guard AXValueGetType(rangeAXValue) == .cfRange,
              AXValueGetValue(rangeAXValue, .cfRange, &selectedRange) else {
            return nil
        }
        return selectedRange
    }

    // MARK: - Fallback path: clipboard + Cmd+V

    private func pasteTextIntoTarget(_ text: String, target: TextInjectionTarget) async -> TextInjectionResult {
        // Posting synthetic key events needs the Accessibility grant too.
        guard AXIsProcessTrusted() else {
            copyTextToPasteboardForUser(text)
            return .copiedOnly(reason: "accessibility permission is needed to paste")
        }

        if IsSecureEventInputEnabled() {
            copyTextToPasteboardForUser(text)
            return .copiedOnly(reason: "secure input is on")
        }

        let generalPasteboard = NSPasteboard.general
        let savedPasteboardItems = Self.snapshotPasteboardItems(generalPasteboard)

        generalPasteboard.clearContents()
        let pasteboardItemWithText = NSPasteboardItem()
        pasteboardItemWithText.setString(text, forType: .string)
        pasteboardItemWithText.setData(Data(), forType: Self.transientPasteboardType)
        guard generalPasteboard.writeObjects([pasteboardItemWithText]) else {
            Self.restorePasteboardItems(savedPasteboardItems, to: generalPasteboard)
            return .failed(reason: "couldn't write to the clipboard")
        }
        let changeCountAfterOurWrite = generalPasteboard.changeCount

        let didActivateTarget = await activateTargetApplication(processIdentifier: target.processIdentifier)
        guard didActivateTarget else {
            // Pasting now would land in whichever app is frontmost. Leave the
            // text on the clipboard (as a normal, non-transient item) instead.
            copyTextToPasteboardForUser(text)
            return .copiedOnly(reason: "couldn't bring \(target.applicationName ?? "the app") back to the front")
        }

        // Activation can move focus into a secure field; check again.
        if IsSecureEventInputEnabled() {
            copyTextToPasteboardForUser(text)
            return .copiedOnly(reason: "secure input is on")
        }

        guard Self.postCommandVKeystroke() else {
            copyTextToPasteboardForUser(text)
            return .copiedOnly(reason: "couldn't send the paste keystroke")
        }

        pendingPasteboardRestoreTask = Task { @MainActor in
            try? await Task.sleep(for: Self.pasteboardRestoreDelay)
            // If something else wrote to the clipboard meanwhile (the user
            // copied, or the target app rewrote it), leave theirs alone.
            guard generalPasteboard.changeCount == changeCountAfterOurWrite else { return }
            Self.restorePasteboardItems(savedPasteboardItems, to: generalPasteboard)
        }

        return .pasted
    }

    private func activateTargetApplication(processIdentifier: pid_t) async -> Bool {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier {
            return true
        }

        guard let targetApplication = NSRunningApplication(processIdentifier: processIdentifier),
              !targetApplication.isTerminated else {
            return false
        }

        targetApplication.activate()

        let activationDeadline = ContinuousClock.now + Self.targetActivationTimeout
        while ContinuousClock.now < activationDeadline {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier {
                return true
            }
            try? await Task.sleep(for: Self.targetActivationPollInterval)
        }

        return NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier
    }

    private static func postCommandVKeystroke() -> Bool {
        let eventSource = CGEventSource(stateID: .combinedSessionState)
        let virtualKeyCodeForV = CGKeyCode(kVK_ANSI_V)

        guard let commandVKeyDownEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: virtualKeyCodeForV, keyDown: true),
              let commandVKeyUpEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: virtualKeyCodeForV, keyDown: false) else {
            return false
        }

        // Explicit flags so any modifier the user is still physically holding
        // (e.g. shift from the dictation combo) doesn't turn this into Cmd+Shift+V.
        commandVKeyDownEvent.flags = .maskCommand
        commandVKeyUpEvent.flags = .maskCommand
        commandVKeyDownEvent.post(tap: .cghidEventTap)
        commandVKeyUpEvent.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - Pasteboard helpers

    /// Leaves the text on the clipboard as a normal item the user can paste.
    private func copyTextToPasteboardForUser(_ text: String) {
        let generalPasteboard = NSPasteboard.general
        generalPasteboard.clearContents()
        generalPasteboard.setString(text, forType: .string)
    }

    private static func snapshotPasteboardItems(_ pasteboard: NSPasteboard) -> [PasteboardItemSnapshot] {
        guard let pasteboardItems = pasteboard.pasteboardItems else { return [] }

        return pasteboardItems.map { pasteboardItem in
            var dataByPasteboardType: PasteboardItemSnapshot = [:]
            for pasteboardType in pasteboardItem.types {
                if let pasteboardTypeData = pasteboardItem.data(forType: pasteboardType) {
                    dataByPasteboardType[pasteboardType] = pasteboardTypeData
                }
            }
            return dataByPasteboardType
        }
    }

    private static func restorePasteboardItems(_ savedPasteboardItems: [PasteboardItemSnapshot], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !savedPasteboardItems.isEmpty else { return }

        let restoredPasteboardItems = savedPasteboardItems.map { dataByPasteboardType in
            let restoredPasteboardItem = NSPasteboardItem()
            for (pasteboardType, pasteboardTypeData) in dataByPasteboardType {
                restoredPasteboardItem.setData(pasteboardTypeData, forType: pasteboardType)
            }
            return restoredPasteboardItem
        }
        pasteboard.writeObjects(restoredPasteboardItems)
    }
}
