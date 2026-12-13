// Pure logic tests for the drawing engine's Swift side:
// DrawingProgramExtractor (tags, fenced programs, spoken text),
// DrawingSpeechPacer (distribution, lead time, words/sec fallback) and
// DrawingCoordinateMapper. Compiled by tools/logic-tests/run.sh with sources.txt.

import CoreGraphics
import Foundation

var passedCheckCount = 0
var failedCheckCount = 0
func check(_ condition: Bool, _ description: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(description)")
    } else {
        failedCheckCount += 1
        print("  FAIL  \(description)")
    }
}
func isClose(_ first: Double, _ second: Double, tolerance: Double = 0.0001) -> Bool {
    abs(first - second) <= tolerance
}

// MARK: - Tags

print("Tag parsing")
do {
    let highlight = DrawingProgramExtractor.parseTag(named: "HIGHLIGHT", body: "100,200,300,40:search bar")
    check(highlight?.kind == .highlight, "HIGHLIGHT becomes a highlight mark")
    check(highlight?.frame == DrawingRect(x: 100, y: 200, width: 300, height: 40), "HIGHLIGHT frame")
    check(highlight?.label == "search bar", "HIGHLIGHT label")
    check(highlight?.style.bandHeight == 40 && (highlight?.style.opacity ?? 1) < 1, "HIGHLIGHT is a translucent band as tall as the area")
    check(highlight?.screenIndex == nil, "no screen suffix means the cursor screen")

    let circle = DrawingProgramExtractor.parseTag(named: "CIRCLE", body: "640, 400, 30:run button:screen2")
    check(circle?.kind == .circle && circle?.anchor == DrawingPoint(x: 640, y: 400), "CIRCLE centre")
    check(circle?.screenIndex == 1, "CIRCLE :screen2 becomes screenIndex 1")
    check(circle?.label == "run button", "CIRCLE label without the screen suffix")
    let circlePointsStayOnRadius = circle?.strokes.first?.allSatisfy { isClose(hypot($0.x - 640, $0.y - 400), 30, tolerance: 0.01) } ?? false
    check(circlePointsStayOnRadius, "CIRCLE stroke runs around the radius")

    let arrow = DrawingProgramExtractor.parseTag(named: "ARROW", body: "10,20,300,200:look here")
    check(arrow?.kind == .arrow && arrow?.strokes.count == 3, "ARROW has a shaft and two head strokes")
    check(arrow?.anchor == DrawingPoint(x: 300, y: 200), "ARROW anchor is the tip")
    check(arrow?.labelPosition == DrawingPoint(x: 10, y: 20) && arrow?.labelAlignment == .right, "ARROW label sits at the tail, away from the direction")

    let point = DrawingProgramExtractor.parseTag(named: "POINT", body: "400,300:terminal:screen2")
    check(point?.kind == .point && point?.anchor == DrawingPoint(x: 400, y: 300), "POINT upstream form x,y:label:screenN")
    check(point?.label == "terminal" && point?.screenIndex == 1, "POINT label + screen2")
    let pointWithoutLabel = DrawingProgramExtractor.parseTag(named: "POINT", body: "400,300:screen3")
    check(pointWithoutLabel?.label == nil && pointWithoutLabel?.screenIndex == 2, "POINT x,y:screenN without a label")
    check(DrawingProgramExtractor.parseTag(named: "POINT", body: "none") == nil, "POINT:none is no mark")
    check(DrawingProgramExtractor.parseTag(named: "CIRCLE", body: "1,2:oops") == nil, "wrong number count is rejected")
    check(DrawingProgramExtractor.parseTag(named: "HIGHLIGHT", body: "1,2,0,5") == nil, "zero-size highlight is rejected")
    check(DrawingProgramExtractor.parseTag(named: "CIRCLE", body: "1,2,3:x:Screen 4")?.screenIndex == 3, "screen suffix tolerates case and a space")
}

print("Extraction: tags in a reply")
do {
    let reply = "Open the color inspector up in the toolbar. [CIRCLE:1100,42,20:color inspector] Then drag the wheel. [ARROW:900,300,1000,400] [POINT:1100,42:color inspector]"
    let result = DrawingProgramExtractor.extract(from: reply)
    check(result.spokenText == "Open the color inspector up in the toolbar. Then drag the wheel.", "tags are stripped from the spoken text: \"\(result.spokenText)\"")
    check(result.tagBeats.count == 2, "two text runs make two beats")
    check(result.tagBeats.first?.marks.map(\.kind) == [.circle], "a tag joins the text before it")
    check(result.tagBeats.last?.marks.map(\.kind) == [.arrow, .point], "back-to-back tags stay with the text before them")
    check(result.drawingProgramSources.isEmpty, "no programs in a tag-only reply")
    check(result.hasDrawingContent, "tags count as drawing content")

    let leadingTagResult = DrawingProgramExtractor.extract(from: "[HIGHLIGHT:10,60,200,30:menu] That's the menu.")
    check(leadingTagResult.tagBeats.count == 1 && leadingTagResult.tagBeats[0].text == "That's the menu.", "a leading tag joins the text after it")
    check(leadingTagResult.tagBeats[0].marks.first?.kind == .highlight, "leading tag mark kept")

    let upstreamReply = "that's over on your other monitor — see the terminal window? [POINT:400,300:terminal:screen2]"
    let upstreamResult = DrawingProgramExtractor.extract(from: upstreamReply)
    check(upstreamResult.spokenText == "that's over on your other monitor — see the terminal window?", "upstream trailing POINT is stripped")
    check(upstreamResult.tagBeats.first?.marks.first?.screenIndex == 1, "upstream POINT screen2 keeps its screen")

    let noneResult = DrawingProgramExtractor.extract(from: "html is the skeleton of a page. [POINT:none]")
    check(noneResult.spokenText == "html is the skeleton of a page." && !noneResult.hasDrawingContent, "POINT:none is stripped and draws nothing")

    let malformedResult = DrawingProgramExtractor.extract(from: "Look here [CIRCLE:oops] now.")
    check(malformedResult.spokenText == "Look here now." && !malformedResult.hasDrawingContent, "malformed tags are stripped, not spoken")

    let plainResult = DrawingProgramExtractor.extract(from: "Just talking.")
    check(plainResult.spokenText == "Just talking." && plainResult.tagBeats.count == 1 && plainResult.tagBeats[0].marks.isEmpty, "plain text stays one mark-free beat")
}

print("Extraction: fenced programs")
do {
    let reply = """
    Here's how.
    ```draw
    say("This is the save button.");
    circle(1100, 42, 24);
    ```
    Anything else?
    """
    let result = DrawingProgramExtractor.extract(from: reply)
    check(result.drawingProgramSources == ["say(\"This is the save button.\");\ncircle(1100, 42, 24);"], "fenced draw block extracted")
    check(result.spokenText == "Here's how.\n\nAnything else?", "block removed from spoken text: \"\(result.spokenText.replacingOccurrences(of: "\n", with: "\\n"))\"")
    check(result.hasDrawingContent, "a program counts as drawing content")

    let twoBlocks = DrawingProgramExtractor.extract(from: "```draw\nsay(\"a\")\n```\nmiddle\n```DRAW\nsay(\"b\")\n```")
    check(twoBlocks.drawingProgramSources == ["say(\"a\")", "say(\"b\")"], "two blocks, in order, fence tag case-insensitive")
    check(twoBlocks.spokenText == "middle", "only the text between blocks is spoken")

    let truncated = DrawingProgramExtractor.extract(from: "Sure.\n```draw\nsay(\"cut off")
    check(truncated.drawingProgramSources == ["say(\"cut off"], "an unterminated block at the end is still extracted")
    check(truncated.spokenText == "Sure.", "and never spoken")

    let otherLanguage = DrawingProgramExtractor.extract(from: "```swift\nlet x = 1\n```")
    check(otherLanguage.drawingProgramSources.isEmpty, "other fenced languages are left alone")
}

// MARK: - Pacing

func makeBeat(_ text: String, markCount: Int) -> DrawingBeat {
    let mark = DrawingMark(kind: .check, strokes: [], anchor: nil, frame: nil, label: nil, labelPosition: nil, labelAlignment: nil, style: .defaultInk, screenIndex: nil)
    return DrawingBeat(text: text, marks: Array(repeating: mark, count: markCount))
}

print("Speech pacing")
do {
    let pacer = DrawingSpeechPacer()
    let beats = [makeBeat("first beat text", markCount: 4), makeBeat("second", markCount: 1), makeBeat("no marks here", markCount: 0), makeBeat("last", markCount: 2)]
    let reveals = pacer.schedule(beats: beats, beatSpeechDurations: [2.0, 1.0, 3.0, 1.0])
    check(reveals.count == 7, "one reveal per mark")
    let firstBeatStarts = reveals.filter { $0.beatIndex == 0 }.map(\.startTime)
    check(isClose(firstBeatStarts[0], 0), "the very first mark starts at 0 (lead clamped)")
    check(isClose(firstBeatStarts[1], 0.5 - 0.12) && isClose(firstBeatStarts[2], 1.0 - 0.12) && isClose(firstBeatStarts[3], 1.5 - 0.12), "beat 0 marks spread evenly over 2 s with a 120 ms lead: \(firstBeatStarts)")
    check(reveals.filter { $0.beatIndex == 0 }.allSatisfy { isClose($0.duration, 0.425) }, "reveal lasts 85% of the slot")
    let secondBeatReveal = reveals.first { $0.beatIndex == 1 }!
    check(isClose(secondBeatReveal.startTime, 2.0 - 0.12), "beat 1 starts after beat 0's speech, minus the lead")
    check(isClose(secondBeatReveal.duration, 0.85), "a 1 s slot reveals in 0.85 s")
    let longSlotReveal = pacer.schedule(beats: [makeBeat("long", markCount: 1)], beatSpeechDurations: [4.0])[0]
    check(isClose(longSlotReveal.duration, DrawingSpeechPacer.maximumRevealDuration), "a long slot is capped at the maximum reveal duration")
    let crowdedReveal = pacer.schedule(beats: [makeBeat("busy", markCount: 10)], beatSpeechDurations: [1.0])[0]
    check(isClose(crowdedReveal.duration, DrawingSpeechPacer.minimumRevealDuration), "a crowded beat never reveals faster than the minimum")
    let lastBeatStarts = reveals.filter { $0.beatIndex == 3 }.map(\.startTime)
    check(isClose(lastBeatStarts[0], 6.0 - 0.12) && isClose(lastBeatStarts[1], 6.5 - 0.12), "a mark-free beat still takes its speech time: \(lastBeatStarts)")
    check(reveals.map(\.markIndexInBeat) == [0, 1, 2, 3, 0, 0, 1], "mark indices follow beat order")
    check(zip(reveals, reveals.dropFirst()).allSatisfy { $0.startTime <= $1.startTime }, "reveals come out in time order")
}

print("Words-per-second fallback")
do {
    let pacer = DrawingSpeechPacer()
    // 13 words at 2.6 words/s = 5 s.
    let thirteenWords = "one two three four five six seven eight nine ten eleven twelve thirteen"
    check(isClose(DrawingSpeechPacer.estimatedSpeechDuration(for: thirteenWords), 5.0), "13 words take 5 s at 2.6 words/s")
    let beats = [makeBeat(thirteenWords, markCount: 2), makeBeat("next", markCount: 1)]
    let estimatedReveals = pacer.schedule(beats: beats, beatSpeechDurations: nil)
    check(isClose(estimatedReveals[1].startTime, 2.5 - 0.12), "nil durations use the estimate (mark 2 at 2.5 s - lead)")
    check(isClose(estimatedReveals[2].startTime, 5.0 - 0.12), "the next beat starts after the estimated 5 s")

    let partialReveals = pacer.schedule(beats: beats, beatSpeechDurations: [1.0])
    check(isClose(partialReveals[2].startTime, 1.0 - 0.12), "known durations are used where given")
    let zeroReveals = pacer.schedule(beats: beats, beatSpeechDurations: [0, 0])
    check(isClose(zeroReveals[2].startTime, 5.0 - 0.12), "a non-positive duration falls back to the estimate")

    let silentReveals = pacer.schedule(beats: [makeBeat("", markCount: 3)], beatSpeechDurations: nil)
    check(isClose(silentReveals[2].startTime, 1.0 - 0.12), "a silent beat paces its marks at 0.5 s each")

    let distributed = DrawingSpeechPacer.beatSpeechDurations(distributingTotalDuration: 6, across: [makeBeat("a b", markCount: 0), makeBeat("c d e f", markCount: 0)])
    check(isClose(distributed[0], 2) && isClose(distributed[1], 4), "one clip's length splits across beats by word count")
}

// MARK: - Coordinate mapping

print("Coordinate mapping")
do {
    // Same numbers as CompanionManager's comment: a 1280x831 screenshot of a 1512x982 display.
    let secondaryDisplayFrame = CGRect(x: 1512, y: -200, width: 1512, height: 982)
    let mapper = DrawingCoordinateMapper(screenshotWidthInPixels: 1280, screenshotHeightInPixels: 831, displayFrame: secondaryDisplayFrame)
    let topLeft = mapper.displayLocalAppKitPoint(fromScreenshotPoint: CGPoint(x: 0, y: 0))
    check(isClose(topLeft.x, 0) && isClose(topLeft.y, 982), "screenshot top-left is the display's top-left in AppKit space")
    let centre = mapper.globalAppKitPoint(fromScreenshotPoint: CGPoint(x: 640, y: 415.5))
    check(isClose(centre.x, 1512 + 756) && isClose(centre.y, -200 + 491), "centre maps to the global display centre")
    let clamped = mapper.displayLocalAppKitPoint(fromScreenshotPoint: CGPoint(x: 5000, y: -50))
    check(isClose(clamped.x, 1512) && isClose(clamped.y, 982), "points outside the screenshot are clamped")
    check(isClose(mapper.displayPointsLength(fromScreenshotVerticalLength: 831), 982), "vertical lengths scale to points")
}

// MARK: - JSON decoding

print("Decoding engine JSON")
do {
    let engineJSON = """
    {"text":"hi","marks":[{"kind":"box","strokes":[[[1,2],[3,4.5]]],"anchor":[2,3],"frame":[1,2,3,4],"label":"x","labelPosition":[2,0],"labelAlignment":"above","style":{"tone":"ink","opacity":1,"lineWidth":3.5,"bandHeight":null,"tiltDegrees":null},"screenIndex":1}]}
    """
    let beat = try? JSONDecoder().decode(DrawingBeat.self, from: Data(engineJSON.utf8))
    check(beat?.marks.first?.strokes == [[DrawingPoint(x: 1, y: 2), DrawingPoint(x: 3, y: 4.5)]], "point arrays decode")
    check(beat?.marks.first?.frame == DrawingRect(x: 1, y: 2, width: 3, height: 4), "frame arrays decode")
    check(beat?.marks.first?.labelAlignment == .above && beat?.marks.first?.screenIndex == 1, "alignment + screen decode")
    if let beat, let reencoded = try? JSONEncoder().encode(beat) {
        check((try? JSONDecoder().decode(DrawingBeat.self, from: reencoded)) == beat, "beats round-trip through JSON")
    } else {
        check(false, "beats round-trip through JSON")
    }
}

// MARK: - Image card tags

print("ImageCardTagParser")
do {
    let parseResult = ImageCardTagParser.parse("Here is what it looks like. [IMAGES:golden gate bridge at sunset] Hope that helps.")
    check(parseResult.imageSearchQueries == ["golden gate bridge at sunset"], "extracts the [IMAGES:query] query")
    check(parseResult.spokenText == "Here is what it looks like. Hope that helps.", "spoken text drops the tag and tidies spaces")

    let lowercaseResult = ImageCardTagParser.parse("Look [images: red panda ]")
    check(lowercaseResult.imageSearchQueries == ["red panda"], "tag name is case-insensitive and the query is trimmed")

    let emptyQueryResult = ImageCardTagParser.parse("Nothing [IMAGES:   ] here")
    check(emptyQueryResult.imageSearchQueries.isEmpty && emptyQueryResult.spokenText == "Nothing here", "an empty query is dropped but the tag is still removed")

    let twoTagResult = ImageCardTagParser.parse("[IMAGES:cats] and [IMAGES:dogs]")
    check(twoTagResult.imageSearchQueries == ["cats", "dogs"], "several tags come back in reply order")

    let noTagResult = ImageCardTagParser.parse("Plain reply with [POINT:1,2:x] inside.")
    check(noTagResult.imageSearchQueries.isEmpty && noTagResult.spokenText == "Plain reply with [POINT:1,2:x] inside.", "other tags are left alone")

    let unclosedResult = ImageCardTagParser.parse("Look [IMAGES:never closes")
    check(unclosedResult.imageSearchQueries.isEmpty && unclosedResult.spokenText == "Look [IMAGES:never closes", "an unclosed tag is left in place by parse")

    let multilineResult = ImageCardTagParser.parse("Line one.\n[IMAGES:cats]\nLine two.")
    check(multilineResult.spokenText == "Line one.\n\nLine two.", "line breaks are kept")
}

print("ImageCardTagParser streaming")
do {
    check(ImageCardTagParser.liveSpokenText(fromStreamingResponse: "Here it is [") == "Here it is", "a lone trailing bracket is held back")
    check(ImageCardTagParser.liveSpokenText(fromStreamingResponse: "Here it is [IMA") == "Here it is", "a partial tag name is held back")
    check(ImageCardTagParser.liveSpokenText(fromStreamingResponse: "Here it is [IMAGES:gold") == "Here it is", "a tag with a half-arrived query is held back")
    check(ImageCardTagParser.liveSpokenText(fromStreamingResponse: "Here it is [IMAGES:gold] now") == "Here it is now", "a complete tag is removed")
    check(ImageCardTagParser.liveSpokenText(fromStreamingResponse: "Press [Cmd] now") == "Press [Cmd] now", "an unrelated bracket pair is kept")
    check(ImageCardTagParser.liveSpokenText(fromStreamingResponse: "Press [Cm") == "Press [Cm", "an unrelated partial bracket is kept")
    let replyWithTag = "Sure. [IMAGES:eiffel tower] That is it."
    var everyPrefixIsClean = true
    for prefixLength in 0...replyWithTag.count {
        let livePrefixText = ImageCardTagParser.liveSpokenText(fromStreamingResponse: String(replyWithTag.prefix(prefixLength)))
        if livePrefixText.contains("[") || livePrefixText.contains("IMAGES") { everyPrefixIsClean = false }
    }
    check(everyPrefixIsClean, "no streaming prefix ever shows tag markup")
}

print("Photo marks")
do {
    let photoJSON = """
    {"text":"look","marks":[{"kind":"photo","strokes":[],"anchor":[220,290],"frame":[100,200,240,180],"label":"San Francisco","query":"golden gate bridge","labelPosition":null,"labelAlignment":null,"style":{"tone":"photo","opacity":1,"lineWidth":3.5,"bandHeight":null,"tiltDegrees":-1.5},"screenIndex":null}]}
    """
    let photoBeat = try? JSONDecoder().decode(DrawingBeat.self, from: Data(photoJSON.utf8))
    let photoMark = photoBeat?.marks.first
    check(photoMark?.kind == .photo, "photo kind decodes")
    check(photoMark?.query == "golden gate bridge" && photoMark?.label == "San Francisco", "photo query and caption decode")
    check(photoMark?.frame == DrawingRect(x: 100, y: 200, width: 240, height: 180), "photo frame decodes")
    check(photoMark?.isScreenPointingMark == true, "a photo is tied to what is on screen")
    let markWithoutQueryJSON = """
    {"text":"","marks":[{"kind":"box","strokes":[],"anchor":null,"frame":null,"label":null,"labelPosition":null,"labelAlignment":null,"style":{"tone":"ink","opacity":1,"lineWidth":3.5,"bandHeight":null,"tiltDegrees":null},"screenIndex":null}]}
    """
    let boxBeat = try? JSONDecoder().decode(DrawingBeat.self, from: Data(markWithoutQueryJSON.utf8))
    check(boxBeat?.marks.first?.query == nil, "marks without a query still decode")
}

print("ImageSearchResponse")
do {
    let responseJSON = """
    {"images":[{"url":"https://a.example/full.jpg","thumbnailUrl":"https://a.example/thumb.jpg","width":2000,"height":1200,"title":"Bridge","sourceDomain":"a.example"},{"url":"https://b.example/x.jpg","thumbnailUrl":"https://b.example/x-t.jpg","width":0,"height":0,"title":"","sourceDomain":"b.example"}]}
    """
    let decodedResponse = try? JSONDecoder().decode(ImageSearchResponse.self, from: Data(responseJSON.utf8))
    check(decodedResponse?.images.count == 2, "images decode")
    check(decodedResponse?.images.first?.thumbnailURL?.absoluteString == "https://a.example/thumb.jpg", "thumbnail url becomes a URL")
    check(decodedResponse?.images.first?.fullImageURL?.absoluteString == "https://a.example/full.jpg", "full image url becomes a URL")
    check(decodedResponse?.images.first?.sourceDomain == "a.example", "source domain decodes")
    let unsafeSchemeImage = ImageSearchResultItem(url: "javascript:alert(1)", thumbnailUrl: "file:///etc/passwd", width: 1, height: 1, title: "", sourceDomain: "")
    check(unsafeSchemeImage.fullImageURL == nil && unsafeSchemeImage.thumbnailURL == nil, "only http(s) urls are usable")
    let requestBody = ImageSearchRequestBody(query: "cat", count: 6)
    let encodedRequestBody = (try? JSONEncoder().encode(requestBody)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(encodedRequestBody?["query"] as? String == "cat" && encodedRequestBody?["count"] as? Int == 6, "request body encodes query and count")
}

print("\nForegroundApplicationChangeFilter")
do {
    let deskbuddyProcessIdentifier: pid_t = 100
    let terminalProcessIdentifier: pid_t = 200
    let finderProcessIdentifier: pid_t = 300
    var foregroundChangeFilter = ForegroundApplicationChangeFilter(
        ownProcessIdentifier: deskbuddyProcessIdentifier,
        initialForegroundProcessIdentifier: terminalProcessIdentifier
    )
    check(!foregroundChangeFilter.isScreenContentChange(activatedProcessIdentifier: deskbuddyProcessIdentifier),
          "Deskbuddy coming forward (panel or notch) is not a screen change")
    check(!foregroundChangeFilter.isScreenContentChange(activatedProcessIdentifier: terminalProcessIdentifier),
          "focus handed back to the app that was already in front is not a screen change")
    check(foregroundChangeFilter.isScreenContentChange(activatedProcessIdentifier: finderProcessIdentifier),
          "a different app coming forward is a screen change")
    check(!foregroundChangeFilter.isScreenContentChange(activatedProcessIdentifier: finderProcessIdentifier),
          "the new front app activating again is not another change")
    check(foregroundChangeFilter.isScreenContentChange(activatedProcessIdentifier: terminalProcessIdentifier),
          "switching back to the earlier app is a screen change")
    check(foregroundChangeFilter.isScreenContentChange(activatedProcessIdentifier: nil),
          "a Space change (no app) is always a screen change")

    var filterWithUnknownStart = ForegroundApplicationChangeFilter(
        ownProcessIdentifier: deskbuddyProcessIdentifier,
        initialForegroundProcessIdentifier: nil
    )
    check(filterWithUnknownStart.isScreenContentChange(activatedProcessIdentifier: terminalProcessIdentifier),
          "with no known front app, the first foreign activation is a screen change")
}

print("\ndrawing logic tests: \(passedCheckCount)/\(passedCheckCount + failedCheckCount) passed")
if failedCheckCount > 0 {
    exit(1)
}
