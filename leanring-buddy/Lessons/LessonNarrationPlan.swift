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
        /// `resumeStepIndex` is nil when the pause came before any step began.
        case paused(resumeStepIndex: Int?)
        case finished
        case closed
    }

    private var phase: Phase = .notStarted
    private var steps: [LessonStep]?
    private var nextToken = 1
    private var currentToken: Int?

    /// "Let's look at how <topic> works." or nil for a blank topic.
    static func introSentence(forTopic topic: String) -> String? {
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTopic.isEmpty else { return nil }
        return "Let's look at how \(trimmedTopic) works."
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
                phase = .finished
                currentToken = nil
                return [.finished]
            default:
                return []
            }

        case .userPaused:
            switch phase {
            case .introSpeaking, .waitingForPage:
                phase = .paused(resumeStepIndex: nil)
            case .playing(let stepIndex):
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
