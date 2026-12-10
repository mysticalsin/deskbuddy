// Standalone logic tests for the screen takeover: key-combo parsing, screenshot
// sizing and screenshot → CGEvent mapping, the [TAKEOVER:] tag, the consent
// gate, hand-back detection, action parsing and the Messages request/response
// JSON. Compiled with the pure app sources in sources.txt (see ../run.sh).
// Nothing here posts a CGEvent.

import Carbon.HIToolbox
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

func isApproximatelyEqual(_ firstPoint: CGPoint, _ secondPoint: CGPoint, tolerance: CGFloat = 0.001) -> Bool {
    abs(firstPoint.x - secondPoint.x) < tolerance && abs(firstPoint.y - secondPoint.y) < tolerance
}

func parsedCombo(_ keyComboText: String) -> TakeoverKeyCombo? {
    try? TakeoverKeyComboParser.parseKeyCombo(keyComboText)
}

func parseError(_ keyComboText: String) -> TakeoverKeyComboParseError? {
    do {
        _ = try TakeoverKeyComboParser.parseKeySequence(keyComboText)
        return nil
    } catch let parseError as TakeoverKeyComboParseError {
        return parseError
    } catch {
        return nil
    }
}

func jsonObject(_ value: TakeoverJSONValue) -> [String: Any] {
    guard let encodedData = try? value.encodedData(),
          let decodedObject = try? JSONSerialization.jsonObject(with: encodedData) as? [String: Any] else {
        return [:]
    }
    return decodedObject
}

// MARK: - Key combos

print("Key combo parser")
do {
    let commandShiftT = parsedCombo("cmd+shift+t")
    check(commandShiftT?.virtualKeyCode == UInt16(kVK_ANSI_T), "cmd+shift+t → T key code")
    check(commandShiftT?.modifiers == [.command, .shift], "cmd+shift+t → command + shift")
    check(commandShiftT?.eventFlags == [.maskCommand, .maskShift], "cmd+shift+t → CGEventFlags")
    check(commandShiftT?.displayName == "⇧⌘T", "cmd+shift+t display name ⇧⌘T")

    check(parsedCombo("super+c")?.modifiers == [.command], "super is Command")
    check(parsedCombo("ctrl+alt+Delete")?.modifiers == [.control, .option], "ctrl + alt modifiers")
    check(parsedCombo("ctrl+alt+Delete")?.virtualKeyCode == UInt16(kVK_ForwardDelete), "xdotool Delete is forward delete")
    check(parsedCombo("BackSpace")?.virtualKeyCode == UInt16(kVK_Delete), "BackSpace is the delete key")
    check(parsedCombo("Return")?.virtualKeyCode == UInt16(kVK_Return), "Return")
    check(parsedCombo("return")?.virtualKeyCode == UInt16(kVK_Return), "named keys are case-insensitive")
    check(parsedCombo("Escape")?.virtualKeyCode == UInt16(kVK_Escape), "Escape")
    check(parsedCombo("Tab")?.virtualKeyCode == UInt16(kVK_Tab), "Tab")
    check(parsedCombo("space")?.virtualKeyCode == UInt16(kVK_Space), "space")
    check(parsedCombo("Page_Down")?.virtualKeyCode == UInt16(kVK_PageDown), "Page_Down")
    check(parsedCombo("Up")?.virtualKeyCode == UInt16(kVK_UpArrow) && parsedCombo("Left")?.virtualKeyCode == UInt16(kVK_LeftArrow), "arrows")
    check(parsedCombo("F5")?.virtualKeyCode == UInt16(kVK_F5) && parsedCombo("f12")?.virtualKeyCode == UInt16(kVK_F12), "function keys")
    check(parsedCombo("KP_Enter")?.virtualKeyCode == UInt16(kVK_ANSI_KeypadEnter), "keypad enter")
    check(parsedCombo("a")?.virtualKeyCode == UInt16(kVK_ANSI_A) && parsedCombo("a")?.modifiers == [], "letter a, no modifiers")
    check(parsedCombo("A")?.virtualKeyCode == UInt16(kVK_ANSI_A) && parsedCombo("A")?.modifiers == [.shift], "uppercase A implies shift")
    check(parsedCombo("7")?.virtualKeyCode == UInt16(kVK_ANSI_7), "digit 7")
    check(parsedCombo("?")?.virtualKeyCode == UInt16(kVK_ANSI_Slash) && parsedCombo("?")?.modifiers == [.shift], "? is shift+slash")
    check(parsedCombo("ctrl+minus")?.virtualKeyCode == UInt16(kVK_ANSI_Minus), "named minus")
    check(parsedCombo("cmd++")?.virtualKeyCode == UInt16(kVK_ANSI_Equal) && parsedCombo("cmd++")?.modifiers == [.command, .shift], "cmd++ is command + plus")
    check(parsedCombo("+")?.modifiers == [.shift], "lone + is shift+equal")

    let shiftOnly = parsedCombo("shift")
    check(shiftOnly?.virtualKeyCode == UInt16(kVK_Shift) && shiftOnly?.modifiers == [.shift], "modifier alone presses that modifier")

    let keySequence = try? TakeoverKeyComboParser.parseKeySequence("ctrl+a Delete")
    check(keySequence?.count == 2 && keySequence?.last?.virtualKeyCode == UInt16(kVK_ForwardDelete), "space-separated sequence")
    check((try? TakeoverKeyComboParser.parseKeySequence(" "))?.first?.virtualKeyCode == UInt16(kVK_Space), "lone space presses space")

    check(parseError("") == .emptyInput, "invalid: empty")
    check(parseError("   ") == .emptyInput, "invalid: whitespace only")
    check(parseError("cmd+banana") == .unknownKey("banana"), "invalid: unknown key")
    check(parseError("ctrl+a+b") == .moreThanOneMainKey("ctrl+a+b"), "invalid: two main keys")
    check(parseError("ctrl+") == .emptyComponent("ctrl+"), "invalid: dangling +")
    check(parseError("😀") == .unknownKey("😀"), "invalid: emoji is not a key")

    check((try? TakeoverKeyComboParser.parseClickModifiers("ctrl+shift")) == [.control, .shift], "click modifiers ctrl+shift")
    check((try? TakeoverKeyComboParser.parseClickModifiers(nil)) == [], "no click modifiers")
    check((try? TakeoverKeyComboParser.parseClickModifiers("shift+q")) == nil, "click modifiers reject a letter")

    let typingSegments = TakeoverKeyComboParser.typingSegments(for: "Hello world, this is long\nnext\tcol 👍🏽")
    check(typingSegments.first == .text("Hello world, thi"), "typing chunk ≤16 UTF-16 units")
    check(typingSegments.contains(.keyPress("Return")) && typingSegments.contains(.keyPress("Tab")), "newline/tab become key presses")
    let allChunksFit = typingSegments.allSatisfy { segment in
        if case .text(let chunkText) = segment { return chunkText.utf16.count <= 16 }
        return true
    }
    check(allChunksFit, "every chunk fits")
    check(typingSegments.last == .text("col 👍🏽"), "emoji with skin tone stays whole")
    let emojiOnlySegments = TakeoverKeyComboParser.typingSegments(for: String(repeating: "👍🏽", count: 5))
    let rejoinedEmoji = emojiOnlySegments.compactMap { segment -> String? in
        if case .text(let chunkText) = segment { return chunkText }
        return nil
    }.joined()
    check(rejoinedEmoji == String(repeating: "👍🏽", count: 5) && emojiOnlySegments.count == 2, "grapheme clusters never split across chunks")
}

// MARK: - Screenshot sizing

print("\nScreenshot sizing")
do {
    let limits = TakeoverScreenshotSizeLimits.computerToolset20260801
    let laptopSize = TakeoverScreenshotScaling.screenshotSize(forDisplaySizeInPoints: CGSize(width: 1512, height: 982))
    check(laptopSize.widthInPixels == 1512 && laptopSize.heightInPixels == 982, "1512x982 display → 1:1 points")
    let fiveKSize = TakeoverScreenshotScaling.screenshotSize(forDisplaySizeInPoints: CGSize(width: 2560, height: 1440))
    check(fiveKSize.widthInPixels == 1920 && fiveKSize.heightInPixels == 1080, "2560x1440 → 1920x1080 box")
    let portraitSize = TakeoverScreenshotScaling.screenshotSize(forDisplaySizeInPoints: CGSize(width: 1440, height: 2560))
    check(portraitSize.widthInPixels == 1080 && portraitSize.heightInPixels == 1920, "portrait 1440x2560 → 1080x1920")
    let ultrawideSize = TakeoverScreenshotScaling.screenshotSize(forDisplaySizeInPoints: CGSize(width: 3440, height: 1440))
    check(ultrawideSize.widthInPixels == 1920 && ultrawideSize.heightInPixels == 804, "ultrawide fits the width")
    for (widthInPixels, heightInPixels) in [laptopSize, fiveKSize, portraitSize, ultrawideSize] {
        check(TakeoverScreenshotScaling.fitsModelLimits(widthInPixels: widthInPixels, heightInPixels: heightInPixels, limits: limits),
              "\(widthInPixels)x\(heightInPixels) within 2576 px / 4784 tokens")
    }
    check(TakeoverScreenshotScaling.visualTokenCount(widthInPixels: 1920, heightInPixels: 1080) == 69 * 39, "token count = ceil(w/28)*ceil(h/28)")

    // With no preferred box, a 4K display must still be shrunk to the hard limits.
    let hardLimitsOnly = TakeoverScreenshotSizeLimits(maximumLongEdgeInPixels: 2576, maximumVisualTokens: 4784,
                                                      preferredMaximumWidthInPixels: 10_000, preferredMaximumHeightInPixels: 10_000)
    let fourKSize = TakeoverScreenshotScaling.screenshotSize(forDisplaySizeInPoints: CGSize(width: 3840, height: 2160), limits: hardLimitsOnly)
    check(TakeoverScreenshotScaling.fitsModelLimits(widthInPixels: fourKSize.widthInPixels, heightInPixels: fourKSize.heightInPixels, limits: hardLimitsOnly),
          "4K shrunk to the token limit (\(fourKSize.widthInPixels)x\(fourKSize.heightInPixels))")
    check(!TakeoverScreenshotScaling.fitsModelLimits(widthInPixels: fourKSize.widthInPixels + 28, heightInPixels: Int((Double(fourKSize.widthInPixels + 28) * 9 / 16).rounded()), limits: hardLimitsOnly),
          "4K size is the largest that fits")
    check(abs(Double(fourKSize.widthInPixels) / Double(fourKSize.heightInPixels) - 16.0 / 9.0) < 0.01, "4K aspect ratio kept")
}

// MARK: - Coordinate mapping across two displays

print("\nScreenshot px → CGEvent mapping")
do {
    // Primary built-in display at the AppKit origin, plus an external display to
    // its left and lower, so both its x and y AppKit origins are negative.
    let primaryDisplayHeight: CGFloat = 982
    let primaryMapping = TakeoverCoordinateMapping(screenshotWidthInPixels: 1512, screenshotHeightInPixels: 982,
                                                   displayFrameInAppKitCoordinates: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                                   primaryDisplayHeightInPoints: primaryDisplayHeight)
    let externalMapping = TakeoverCoordinateMapping(screenshotWidthInPixels: 1920, screenshotHeightInPixels: 1080,
                                                    displayFrameInAppKitCoordinates: CGRect(x: -1920, y: -300, width: 1920, height: 1080),
                                                    primaryDisplayHeightInPoints: primaryDisplayHeight)

    check(isApproximatelyEqual(primaryMapping.cgEventPoint(fromScreenshotPoint: CGPoint(x: 0, y: 0)), CGPoint(x: 0, y: 0)),
          "primary top-left → CG (0,0)")
    check(isApproximatelyEqual(primaryMapping.cgEventPoint(fromScreenshotPoint: CGPoint(x: 100, y: 50)), CGPoint(x: 100, y: 50)),
          "primary 1:1 screenshot equals CG point (y not flipped twice)")

    // External display: CG top = primaryHeight - AppKit maxY = 982 - 780 = 202.
    check(externalMapping.displayFrameInCGEventCoordinates == CGRect(x: -1920, y: 202, width: 1920, height: 1080),
          "negative-origin display CG rect (-1920, 202, 1920, 1080)")
    check(isApproximatelyEqual(externalMapping.cgEventPoint(fromScreenshotPoint: CGPoint(x: 0, y: 0)), CGPoint(x: -1920, y: 202)),
          "negative-origin top-left → CG (-1920, 202)")
    check(isApproximatelyEqual(externalMapping.cgEventPoint(fromScreenshotPoint: CGPoint(x: 960, y: 540)), CGPoint(x: -960, y: 742)),
          "negative-origin centre → CG (-960, 742)")

    // Cross-check against DrawingCoordinateMapper's AppKit point + flip.
    let appKitCentre = externalMapping.drawingCoordinateMapper.globalAppKitPoint(fromScreenshotPoint: CGPoint(x: 960, y: 540))
    check(isApproximatelyEqual(appKitCentre, CGPoint(x: -960, y: 240)), "DrawingCoordinateMapper gives AppKit (-960, 240)")
    check(isApproximatelyEqual(TakeoverCoordinateMapping.cgEventPoint(fromAppKitGlobalPoint: appKitCentre, primaryDisplayHeightInPoints: primaryDisplayHeight),
                               CGPoint(x: -960, y: 742)), "AppKit → CG flip around primary height")

    let farCornerPoint = externalMapping.cgEventPoint(fromScreenshotPoint: CGPoint(x: 5000, y: 5000))
    check(isApproximatelyEqual(farCornerPoint, CGPoint(x: -1, y: 1281)), "out-of-range clamps to the last pixel, not the next display")
    check(externalMapping.displayFrameInCGEventCoordinates.contains(farCornerPoint), "clamped point stays on its display")

    // Downscaled external display to the right: 2560x1440 points shown as 1920x1080 px.
    let scaledMapping = TakeoverCoordinateMapping(screenshotWidthInPixels: 1920, screenshotHeightInPixels: 1080,
                                                  displayFrameInAppKitCoordinates: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
                                                  primaryDisplayHeightInPoints: primaryDisplayHeight)
    check(isApproximatelyEqual(scaledMapping.cgEventPoint(fromScreenshotPoint: CGPoint(x: 960, y: 540)), CGPoint(x: 1512 + 1280, y: -458 + 720)),
          "scaled display centre → CG (2792, 262)")

    for (mappingName, mapping, screenshotPoint) in [
        ("primary", primaryMapping, CGPoint(x: 321, y: 654)),
        ("negative-origin", externalMapping, CGPoint(x: 17, y: 1000)),
        ("scaled", scaledMapping, CGPoint(x: 1234, y: 77))
    ] {
        let roundTrippedPoint = mapping.screenshotPoint(fromCGEventPoint: mapping.cgEventPoint(fromScreenshotPoint: screenshotPoint))
        check(roundTrippedPoint.map { isApproximatelyEqual($0, screenshotPoint) } ?? false, "\(mappingName) round-trips CG → screenshot px")
    }
    check(primaryMapping.screenshotPoint(fromCGEventPoint: CGPoint(x: -500, y: 400)) == nil, "point on another display → nil")
}

// MARK: - Tag parser

print("\n[TAKEOVER:] tag parser")
do {
    let offerReply = TakeoverTagParser.parse("I can do that for you. Want me to? [TAKEOVER:turn on Do Not Disturb]")
    check(offerReply.offeredTask == "turn on Do Not Disturb", "task extracted")
    check(offerReply.textWithoutTakeoverTags == "I can do that for you. Want me to?", "tag stripped from spoken text")

    let spacedReply = TakeoverTagParser.parse("Sure [ takeover :  rename the file  ] okay")
    check(spacedReply.offeredTask == "rename the file", "case-insensitive, spaces trimmed")
    check(spacedReply.textWithoutTakeoverTags == "Sure okay", "no doubled space left behind")

    let plainReply = TakeoverTagParser.parse("Just click the blue button.")
    check(plainReply.offeredTask == nil && plainReply.textWithoutTakeoverTags == "Just click the blue button.", "no tag → no task")

    let emptyTagReply = TakeoverTagParser.parse("Hmm [TAKEOVER: ] then [TAKEOVER:open Safari]")
    check(emptyTagReply.offeredTask == "open Safari", "empty tag skipped, next one used")
    check(emptyTagReply.textWithoutTakeoverTags == "Hmm then", "all tags stripped")

    let longTask = String(repeating: "x", count: 400)
    check(TakeoverTagParser.parse("[TAKEOVER:\(longTask)]").offeredTask?.count == TakeoverTagParser.maximumTaskCharacterCount, "long task capped")
    check(TakeoverTagParser.parse("[TAKEOVER:open [Safari]").offeredTask == "Safari" || TakeoverTagParser.parse("[TAKEOVER:open [Safari]").offeredTask == nil,
          "nested bracket never swallows the rest")
    check(TakeoverTagParser.parse("Let me [TAKEOVER:open Mail").offeredTask == nil, "unterminated tag is not an offer")
}

// MARK: - Consent gate

print("\nConsent gate")
do {
    var consentGate = TakeoverConsentGate()
    let refusedStartEffects = consentGate.requestStart(task: "rename the file")
    check(consentGate.state == .awaitingConsent(task: "rename the file"), "start without consent → awaitingConsent")
    check(refusedStartEffects == [.showConsentCard(task: "rename the file")], "start without consent shows the card")

    let allowEffects = consentGate.userAllowed()
    check(allowEffects == [.hideConsentCard, .startConsentedTask(task: "rename the file")], "Allow hides the card and asks for start")
    check(consentGate.consentedTask == "rename the file", "consent recorded")

    let startEffects = consentGate.requestStart(task: "rename  the file ")
    check(consentGate.state == .running(task: "rename the file", lastAction: TakeoverConsentGate.startingActionLabel), "consent → running")
    check(startEffects == [.beginRunning(task: "rename the file")], "running begins")
    check(consentGate.consentedTask == nil, "consent is single-use")

    consentGate.recordAction("Clicking")
    check(consentGate.state == .running(task: "rename the file", lastAction: "Clicking"), "last action recorded")
    check(consentGate.offer(task: "something else").isEmpty, "offer while running is ignored")

    let escapeEffects = consentGate.stop(reason: "You pressed Esc")
    check(consentGate.state == .stopped(reason: "You pressed Esc"), "Esc → stopped")
    check(escapeEffects == [.endRunning], "Esc ends running")
    check(consentGate.stop(reason: "again").isEmpty, "second stop is a no-op")

    var reuseGate = TakeoverConsentGate()
    _ = reuseGate.offer(task: "open Safari")
    _ = reuseGate.userAllowed()
    _ = reuseGate.requestStart(task: "open Safari")
    _ = reuseGate.finish(summary: "Opened Safari.")
    check(reuseGate.state == .finished(summary: "Opened Safari."), "finish → finished(summary)")
    _ = reuseGate.requestStart(task: "open Safari")
    check(reuseGate.state == .awaitingConsent(task: "open Safari"), "a finished task needs consent again")

    var transferGate = TakeoverConsentGate()
    _ = transferGate.offer(task: "open Safari")
    _ = transferGate.userAllowed()
    _ = transferGate.requestStart(task: "delete my downloads")
    check(transferGate.state == .awaitingConsent(task: "delete my downloads"), "consent does not transfer to another task")
    check(transferGate.consentedTask == nil, "mismatched start clears consent")

    var declineGate = TakeoverConsentGate()
    _ = declineGate.offer(task: "open Safari")
    check(declineGate.userDeclined() == [.hideConsentCard] && declineGate.state == .stopped(reason: "Not now"), "Not now → stopped, card hidden")
    check(declineGate.userAllowed().isEmpty, "Allow after decline does nothing")
    var freshGate = TakeoverConsentGate()
    check(freshGate.userAllowed().isEmpty, "Allow without an offer does nothing")
    var emptyGate = TakeoverConsentGate()
    check(emptyGate.offer(task: "   ").isEmpty && emptyGate.state == .idle, "empty task is ignored")

    var failGate = TakeoverConsentGate()
    _ = failGate.offer(task: "x")
    _ = failGate.userAllowed()
    _ = failGate.requestStart(task: "x")
    check(failGate.fail(message: "network") == [.endRunning] && failGate.state == .failed(message: "network"), "fail → failed(message)")
}

// MARK: - Hand-back

print("\nHand-back detector")
do {
    var handBackDetector = TakeoverHandBackDetector()
    check(!handBackDetector.isHandBack(userMouseEventKind: .move, at: CGPoint(x: 500, y: 500), timestamp: 10), "no reference yet → moves ignored")
    handBackDetector.resetReference(to: CGPoint(x: 100, y: 100))
    check(!handBackDetector.isHandBack(userMouseEventKind: .move, at: CGPoint(x: 104, y: 103), timestamp: 10), "5 pt jitter is not a hand-back")
    check(!handBackDetector.isHandBack(userMouseEventKind: .move, at: CGPoint(x: 112, y: 100), timestamp: 10), "exactly 12 pt is not a hand-back")
    check(handBackDetector.isHandBack(userMouseEventKind: .move, at: CGPoint(x: 109, y: 109), timestamp: 10), "12.7 pt diagonal is a hand-back")
    check(handBackDetector.isHandBack(userMouseEventKind: .click, at: CGPoint(x: 100, y: 100), timestamp: 10), "a user click always hands back")
    handBackDetector.agentMovedCursor(to: CGPoint(x: -900, y: 700), timestamp: 20)
    check(!handBackDetector.isHandBack(userMouseEventKind: .move, at: CGPoint(x: 100, y: 100), timestamp: 20.05),
          "stale move inside the 150 ms grace window is ignored")
    check(handBackDetector.isHandBack(userMouseEventKind: .click, at: CGPoint(x: 100, y: 100), timestamp: 20.05), "clicks are not graced")
    check(!handBackDetector.isHandBack(userMouseEventKind: .move, at: CGPoint(x: -895, y: 702), timestamp: 21), "reference follows the agent's cursor")
    check(handBackDetector.isHandBack(userMouseEventKind: .move, at: CGPoint(x: 100, y: 100), timestamp: 21), "far move after the grace window hands back")
}

// MARK: - Actions

print("\nComputer actions")
do {
    func action(_ actionName: String, _ inputJSON: String) -> TakeoverComputerAction? {
        guard let input = try? JSONDecoder().decode(TakeoverJSONValue.self, from: Data(inputJSON.utf8)) else { return nil }
        return try? TakeoverComputerActionParser.parse(actionName: actionName, input: input)
    }
    func actionError(_ actionName: String, _ inputJSON: String) -> TakeoverComputerActionParseError? {
        guard let input = try? JSONDecoder().decode(TakeoverJSONValue.self, from: Data(inputJSON.utf8)) else { return nil }
        do {
            _ = try TakeoverComputerActionParser.parse(actionName: actionName, input: input)
            return nil
        } catch let parseError as TakeoverComputerActionParseError {
            return parseError
        } catch {
            return nil
        }
    }

    check(action("left_click", #"{"coordinate":[10,20],"text":"shift"}"#) == .click(button: .left, clickCount: 1, screenshotPoint: CGPoint(x: 10, y: 20), modifiers: [.shift]),
          "left_click with coordinate + shift")
    check(action("double_click", "{}") == .click(button: .left, clickCount: 2, screenshotPoint: nil, modifiers: []), "double_click at the cursor")
    check(action("triple_click", #"{"coordinate":[1,2]}"#)?.statusLabel == "Triple-clicking", "triple_click label")
    check(action("left_click_drag", #"{"start_coordinate":[1,2],"coordinate":[30,40]}"#)
          == .leftClickDrag(startScreenshotPoint: CGPoint(x: 1, y: 2), endScreenshotPoint: CGPoint(x: 30, y: 40), modifiers: []), "left_click_drag")
    check(action("scroll", #"{"scroll_direction":"down","scroll_amount":5,"coordinate":[3,4]}"#)
          == .scroll(direction: .down, wheelClickCount: 5, screenshotPoint: CGPoint(x: 3, y: 4), modifiers: []), "scroll down 5")
    check(action("key", #"{"text":"super+shift+t","repeat":2}"#)?.statusLabel == "Pressing ⇧⌘T", "key label")
    check(action("hold_key", #"{"text":"shift","duration":1.5}"#) != nil, "hold_key")
    check(action("wait", #"{"duration":2}"#) == .wait(durationInSeconds: 2), "wait")
    check(action("type", #"{"text":"hi"}"#) == .type(text: "hi"), "type")
    check(action("screenshot", "{}") == .screenshot && action("cursor_position", "{}") == .cursorPosition, "screenshot + cursor_position")
    check(action("left_mouse_down", "{}") == .leftMouseDown && action("left_mouse_up", "{}") == .leftMouseUp, "mouse down/up")
    check(actionError("zoom", #"{"region":[0,0,10,10]}"#) == .unsupportedAction("zoom"), "zoom is unsupported (disabled in the toolset)")
    check(actionError("mouse_move", "{}") == .missingField(action: "mouse_move", field: "coordinate"), "mouse_move needs a coordinate")
    check(actionError("left_click", #"{"coordinate":[-5,2]}"#) == .invalidField(action: "left_click", field: "coordinate"), "negative coordinate rejected")
    check(actionError("key", #"{"text":"cmd+banana"}"#) == .invalidKey(action: "key", keyText: "cmd+banana"), "unknown key rejected")
    check(actionError("key", #"{"text":"a","repeat":500}"#) == .invalidField(action: "key", field: "repeat"), "repeat over 100 rejected")
    check(actionError("wait", #"{"duration":301}"#) == .invalidField(action: "wait", field: "duration"), "wait over 300 s rejected")
    check(actionError("scroll", #"{"scroll_direction":"sideways"}"#) == .invalidField(action: "scroll", field: "scroll_direction"), "bad scroll direction")
}

// MARK: - Messages request / response JSON

print("\nMessages request JSON")
do {
    let configuration = TakeoverMessagesRequestConfiguration(model: TakeoverMessagesRequestConfiguration.defaultModel)
    check(configuration.model == "claude-opus-5-5", "default model claude-opus-5-5")
    check(TakeoverMessagesProtocol.anthropicBetaHeaderValue(configuration: configuration) == nil, "toolset needs no anthropic-beta header")
    var betaConfiguration = configuration
    betaConfiguration.betaFeatureNames = ["server-side-fallback-2026-07-01", "", "thinking-display-updates-2026-08-18"]
    check(TakeoverMessagesProtocol.anthropicBetaHeaderValue(configuration: betaConfiguration)
          == "server-side-fallback-2026-07-01,thinking-display-updates-2026-08-18", "optional betas joined with commas")

    let firstUserMessage = TakeoverMessagesProtocol.initialUserMessage(task: "open Safari", base64EncodedScreenshot: "AAAA/+==",
                                                                       screenshotMediaType: "image/jpeg",
                                                                       screenshotWidthInPixels: 1512, screenshotHeightInPixels: 982)
    let requestBody = jsonObject(TakeoverMessagesProtocol.requestBody(configuration: configuration,
                                                                       systemPrompt: TakeoverPrompts.computerUseSystemPrompt,
                                                                       conversationMessages: [firstUserMessage]))
    let tools = requestBody["tools"] as? [[String: Any]]
    check(tools?.count == 1 && tools?.first?["type"] as? String == "computer_toolset_20260801", "tool type computer_toolset_20260801")
    check(tools?.first?["name"] == nil && tools?.first?["display_width_px"] == nil, "toolset entry has no name / display size")
    let zoomConfig = (tools?.first?["configs"] as? [String: Any])?["zoom"] as? [String: Any]
    check(zoomConfig?["enabled"] as? Bool == false, "zoom turned off in configs")
    check(requestBody["model"] as? String == "claude-opus-5-5" && requestBody["max_tokens"] as? Int == 16000, "model + integer max_tokens")
    check((requestBody["thinking"] as? [String: Any])?["type"] as? String == "adaptive", "adaptive thinking")
    check((requestBody["output_config"] as? [String: Any])?["effort"] as? String == "medium", "explicit effort")
    check(requestBody["fallbacks"] == nil && requestBody["temperature"] == nil, "no fallbacks/sampling params by default")
    let firstContent = ((requestBody["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
    let firstImageSource = firstContent?.last?["source"] as? [String: Any]
    check(firstImageSource?["type"] as? String == "base64" && firstImageSource?["data"] as? String == "AAAA/+==", "initial screenshot as base64 image")
    check((firstContent?.first?["text"] as? String)?.contains("1512x982") == true, "initial text states the screenshot size")
    let encodedBodyText = String(data: (try? TakeoverMessagesProtocol.requestBody(configuration: configuration, systemPrompt: "s", conversationMessages: [firstUserMessage]).encodedData()) ?? Data(), encoding: .utf8) ?? ""
    check(encodedBodyText.contains("AAAA/+==") && !encodedBodyText.contains("\\/"), "base64 slashes are not escaped")

    let screenshotResult = jsonObject(TakeoverMessagesProtocol.toolResultBlock(toolUseIdentifier: "toolu_1",
                                                                               outcome: .screenshot(base64EncodedImage: "QkFTRTY0", mediaType: "image/jpeg")))
    check(screenshotResult["type"] as? String == "tool_result" && screenshotResult["tool_use_id"] as? String == "toolu_1", "tool_result id")
    check(screenshotResult["toolset_name"] as? String == "computer", "tool_result echoes toolset_name")
    let resultImage = (screenshotResult["content"] as? [[String: Any]])?.first
    let resultImageSource = resultImage?["source"] as? [String: Any]
    check(resultImage?["type"] as? String == "image" && resultImageSource?["media_type"] as? String == "image/jpeg"
          && resultImageSource?["data"] as? String == "QkFTRTY0", "tool_result carries the screenshot image")
    check(screenshotResult["is_error"] == nil, "success result has no is_error")

    let errorResult = jsonObject(TakeoverMessagesProtocol.toolResultBlock(toolUseIdentifier: "toolu_2",
                                                                          outcome: .error(TakeoverMessagesProtocol.notExecutedAfterEarlierFailureText)))
    check(errorResult["is_error"] as? Bool == true && errorResult["content"] as? String == "Not executed: an earlier computer action in this turn failed.",
          "skipped action uses the documented text")
    check(jsonObject(TakeoverMessagesProtocol.toolResultBlock(toolUseIdentifier: "t", outcome: .text("OK")))["content"] as? String == "OK", "plain OK result")
    check(TakeoverPrompts.computerUseSystemPrompt.contains("password") && TakeoverPrompts.computerUseSystemPrompt.contains("purchase")
          && TakeoverPrompts.computerUseSystemPrompt.contains("summary"), "system prompt has the safety + summary rules")
    check(TakeoverPrompts.voiceCompanionInstructions.contains("[TAKEOVER:"), "companion instructions teach the tag")
}

print("\nMessages response parsing")
do {
    let responseJSON = """
    {"id":"msg_1","type":"message","role":"assistant","stop_reason":"tool_use",
     "content":[
      {"type":"thinking","thinking":"","signature":"c2lnbmF0dXJl/x+y"},
      {"type":"text","text":"Opening Safari."},
      {"type":"tool_use","id":"toolu_a","name":"key","toolset_name":"computer","input":{"text":"super+space"}},
      {"type":"tool_use","id":"toolu_b","name":"type","toolset_name":"computer","input":{"text":"Safari\\n"}}
     ]}
    """
    let parsedResponse = try? TakeoverMessagesProtocol.parseResponse(Data(responseJSON.utf8))
    check(parsedResponse?.stopReason == "tool_use", "stop_reason parsed")
    check(parsedResponse?.toolUseCalls.map(\.actionName) == ["key", "type"], "batched member calls in order")
    check(parsedResponse?.toolUseCalls.first?.toolsetName == "computer", "toolset_name read")
    check(parsedResponse?.combinedText == "Opening Safari.", "text collected")
    if let parsedResponse {
        let replayedAssistant = jsonObject(TakeoverMessagesProtocol.assistantMessage(contentBlocks: parsedResponse.contentBlocks))
        let replayedThinking = (replayedAssistant["content"] as? [[String: Any]])?.first
        check(replayedThinking?["signature"] as? String == "c2lnbmF0dXJl/x+y" && replayedThinking?["type"] as? String == "thinking",
              "thinking block replayed unchanged")
    } else {
        check(false, "thinking block replayed unchanged")
    }

    let errorEnvelope = #"{"type":"error","error":{"type":"invalid_request_error","message":"bad tool"}}"#
    do {
        _ = try TakeoverMessagesProtocol.parseResponse(Data(errorEnvelope.utf8))
        check(false, "API error envelope throws")
    } catch let responseError as TakeoverMessagesResponseError {
        check(responseError == .apiError(type: "invalid_request_error", message: "bad tool"), "API error envelope throws")
    } catch {
        check(false, "API error envelope throws")
    }
    check((try? TakeoverMessagesProtocol.parseResponse(Data("not json".utf8))) == nil, "garbage throws")
}

print("\ntakeover logic tests: \(passedCheckCount)/\(passedCheckCount + failedCheckNames.count) passed")
if !failedCheckNames.isEmpty {
    print("Failed: \(failedCheckNames.joined(separator: ", "))")
    exit(1)
}
