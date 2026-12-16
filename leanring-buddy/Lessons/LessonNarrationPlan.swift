//
//  LessonNarrationPlan.swift
//  leanring-buddy
//
//  Pure (Foundation-only) state machine behind the lesson narrator: inputs in,
//  commands out. It owns the order of a lesson, never any audio or web view.
//
//  The lesson opens with an `intro` phase: a short spoken line built from the
//  lesson's topic starts the instant the panel appears, while the web view is
//  still loading. When the page reports `ready` and the intro has finished,
//  the plan goes into step 0.
//
//  Each step is `seekStep(k)`, `prefetch(k + 1)`, then `speak(k)`. The seek is
//  emitted first on purpose: the narrator waits `sceneLeadSeconds` between
//  running the seek and starting the audio so the scene moves just ahead of
//  the words (the same 120 ms lead as `DrawingSpeechPacer`). The prefetch of
//  the next line rides along so it is already downloaded when this one ends.
//
//  Every spoken line carries a token. A `stepSpeechFinished` with any token
//  other than the current one (a line the user skipped or paused) is ignored.
//

import CoreGraphics
import Foundation

enum LessonNarrationInput: Equatable {
    /// Begin the lesson. `introText` is spoken immediately; nil skips the intro.
    case start(introText: String?)
    /// The page reported `ready` with its steps.
    case pageReady(steps: [LessonStep])
    /// The page reported an error or never became ready.
    case pageFailed
    /// The line carrying `token` finished playing (or its muted time passed).
    case stepSpeechFinished(token: Int)
    case userPaused
    case userResumed
    case userSelectedStep(Int)
    case lessonClosed
    /// Live lessons: more beats were parsed from the model's stream.
    case beatsAppended([LessonStep])
    /// Live lessons: the model's stream is complete; no more beats will come.
    case beatStreamEnded
}

enum LessonNarrationCommand: Equatable {
    /// Speak the opening line. No scene lead: there is nothing to seek yet.
    case speakIntro(text: String, token: Int)
    case seekStep(Int)
    /// Download (but do not play) the audio for this step's line.
    case prefetch(stepIndex: Int)
    case speak(text: String, stepIndex: Int, token: Int)
    case stopSpeech
    case pausePage
    case finished
}

struct LessonNarrationPlan {
    /// How far the scene moves ahead of the words.
    static let sceneLeadSeconds: TimeInterval = 0.12

    private enum Phase: Equatable {
        case notStarted
        case introSpeaking
        /// The intro is over (or skipped) and the page is not ready yet.
        case waitingForPage
        case playing(stepIndex: Int)
        /// Live lessons: the previous beat is done and beat `stepIndex` has not streamed in yet.
        case waitingForBeat(stepIndex: Int)
        /// `resumeStepIndex` is nil when the pause came before any step began.
        case paused(resumeStepIndex: Int?)
        case finished
        case closed
    }

    private var phase: Phase = .notStarted
    private var steps: [LessonStep]?
    private var nextToken = 1
    private var currentToken: Int?

    /// Live lessons grow their steps while the model streams. Beats that arrive
    /// before the page is ready are held here, and become `steps` at `pageReady`.
    private let isStreamingLesson: Bool
    private var heldBeatsBeforePageReady: [LessonStep] = []
    private var hasBeatStreamEnded = false

    init(isStreamingLesson: Bool = false) {
        self.isStreamingLesson = isStreamingLesson
    }

    /// "Let's look at how <topic> works." or nil for a blank topic.
    static func introSentence(forTopic topic: String) -> String? {
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTopic.isEmpty else { return nil }
        return "Let's look at how \(trimmedTopic) works."
    }

    /// The intro for a live (model-authored) lesson, whose topic is free text:
    /// "how a fridge works" is used as it is, anything else gets the L1 wording.
    static func introSentence(forLiveTopic topic: String) -> String? {
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTopic.isEmpty else { return nil }
        if trimmedTopic.lowercased().hasPrefix("how ") { return "Let's look at \(trimmedTopic.lowercased())." }
        return introSentence(forTopic: trimmedTopic)
    }

    mutating func handle(_ input: LessonNarrationInput) -> [LessonNarrationCommand] {
        if phase == .closed { return [] }

        switch input {
        case .start(let introText):
            guard phase == .notStarted else { return [] }
            let trimmedIntroText = introText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmedIntroText.isEmpty else {
                phase = .waitingForPage
                return []
            }
            phase = .introSpeaking
            return [.speakIntro(text: trimmedIntroText, token: issueToken())]

        case .pageReady(let reportedSteps):
            guard steps == nil else { return [] }
            if isStreamingLesson {
                // A live page starts empty; its beats come from the model's stream.
                steps = heldBeatsBeforePageReady
                heldBeatsBeforePageReady = []
                switch phase {
                case .introSpeaking:
                    return steps?.isEmpty == false ? [.prefetch(stepIndex: 0)] : []
                case .waitingForPage:
                    return beginStep(0)
                default:
                    return []
                }
            }
            guard !reportedSteps.isEmpty else { return handle(.pageFailed) }
            steps = reportedSteps
            switch phase {
            case .introSpeaking:
                // Let the intro finish; have step 0's audio ready for when it does.
                return [.prefetch(stepIndex: 0)]
            case .waitingForPage:
                return beginStep(0)
            default:
                return []
            }

        case .pageFailed:
            phase = .finished
            currentToken = nil
            return [.stopSpeech, .finished]

        case .stepSpeechFinished(let finishedToken):
            guard finishedToken == currentToken else { return [] }
            switch phase {
            case .introSpeaking:
                currentToken = nil
                if steps != nil { return beginStep(0) }
                phase = .waitingForPage
                return []
            case .playing(let stepIndex):
                if let steps, stepIndex + 1 < steps.count {
                    return beginStep(stepIndex + 1)
                }
                currentToken = nil
                if isStreamingLesson && !hasBeatStreamEnded {
                    // The model has not sent the next beat yet. Stop (this clears
                    // the step's labels and photo) and play it the moment it arrives.
                    phase = .waitingForBeat(stepIndex: stepIndex + 1)
                    return [.stopSpeech]
                }
                phase = .finished
                return [.finished]
            default:
                return []
            }

        case .beatsAppended(let appendedBeats):
            guard isStreamingLesson, !hasBeatStreamEnded, !appendedBeats.isEmpty else { return [] }
            guard var knownSteps = steps else {
                heldBeatsBeforePageReady.append(contentsOf: appendedBeats)
                return []
            }
            let beatCountBefore = knownSteps.count
            knownSteps.append(contentsOf: appendedBeats)
            steps = knownSteps
            switch phase {
            case .introSpeaking:
                return beatCountBefore == 0 ? [.prefetch(stepIndex: 0)] : []
            case .playing(let playingStepIndex):
                // Only the beat right after the one speaking is worth downloading early.
                let nextStepIndex = playingStepIndex + 1
                return beatCountBefore <= nextStepIndex && nextStepIndex < knownSteps.count
                    ? [.prefetch(stepIndex: nextStepIndex)] : []
            case .waitingForBeat(let waitingStepIndex):
                return beginStep(waitingStepIndex)
            default:
                return []
            }

        case .beatStreamEnded:
            guard isStreamingLesson, !hasBeatStreamEnded else { return [] }
            hasBeatStreamEnded = true
            if case .waitingForBeat = phase {
                phase = .finished
                return [.finished]
            }
            return []

        case .userPaused:
            switch phase {
            case .introSpeaking, .waitingForPage:
                phase = .paused(resumeStepIndex: nil)
            case .playing(let stepIndex), .waitingForBeat(let stepIndex):
                phase = .paused(resumeStepIndex: stepIndex)
            default:
                return []
            }
            currentToken = nil
            return [.stopSpeech, .pausePage]

        case .userResumed:
            switch phase {
            case .paused(let resumeStepIndex):
                if let resumeStepIndex { return beginStep(resumeStepIndex) }
                if steps != nil { return beginStep(0) }
                phase = .waitingForPage
                return []
            case .finished:
                guard steps != nil else { return [] }
                return beginStep(0)
            default:
                return []
            }

        case .userSelectedStep(let selectedStepIndex):
            guard let steps, steps.indices.contains(selectedStepIndex) else { return [] }
            return [.stopSpeech] + beginStep(selectedStepIndex)

        case .lessonClosed:
            phase = .closed
            currentToken = nil
            return [.stopSpeech]
        }
    }

    private mutating func beginStep(_ stepIndex: Int) -> [LessonNarrationCommand] {
        guard let steps else { return [] }
        if isStreamingLesson && stepIndex >= steps.count {
            if hasBeatStreamEnded {
                phase = .finished
                currentToken = nil
                return [.finished]
            }
            phase = .waitingForBeat(stepIndex: stepIndex)
            return []
        }
        phase = .playing(stepIndex: stepIndex)
        var commands: [LessonNarrationCommand] = [.seekStep(stepIndex)]
        if stepIndex + 1 < steps.count {
            commands.append(.prefetch(stepIndex: stepIndex + 1))
        }
        commands.append(.speak(text: steps[stepIndex].narration, stepIndex: stepIndex, token: issueToken()))
        return commands
    }

    private mutating func issueToken() -> Int {
        let issuedToken = nextToken
        nextToken += 1
        currentToken = issuedToken
        return issuedToken
    }
}

/// How long a line counts as "spoken" when the Mac's output is muted: the
/// subtitle stays up for the time it would take to say it. Uses the same
/// 2.6 words per second as `DrawingSpeechPacer`, with a floor so a very short
/// line is still readable.
enum LessonMutedSpeechTiming {
    static let minimumSeconds: TimeInterval = 2.5
    static let wordsPerSecond: Double = 2.6

    static func wordCount(in text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    static func durationSeconds(forText text: String) -> TimeInterval {
        max(minimumSeconds, Double(wordCount(in: text)) / wordsPerSecond)
    }
}

/// When, within a step's narration, each part label should appear so it is
/// revealed as the voice says the part. Pure.
enum LessonLabelTiming {
    private static let fillerWords: Set<String> = ["the", "a", "an", "of", "and", "or", "to", "in", "on", "at", "is", "it"]

    /// One offset in seconds per callout, in callout order. Finds the first
    /// place the narration names the part, trying in order: the whole label,
    /// the part key (`high_pressure_compressor`), then the label's last word,
    /// then the key's last word. The word position becomes seconds using the
    /// real audio duration when known (position / total words * duration),
    /// else 2.6 words per second. A callout that is never mentioned is
    /// revealed at the start of the step (0).
    static func labelRevealOffsets(
        narration: String,
        callouts: [LessonCallout],
        speechDurationSeconds: TimeInterval?
    ) -> [TimeInterval] {
        let narrationWords = normalizedWords(in: narration)
        guard !narrationWords.isEmpty else { return callouts.map { _ in 0 } }

        return callouts.map { callout in
            guard let firstMentionWordIndex = firstMentionWordIndex(of: callout, in: narrationWords) else { return 0 }
            if let speechDurationSeconds, speechDurationSeconds > 0 {
                return Double(firstMentionWordIndex) / Double(narrationWords.count) * speechDurationSeconds
            }
            return Double(firstMentionWordIndex) / LessonMutedSpeechTiming.wordsPerSecond
        }
    }

    private static func firstMentionWordIndex(of callout: LessonCallout, in narrationWords: [String]) -> Int? {
        let labelWords = normalizedWords(in: callout.label)
        let keyWords = normalizedWords(in: callout.target)
        let significantLabelWords = labelWords.filter { !fillerWords.contains($0) }
        let significantKeyWords = keyWords.filter { !fillerWords.contains($0) }

        if !significantLabelWords.isEmpty, let phraseIndex = indexOfPhrase(labelWords, in: narrationWords) { return phraseIndex }
        if !significantKeyWords.isEmpty, let phraseIndex = indexOfPhrase(keyWords, in: narrationWords) { return phraseIndex }
        for lastWord in [significantLabelWords.last, significantKeyWords.last] {
            if let lastWord, let wordIndex = narrationWords.firstIndex(of: lastWord) { return wordIndex }
        }
        return nil
    }

    private static func indexOfPhrase(_ phraseWords: [String], in narrationWords: [String]) -> Int? {
        guard !phraseWords.isEmpty, phraseWords.count <= narrationWords.count else { return nil }
        for startIndex in 0...(narrationWords.count - phraseWords.count)
        where Array(narrationWords[startIndex..<(startIndex + phraseWords.count)]) == phraseWords {
            return startIndex
        }
        return nil
    }

    /// Lowercase words, splitting on anything that is not a letter or digit
    /// (apostrophes are dropped), with a plural "s" removed so "blades"
    /// matches "blade".
    static func normalizedWords(in text: String) -> [String] {
        var words: [String] = []
        var currentWord = ""
        for character in text.lowercased() {
            if character.isLetter || character.isNumber {
                currentWord.append(character)
            } else if character == "'" || character == "\u{2019}" {
                continue
            } else if !currentWord.isEmpty {
                words.append(currentWord)
                currentWord = ""
            }
        }
        if !currentWord.isEmpty { words.append(currentWord) }
        return words.map { word in
            word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
        }
    }
}

/// What a pointer drag on the lesson hologram does. Pure so the mapping is tested.
enum LessonPointerGesture {
    enum Button: Equatable { case left, right }
    enum Action: Equatable {
        /// Left-drag on the object: orbit it inside the panel (the page's controls).
        case rotateObject
        /// Right-drag: pan the object inside the panel (the page's controls).
        case panObject
        /// A left-drag on empty transparent space or on the grab bar, or Option + left-drag anywhere: move the whole panel.
        case moveWindow
    }

    /// `isOverObject` is the page's last report of whether a solid part is under the pointer (cached, because the
    /// press must be decided before the page sees it). Right-drag always pans; a left-drag moves the panel unless
    /// it starts on the object.
    static func action(forButton button: Button, optionKeyHeld: Bool, isOverMoveHandle: Bool, isOverObject: Bool) -> Action {
        switch button {
        case .right:
            return .panObject
        case .left:
            return (optionKeyHeld || isOverMoveHandle || !isOverObject) ? .moveWindow : .rotateObject
        }
    }

    /// Only moving the panel is done by the app (`performDrag`); the rest goes to the page.
    static func shouldHandleNatively(_ action: Action) -> Bool {
        action == .moveWindow
    }

    /// Whether a mouse-down lands on the hover move handle. The handle is found
    /// by its frame in the window (both in window coordinates) rather than by
    /// AppKit hit testing: SwiftUI's hosting view hit-tests on its own, so an
    /// AppKit view under the handle never reliably gets the press. A hidden
    /// handle (pointer away from the lesson) cannot be grabbed.
    static func isPointOverMoveHandle(_ pointInWindow: CGPoint, moveHandleFrameInWindow: CGRect?, isMoveHandleVisible: Bool) -> Bool {
        guard isMoveHandleVisible, let moveHandleFrameInWindow else { return false }
        return moveHandleFrameInWindow.contains(pointInWindow)
    }
}

/// Where the pointer is over the lesson panel, as the page reports it: on a solid part, in the empty space around
/// it (a drag there moves the panel), or well outside it (click-through).
enum LessonPointerZone: Equatable {
    case object, near, outside

    /// The page's answer to `__live.pointerZone`. Older pages (the sample lessons) answer `isObjectAt` with a plain
    /// true or false, or not at all. Anything unclear counts as the object: a wrong guess must never turn an
    /// orbit drag into a panel move.
    init(pageResult: Any?) {
        switch pageResult {
        case let zoneName as String where zoneName == "near": self = .near
        case let zoneName as String where zoneName == "outside": self = .outside
        case let hasObject as Bool: self = hasObject ? .object : .outside
        default: self = .object
        }
    }
}

/// Keeps a panel the user moved reachable. Pure so the clamp is tested.
enum LessonPanelPlacement {
    /// `proposedFrame` moved by the smallest amount that leaves at least `minimumVisibleLength` points of it (in each
    /// direction) on one of the displays' visible areas. A frame that already shows that much, on any display or
    /// across two, is returned unchanged, so moving to another display is free. A panel smaller than the minimum
    /// must be fully visible.
    static func clampedFrame(_ proposedFrame: CGRect, visibleScreenFrames: [CGRect], minimumVisibleLength: CGFloat) -> CGRect {
        guard !visibleScreenFrames.isEmpty else { return proposedFrame }
        let requiredWidth = min(minimumVisibleLength, proposedFrame.width)
        let requiredHeight = min(minimumVisibleLength, proposedFrame.height)
        let isShownEnough = visibleScreenFrames.contains { screenFrame in
            let overlap = screenFrame.intersection(proposedFrame)
            return !overlap.isNull && overlap.width >= requiredWidth && overlap.height >= requiredHeight
        }
        if isShownEnough { return proposedFrame }

        let proposedCenter = CGPoint(x: proposedFrame.midX, y: proposedFrame.midY)
        let nearestScreenFrame = visibleScreenFrames.min { firstScreen, secondScreen in
            hypot(firstScreen.midX - proposedCenter.x, firstScreen.midY - proposedCenter.y)
                < hypot(secondScreen.midX - proposedCenter.x, secondScreen.midY - proposedCenter.y)
        } ?? visibleScreenFrames[0]

        var clampedFrame = proposedFrame
        clampedFrame.origin.x = min(max(proposedFrame.origin.x, nearestScreenFrame.minX - proposedFrame.width + requiredWidth),
                                    nearestScreenFrame.maxX - requiredWidth)
        clampedFrame.origin.y = min(max(proposedFrame.origin.y, nearestScreenFrame.minY - proposedFrame.height + requiredHeight),
                                    nearestScreenFrame.maxY - requiredHeight)
        return clampedFrame
    }
}
