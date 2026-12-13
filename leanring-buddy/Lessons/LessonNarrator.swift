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

    private var narrationPlan = LessonNarrationPlan()
    private var speechTask: Task<Void, Never>?
    private var hasStarted = false
    private var hasClosed = false

    init(
        lessonTitle: String,
        introText: String?,
        webViewController: LessonWebViewController,
        textToSpeechClient: ElevenLabsTTSClient,
        imageManifest: LessonImageManifest = .empty,
        imageProvider: @escaping (String) async -> NSImage? = { _ in nil }
    ) {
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
            steps = reportedSteps
            if !reportedTitle.isEmpty { lessonTitle = reportedTitle }
            isPageReady = true
            apply(narrationPlan.handle(.pageReady(steps: reportedSteps)))

        case .stepChanged(let reportedStepIndex):
            // The narrator's own seeks are echoed back by the page's poll; only
            // a different step means the user used the page's own controls.
            guard reportedStepIndex != currentStepIndex else { return }
            selectStep(reportedStepIndex)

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

    // MARK: - Carrying out plan commands

    private func apply(_ commands: [LessonNarrationCommand]) {
        for command in commands {
            switch command {
            case .speakIntro(let text, let token):
                startSpeaking(text, token: token, sceneLeadSeconds: 0)

            case .seekStep(let stepIndex):
                currentStepIndex = stepIndex
                webViewController.seekStep(stepIndex)
                applyImageTimeline(.stepBegan(stepIndex))

            case .prefetch(let stepIndex):
                applyImageTimeline(.prefetchStep(stepIndex))
                // Muted: nothing will be spoken, so nothing is worth downloading.
                if steps.indices.contains(stepIndex), !SystemOutputMuteController.isDefaultOutputMuted() {
                    speechPrefetcher.prefetch(text: steps[stepIndex].narration)
                }

            case .speak(let text, _, let token):
                startSpeaking(text, token: token, sceneLeadSeconds: LessonNarrationPlan.sceneLeadSeconds)

            case .stopSpeech:
                cancelSpeech()
                applyImageTimeline(.speechStopped)

            case .pausePage:
                webViewController.pauseLessonPage()
                isNarrating = false

            case .finished:
                isNarrating = false
                isFinished = true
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

    private func startSpeaking(_ text: String, token: Int, sceneLeadSeconds: TimeInterval) {
        speechTask?.cancel()
        speechTask = Task { @MainActor [weak self] in
            // Let the scene get a head start on the words.
            if sceneLeadSeconds > 0 {
                try? await Task.sleep(for: .seconds(sceneLeadSeconds))
            }
            guard let self, !Task.isCancelled else { return }

            let outcome = await self.speak(text)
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

    private func speak(_ text: String) async -> SpeechOutcome {
        if SystemOutputMuteController.isDefaultOutputMuted() {
            // Speaking into a muted Mac would lose the line. There is no subtitle
            // strip in hologram mode, so the notch carries the text for as long
            // as saying it would take.
            let mutedDuration = LessonMutedSpeechTiming.durationSeconds(forText: text)
            onNarrationNotice?(text, mutedDuration)
            try? await Task.sleep(for: .seconds(mutedDuration))
            return .finishedNaturally
        }

        do {
            let audioData = try await speechPrefetcher.audio(forText: text)
            try Task.checkCancellation()
            let didPlayToEnd = try await textToSpeechClient.playAudioUntilFinished(audioData)
            return didPlayToEnd ? .finishedNaturally : .interrupted
        } catch {
            if Task.isCancelled { return .interrupted }
            print("⚠️ Lesson ElevenLabs voice failed, using the system voice: \(error)")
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
