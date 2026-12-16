//
//  LessonNarrator.swift
//  leanring-buddy
//
//  Runs a lesson: it feeds page messages and user actions into the pure
//  `LessonNarrationPlan` and carries out the commands it returns (move the
//  scene, speak a line, download the next line, pause). It is also the model
//  the panel's chrome observes.
//
//  Hologram mode has no text box, so there is no subtitle: when the Mac is
//  muted the line goes to the notch through `onNarrationNotice`, and a lesson
//  that fails reports the same way and then `onLessonFailed`.
//
//  Photos: a lesson can map steps to image queries (`LessonImageManifest`).
//  `LessonStepImageTimeline` decides when to search and when to show; the
//  search and download are `imageProvider`. `stepImage` is the photo to float
//  beside the object right now (nil when none).
//
//  Part labels: each step's callouts (a director lesson's, or a live lesson's
//  `label` ops) are revealed in time with the voice: `LessonLabelTiming` finds
//  where the narration first names each part and turns that into seconds (real
//  audio duration when known), and the page shows the label then. They are
//  hidden again when the step ends.
//
//  Live lessons (L2): `isStreamingLesson` lessons grow while the model streams.
//  The model's text goes to the page (`appendLiveText`, held until the page is
//  ready); the page scans it, and reports each `say()` as a `liveBeat` message,
//  which becomes a step and tells the plan, so beat 1 is spoken as soon as it
//  arrives. `liveFinished` closes the stream; `finishLiveText` / `failLiveLesson`
//  end it from this side.
//
//  Speech, in order of preference:
//    1. ElevenLabs through the worker (`ElevenLabsTTSClient`), with the next
//       line prefetched so there is no gap between steps;
//    2. `AVSpeechSynthesizer` when ElevenLabs fails;
//    3. nothing, when the Mac's output is muted: the line stays up as a
//       notch text for `LessonMutedSpeechTiming`.
//
//  The scene moves `LessonNarrationPlan.sceneLeadSeconds` before each spoken
//  line starts: the plan emits the seek first and the narrator waits that long
//  before starting the audio.
//

import AppKit
import AVFoundation
import Combine
import Foundation

@MainActor
final class LessonNarrator: ObservableObject {
    @Published private(set) var lessonTitle: String
    @Published private(set) var steps: [LessonStep] = []
    /// The step the scene is on; nil until the first step begins.
    @Published private(set) var currentStepIndex: Int?
    /// The photo floating beside the object for the current step, or nil.
    @Published private(set) var stepImage: NSImage?
    /// True from the start until paused, finished or failed. Drives the play/pause button.
    @Published private(set) var isNarrating = false
    @Published private(set) var isPageReady = false
    @Published private(set) var isFinished = false

    /// Called with a line of text and how long it should stay up. Used for the
    /// narration when the Mac is muted, and for a failure message.
    var onNarrationNotice: ((String, TimeInterval) -> Void)?
    /// Called once when the page failed before it was ready; the panel closes.
    var onLessonFailed: (() -> Void)?

    private let introText: String?
    private let webViewController: LessonWebViewController
    private let textToSpeechClient: ElevenLabsTTSClient
    private let speechPrefetcher: LessonSpeechPrefetcher
    private let systemVoice = LessonSystemVoice()

    private let imageProvider: (String) async -> NSImage?
    private var stepImageTimeline: LessonStepImageTimeline
    private var loadedImagesByStepIndex: [Int: NSImage] = [:]

    private let isStreamingLesson: Bool
    private var narrationPlan: LessonNarrationPlan
    /// Live lessons: model text that arrived before the page was ready, handed over in order at `ready`.
    private var liveTextWaitingForPage: [String] = []
    /// Live lessons: the model finished before the page was ready; the page is told at `ready`.
    private var liveTextStreamEndedBeforePageReady = false
    private var speechTask: Task<Void, Never>?
    private var hasStarted = false
    private var hasClosed = false

    init(
        lessonTitle: String,
        introText: String?,
        webViewController: LessonWebViewController,
        textToSpeechClient: ElevenLabsTTSClient,
        imageManifest: LessonImageManifest = .empty,
        imageProvider: @escaping (String) async -> NSImage? = { _ in nil },
        isStreamingLesson: Bool = false
    ) {
        self.isStreamingLesson = isStreamingLesson
        self.narrationPlan = LessonNarrationPlan(isStreamingLesson: isStreamingLesson)
        self.imageProvider = imageProvider
        self.stepImageTimeline = LessonStepImageTimeline(manifest: imageManifest)
        self.lessonTitle = lessonTitle
        self.introText = introText
        self.webViewController = webViewController
        self.textToSpeechClient = textToSpeechClient
        // Two clips: the line playing and the one after it.
        self.speechPrefetcher = LessonSpeechPrefetcher(maximumClipCount: 2) { [textToSpeechClient] text in
            try await textToSpeechClient.fetchSpeechAudio(for: text)
        }
    }

    // MARK: - Lifecycle and user actions

    /// Starts narrating. The intro begins right away, while the page is still loading.
    func start() {
        guard !hasStarted, !hasClosed else { return }
        hasStarted = true
        isNarrating = true
        apply(narrationPlan.handle(.start(introText: introText)))
    }

    func pause() {
        apply(narrationPlan.handle(.userPaused))
    }

    func resume() {
        let commands = narrationPlan.handle(.userResumed)
        if !commands.isEmpty { isNarrating = true; isFinished = false }
        apply(commands)
    }

    func togglePlayPause() {
        if isNarrating { pause() } else { resume() }
    }

    func selectStep(_ stepIndex: Int) {
        let commands = narrationPlan.handle(.userSelectedStep(stepIndex))
        if !commands.isEmpty { isNarrating = true; isFinished = false }
        apply(commands)
    }

    /// Stops everything; the narrator is not reusable afterwards.
    func close() {
        guard !hasClosed else { return }
        hasClosed = true
        apply(narrationPlan.handle(.lessonClosed))
        speechPrefetcher.reset()
        isNarrating = false
        stepImage = nil
        loadedImagesByStepIndex.removeAll()
    }

    // MARK: - Messages from the page

    func handlePageMessage(_ pageMessage: LessonPageMessage) {
        guard !hasClosed else { return }
        switch pageMessage {
        case .ready(let reportedSteps, let reportedTitle):
            guard !isPageReady else { return }
            // A live lesson's steps are the beats appended so far, not the page's (empty) list.
            if !isStreamingLesson { steps = reportedSteps }
            if !reportedTitle.isEmpty && !isStreamingLesson { lessonTitle = reportedTitle }
            isPageReady = true
            for waitingText in liveTextWaitingForPage { webViewController.feedLiveText(waitingText) }
            liveTextWaitingForPage = []
            if liveTextStreamEndedBeforePageReady { webViewController.finishLiveText() }
            apply(narrationPlan.handle(.pageReady(steps: reportedSteps)))

        case .stepChanged(let reportedStepIndex):
            // The narrator's own seeks are echoed back by the page's poll; only
            // a different step means the user used the page's own controls.
            guard reportedStepIndex != currentStepIndex else { return }
            selectStep(reportedStepIndex)

        case .liveBeat(let beatIndex, let spokenText):
            appendLiveBeat(index: beatIndex, say: spokenText)

        case .livePhoto(let beatIndex, let query):
            // Search as soon as the page asks, so the photo is there when the beat is spoken.
            guard isStreamingLesson, steps.indices.contains(beatIndex) else { return }
            applyImageTimeline(.queryAvailable(stepIndex: beatIndex, query: query))

        case .pointerOverObject:
            // Only the panel manager uses this (it is intercepted before it gets here).
            break

        case .liveFinished:
            guard isStreamingLesson else { return }
            apply(narrationPlan.handle(.beatStreamEnded))

        case .error(let errorDescription):
            if isPageReady {
                // The lesson is already running; a script error is logged, not fatal.
                print("⚠️ Lesson page error: \(errorDescription)")
            } else {
                isNarrating = false
                apply(narrationPlan.handle(.pageFailed))
                // No text box near the object: the notch tells the user, and the panel closes.
                onNarrationNotice?("The lesson could not open. \(errorDescription)", 6)
                onLessonFailed?()
            }
        }
    }

    // MARK: - Live lessons

    /// The next piece of the model's program. It goes to the page (held until the page is ready).
    func appendLiveText(_ text: String) {
        guard isStreamingLesson, !hasClosed else { return }
        if isPageReady { webViewController.feedLiveText(text) } else { liveTextWaitingForPage.append(text) }
    }

    /// The model's text is complete. The page flushes its last statement, then reports `liveFinished`.
    func finishLiveText() {
        guard isStreamingLesson, !hasClosed else { return }
        if isPageReady { webViewController.finishLiveText() } else { liveTextStreamEndedBeforePageReady = true }
    }

    /// The page ran a `say()`: that is the next beat. Beats arrive in order; one that is not the next one is dropped.
    private func appendLiveBeat(index beatIndex: Int, say spokenText: String) {
        guard isStreamingLesson, !hasClosed, beatIndex == steps.count else { return }
        steps.append(LessonStep(index: beatIndex, title: "", narration: spokenText, callouts: []))
        apply(narrationPlan.handle(.beatsAppended([steps[beatIndex]])))
    }

    /// The model stream failed. Beats already received still play; with none, the lesson closes.
    func failLiveLesson(_ failureDescription: String) {
        guard isStreamingLesson, !hasClosed else { return }
        onNarrationNotice?("The lesson stopped. \(failureDescription)", 6)
        if steps.isEmpty {
            isNarrating = false
            apply(narrationPlan.handle(.pageFailed))
            onLessonFailed?()
        } else {
            finishLiveText()
        }
    }

    // MARK: - Carrying out plan commands

    private func apply(_ commands: [LessonNarrationCommand]) {
        for command in commands {
            switch command {
            case .speakIntro(let text, let token):
                startSpeaking(text, stepIndex: nil, token: token, sceneLeadSeconds: 0)

            case .seekStep(let stepIndex):
                currentStepIndex = stepIndex
                // The previous step's labels fade out as the scene moves on.
                webViewController.hideLabels()
                webViewController.seekStep(stepIndex)
                applyImageTimeline(.stepBegan(stepIndex))

            case .prefetch(let stepIndex):
                applyImageTimeline(.prefetchStep(stepIndex))
                // Muted: nothing will be spoken, so nothing is worth downloading.
                if steps.indices.contains(stepIndex), !SystemOutputMuteController.isDefaultOutputMuted() {
                    speechPrefetcher.prefetch(text: steps[stepIndex].narration)
                }

            case .speak(let text, let stepIndex, let token):
                startSpeaking(text, stepIndex: stepIndex, token: token, sceneLeadSeconds: LessonNarrationPlan.sceneLeadSeconds)

            case .stopSpeech:
                cancelSpeech()
                webViewController.hideLabels()
                applyImageTimeline(.speechStopped)

            case .pausePage:
                webViewController.pauseLessonPage()
                isNarrating = false

            case .finished:
                isNarrating = false
                isFinished = true
                webViewController.hideLabels()
                applyImageTimeline(.speechStopped)
            }
        }
    }

    // MARK: - Photos

    private func applyImageTimeline(_ input: LessonStepImageTimelineInput) {
        for command in stepImageTimeline.handle(input) {
            switch command {
            case .fetchImage(let query, let stepIndex):
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let loadedImage = await self.imageProvider(query)
                    guard !self.hasClosed else { return }
                    if let loadedImage {
                        self.loadedImagesByStepIndex[stepIndex] = loadedImage
                        self.applyImageTimeline(.imageReady(stepIndex: stepIndex))
                    } else {
                        self.applyImageTimeline(.imageFailed(stepIndex: stepIndex))
                    }
                }
            case .showImage(let stepIndex):
                stepImage = loadedImagesByStepIndex[stepIndex]
            case .hideImage:
                stepImage = nil
            }
        }
    }

    private enum SpeechOutcome {
        case finishedNaturally
        /// Cut off by something other than this narrator (another app feature stopped the audio).
        case interrupted
    }

    private func startSpeaking(_ text: String, stepIndex: Int?, token: Int, sceneLeadSeconds: TimeInterval) {
        speechTask?.cancel()
        speechTask = Task { @MainActor [weak self] in
            // Let the scene get a head start on the words.
            if sceneLeadSeconds > 0 {
                try? await Task.sleep(for: .seconds(sceneLeadSeconds))
            }
            guard let self, !Task.isCancelled else { return }

            let outcome = await self.speak(text, stepIndex: stepIndex)
            // Cancelled means this narrator moved on (skip, pause, close): the
            // plan already knows, so nothing more to report.
            guard !Task.isCancelled else { return }

            switch outcome {
            case .finishedNaturally:
                self.apply(self.narrationPlan.handle(.stepSpeechFinished(token: token)))
            case .interrupted:
                self.apply(self.narrationPlan.handle(.userPaused))
            }
        }
    }

    /// Schedules the step's part labels against the narration (see `LessonLabelTiming`).
    private func revealLabels(forStepIndex stepIndex: Int?, speechDurationSeconds: TimeInterval?) {
        guard let stepIndex, steps.indices.contains(stepIndex), !steps[stepIndex].callouts.isEmpty else { return }
        let callouts = steps[stepIndex].callouts
        let revealOffsets = LessonLabelTiming.labelRevealOffsets(
            narration: steps[stepIndex].narration,
            callouts: callouts,
            speechDurationSeconds: speechDurationSeconds
        )
        webViewController.revealLabels(zip(callouts, revealOffsets).map { (target: $0.target, offsetSeconds: $1) })
    }

    /// The playing time of an audio clip, or nil when it cannot be read (the labels then use 2.6 words per second).
    private static func audioDurationSeconds(of audioData: Data) -> TimeInterval? {
        guard let audioPlayer = try? AVAudioPlayer(data: audioData), audioPlayer.duration > 0 else { return nil }
        return audioPlayer.duration
    }

    private func speak(_ text: String, stepIndex: Int?) async -> SpeechOutcome {
        if SystemOutputMuteController.isDefaultOutputMuted() {
            // Speaking into a muted Mac would lose the line. There is no subtitle
            // strip in hologram mode, so the notch carries the text for as long
            // as saying it would take.
            let mutedDuration = LessonMutedSpeechTiming.durationSeconds(forText: text)
            revealLabels(forStepIndex: stepIndex, speechDurationSeconds: mutedDuration)
            onNarrationNotice?(text, mutedDuration)
            try? await Task.sleep(for: .seconds(mutedDuration))
            return .finishedNaturally
        }

        do {
            let audioData = try await speechPrefetcher.audio(forText: text)
            try Task.checkCancellation()
            revealLabels(forStepIndex: stepIndex, speechDurationSeconds: Self.audioDurationSeconds(of: audioData))
            let didPlayToEnd = try await textToSpeechClient.playAudioUntilFinished(audioData)
            return didPlayToEnd ? .finishedNaturally : .interrupted
        } catch {
            if Task.isCancelled { return .interrupted }
            print("⚠️ Lesson ElevenLabs voice failed, using the system voice: \(error)")
            revealLabels(forStepIndex: stepIndex, speechDurationSeconds: nil)
            let didPlayToEnd = await systemVoice.speak(text)
            return didPlayToEnd ? .finishedNaturally : .interrupted
        }
    }

    private func cancelSpeech() {
        // Cancel first so the stopped audio's completion is recognised as ours.
        speechTask?.cancel()
        speechTask = nil
        textToSpeechClient.stopPlayback()
        systemVoice.stop()
    }
}
