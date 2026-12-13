//
//  ScreenDrawingController.swift
//  leanring-buddy
//
//  The public face of the drawing engine. The integrator:
//    1. appends `modelDrawingInstructions` to the system prompt,
//    2. runs DrawingProgramExtractor on the reply (and DrawingProgramRunner
//       on any ```draw programs) to get beats,
//    3. calls `present(beats:screenCaptures:beatSpeechDurations:)` as speech starts,
//    4. flies the blue cursor in `onPointRequested`,
//    5. calls `screenContentDidChange()` when the screen under a drawing
//       changes, and `clearAll()` on a new turn.
//

import AppKit
import Combine
import QuartzCore

@MainActor
final class ScreenDrawingController: ObservableObject {

    @Published private(set) var hasVisibleMarks: Bool = false

    /// A `point` mark reached its moment: (global AppKit point, display frame, label).
    /// Hook this to the existing blue cursor flight.
    var onPointRequested: ((CGPoint, CGRect, String?) -> Void)?

    /// The user dismissed the drawing (Esc or the Clear button), for example
    /// to stop speech that belongs to it.
    var onUserDismissedDrawing: (() -> Void)?

    private let overlayManager = ScreenDrawingOverlayManager()
    private let speechPacer = DrawingSpeechPacer()
    /// Timed work for marks that are events rather than layers (`point`, `clear`).
    private var pendingMarkEventTasks: [Task<Void, Never>] = []

    init() {
        overlayManager.onVisibleMarksChanged = { [weak self] hasVisibleMarks in
            self?.hasVisibleMarks = hasVisibleMarks
        }
        overlayManager.onUserClearedDrawing = { [weak self] in
            self?.cancelPendingMarkEvents()
            self?.onUserDismissedDrawing?()
        }
    }

    /// Draws `beats` in step with speech that starts now. Replaces whatever
    /// was drawn before. `beatSpeechDurations` are the measured audio lengths
    /// per beat; pass nil to estimate from the words (2.6 words/sec).
    func present(beats: [DrawingBeat], screenCaptures: [CompanionScreenCapture], beatSpeechDurations: [TimeInterval]?) {
        clearAll()
        guard !screenCaptures.isEmpty else { return }

        let speechStartHostTime = CACurrentMediaTime()
        let scheduledReveals = speechPacer.schedule(beats: beats, beatSpeechDurations: beatSpeechDurations)

        for scheduledReveal in scheduledReveals {
            let mark = beats[scheduledReveal.beatIndex].marks[scheduledReveal.markIndexInBeat]
            let coordinateMapper = Self.coordinateMapper(forScreenIndex: mark.screenIndex, screenCaptures: screenCaptures)
            let revealStartHostTime = speechStartHostTime + scheduledReveal.startTime

            switch mark.kind {
            case .point:
                schedulePointRequest(for: mark, coordinateMapper: coordinateMapper, afterDelay: scheduledReveal.startTime)
            case .clear:
                scheduleClear(revealedBefore: revealStartHostTime, afterDelay: scheduledReveal.startTime)
            default:
                // Layers are added now with a future begin time, so Core
                // Animation does the timing; nothing to schedule here.
                overlayManager.addMark(
                    mark,
                    coordinateMapper: coordinateMapper,
                    revealStartHostTime: revealStartHostTime,
                    revealDuration: scheduledReveal.duration
                )
            }
        }
    }

    func clearAll() {
        cancelPendingMarkEvents()
        overlayManager.clearAll()
    }

    /// Call when the content under the drawing changed (window moved or
    /// closed, app or Space switched). Pointers are dropped because they no
    /// longer match what they pointed at; sticky notes stay. If nothing is
    /// left, the drawing clears completely.
    func screenContentDidChange() {
        cancelPendingMarkEvents()
        overlayManager.handleScreenContentChanged()
    }

    // MARK: - Timed Mark Events

    private func schedulePointRequest(for mark: DrawingMark, coordinateMapper: DrawingCoordinateMapper, afterDelay delay: TimeInterval) {
        guard let anchor = mark.anchor else { return }
        let globalPoint = coordinateMapper.globalAppKitPoint(fromScreenshotPoint: anchor.cgPoint)
        let displayFrame = coordinateMapper.displayFrame
        let pointLabel = mark.label
        scheduleMarkEvent(afterDelay: delay) { [weak self] in
            self?.onPointRequested?(globalPoint, displayFrame, pointLabel)
        }
    }

    private func scheduleClear(revealedBefore hostTime: CFTimeInterval, afterDelay delay: TimeInterval) {
        scheduleMarkEvent(afterDelay: delay) { [weak self] in
            self?.overlayManager.removeMarks(revealedBefore: hostTime)
        }
    }

    private func scheduleMarkEvent(afterDelay delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        let markEventTask = Task { @MainActor in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            action()
        }
        pendingMarkEventTasks.append(markEventTask)
    }

    private func cancelPendingMarkEvents() {
        for markEventTask in pendingMarkEventTasks {
            markEventTask.cancel()
        }
        pendingMarkEventTasks.removeAll()
    }

    // MARK: - Screens

    /// Marks without a screen go to the cursor's screen, like `[POINT]` tags
    /// without `:screenN`. An out-of-range index falls back the same way.
    private static func coordinateMapper(forScreenIndex screenIndex: Int?, screenCaptures: [CompanionScreenCapture]) -> DrawingCoordinateMapper {
        let targetScreenCapture: CompanionScreenCapture
        if let screenIndex, screenCaptures.indices.contains(screenIndex) {
            targetScreenCapture = screenCaptures[screenIndex]
        } else {
            targetScreenCapture = screenCaptures.first(where: { $0.isCursorScreen }) ?? screenCaptures[0]
        }
        return DrawingCoordinateMapper(
            screenshotWidthInPixels: CGFloat(targetScreenCapture.screenshotWidthInPixels),
            screenshotHeightInPixels: CGFloat(targetScreenCapture.screenshotHeightInPixels),
            displayFrame: targetScreenCapture.displayFrame
        )
    }

    // MARK: - Model Instructions

    /// Appended to system prompts so the model knows how to draw.
    static let modelDrawingInstructions: String = """
    drawing on the screen:
    you can draw on the user's screen to show them things. coordinates are pixels in the screenshot you were sent (top-left is 0,0). only draw when it helps the user find or understand something on screen; otherwise just talk.

    for a few quick marks, put tags inline right after the sentence they belong to:
    [HIGHLIGHT:x,y,w,h:label] marks an area with a translucent highlighter
    [CIRCLE:x,y,r:label] circles something
    [ARROW:x1,y1,x2,y2:label] draws an arrow from the first point to the second (the label sits at the tail)
    [POINT:x,y:label] flies the cursor to an element
    labels are optional, 1-3 words, no colons. if the target is not on the cursor's screen, add :screenN using the screen number from the image label (e.g. [CIRCLE:400,300,40:terminal:screen2]).

    for a step-by-step explanation, write one program in a ```draw block instead. it is plain javascript with these functions:
    say(text): starts a spoken line. every mark after it is drawn while that line is spoken. put all your speech for the drawing inside say().
    arrow(x1, y1, x2, y2, {label})
    circle(x, y, radius, {label})
    box(x, y, width, height, {label})
    underline(x1, x2, y)
    highlight(x, y, width, height)
    label(x, y, text)
    point(x, y, label): flies the cursor there
    check(x, y) and cross(x, y): a tick or an x
    number(x, y, n): a numbered step badge
    note(x, y, text): a small sticky note (x, y is its top-left corner)
    photo(x, y, width, height, query, caption): a polaroid-style picture of whatever the query finds online (x, y is the frame's top-left corner, caption is optional and sits under the picture). use it to show what something looks like next to what you explain
    screen(n): draw the following marks on screen n
    clear(): wipe what was drawn so far
    example:
    ```draw
    say("open the file menu up here");
    circle(32, 11, 18, {label: "File"});
    say("then choose export near the bottom");
    number(60, 240, 1);
    arrow(260, 300, 120, 245, {label: "Export"});
    ```
    keep it to a few lines and a handful of marks. there is no network or page access, only these functions. the drawing stays until the user clears it or the screen changes.
    """
}
