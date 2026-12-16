// Standalone logic tests for Live Lessons (L1): the lesson contract, the
// narration plan, the navigation policy, muted timing, the sample catalog
// and the speech prefetcher. Compiled with the app files in sources.txt
// (see ../run.sh).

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

// MARK: - Helpers

func makeSteps(_ stepCount: Int) -> [LessonStep] {
    (0..<stepCount).map { stepIndex in
        LessonStep(index: stepIndex, title: "Title \(stepIndex)", narration: "Narration \(stepIndex).")
    }
}

/// Starts a plan with an intro and returns the plan plus the intro's token.
func makeStartedPlan(introText: String? = "Let's look at how a jet engine works.") -> (plan: LessonNarrationPlan, startCommands: [LessonNarrationCommand]) {
    var plan = LessonNarrationPlan()
    let startCommands = plan.handle(.start(introText: introText))
    return (plan, startCommands)
}

func speakToken(in commands: [LessonNarrationCommand]) -> Int? {
    for command in commands {
        if case .speak(_, _, let token) = command { return token }
        if case .speakIntro(_, let token) = command { return token }
    }
    return nil
}

func spokenStepIndexes(in commands: [LessonNarrationCommand]) -> [Int] {
    commands.compactMap { command in
        if case .speak(_, let stepIndex, _) = command { return stepIndex }
        return nil
    }
}

func seekIndexes(in commands: [LessonNarrationCommand]) -> [Int] {
    commands.compactMap { command in
        if case .seekStep(let stepIndex) = command { return stepIndex }
        return nil
    }
}

func prefetchIndexes(in commands: [LessonNarrationCommand]) -> [Int] {
    commands.compactMap { command in
        if case .prefetch(let stepIndex) = command { return stepIndex }
        return nil
    }
}

// MARK: - Contract

print("== contract")
do {
    let rawSteps: [[String: Any]] = [
        ["step": 0, "title": "Intake", "narration": "Air comes in.",
         "narrationByVariant": ["afterburner": "Air comes in fast."]],
        ["step": 1, "title": "Burn", "narration": "Fuel burns."],
        ["title": "No number", "narration": ""],
    ]
    let defaultVariantSteps = LessonStep.decodeSteps(fromJSONArray: rawSteps, currentVariant: nil)
    check(defaultVariantSteps.count == 3, "decodes every step")
    check(defaultVariantSteps[0].narration == "Air comes in.", "no variant uses the plain narration")
    let variantSteps = LessonStep.decodeSteps(fromJSONArray: rawSteps, currentVariant: "afterburner")
    check(variantSteps[0].narration == "Air comes in fast.", "current variant narration wins")
    check(variantSteps[1].narration == "Fuel burns.", "variant without an entry falls back to narration")
    let unknownVariantSteps = LessonStep.decodeSteps(fromJSONArray: rawSteps, currentVariant: "missing")
    check(unknownVariantSteps[0].narration == "Air comes in.", "unknown variant falls back to narration")
    check(defaultVariantSteps[2].narration == "No number", "blank narration falls back to the title")
    check(defaultVariantSteps[2].index == 2, "missing step number falls back to the array position")
    check(defaultVariantSteps.map(\.index) == [0, 1, 2], "indexes are in order")
    check(LessonStep.decodeSteps(fromJSONArray: [["bogus": 1]], currentVariant: nil).count == 1, "a step with no fields still decodes")

    let readyMessage = LessonPageMessage.parse(body: [
        "type": "ready", "title": "How a Jet Engine Works", "variant": "afterburner", "steps": rawSteps,
    ])
    if case .ready(let steps, let title)? = readyMessage {
        check(steps.count == 3 && title == "How a Jet Engine Works", "ready message carries steps and title")
        check(steps[0].narration == "Air comes in fast.", "ready message honours the reported variant")
    } else {
        check(false, "ready message parses")
    }
    if case .stepChanged(let stepIndex)? = LessonPageMessage.parse(body: ["type": "stepChanged", "index": 4]) {
        check(stepIndex == 4, "stepChanged message carries the index")
    } else {
        check(false, "stepChanged message parses")
    }
    if case .error(let message)? = LessonPageMessage.parse(body: ["type": "error", "message": "boom"]) {
        check(message == "boom", "error message carries the text")
    } else {
        check(false, "error message parses")
    }
    if case .liveBeat(let beatIndex, let spokenText)? = LessonPageMessage.parse(body: ["type": "liveBeat", "index": 2, "say": "The pump pushes the fluid."]) {
        check(beatIndex == 2 && spokenText == "The pump pushes the fluid.", "liveBeat message carries the beat index and the spoken text")
    } else {
        check(false, "liveBeat message parses")
    }
    check(LessonPageMessage.parse(body: ["type": "liveBeat", "index": 0, "say": "   "]) == nil, "liveBeat with blank text is dropped")
    check(LessonPageMessage.parse(body: ["type": "liveBeat", "say": "x"]) == nil, "liveBeat without an index is dropped")
    check(LessonPageMessage.parse(body: ["type": "liveBeat", "index": -1, "say": "x"]) == nil, "liveBeat with a negative index is dropped")
    if case .livePhoto(let beatIndex, let query)? = LessonPageMessage.parse(body: ["type": "livePhoto", "beatIndex": 1, "query": "refrigerator compressor"]) {
        check(beatIndex == 1 && query == "refrigerator compressor", "livePhoto message carries the beat and the search words")
    } else {
        check(false, "livePhoto message parses")
    }
    check(LessonPageMessage.parse(body: ["type": "livePhoto", "beatIndex": 1, "query": ""]) == nil, "livePhoto with an empty query is dropped")
    if case .liveFinished? = LessonPageMessage.parse(body: ["type": "liveFinished", "beats": 5]) {
        check(true, "liveFinished message parses")
    } else {
        check(false, "liveFinished message parses")
    }
    check(LessonPageMessage.parse(body: ["type": "launchMissiles"]) == nil, "unknown message type is dropped")
    check(LessonPageMessage.parse(body: "not a dictionary") == nil, "non-dictionary body is dropped")
    check(LessonPageMessage.parse(body: ["type": "stepChanged"]) == nil, "stepChanged without an index is dropped")
    check(LessonPageMessage.parse(body: ["type": "ready", "title": "x"]) == nil, "ready without steps is dropped")
}

// MARK: - Narration plan: intro, order, prefetch, lead

print("== narration plan")
do {
    let (_, startCommands) = makeStartedPlan()
    check(startCommands.count == 1, "start emits exactly one command")
    if case .speakIntro(let text, _)? = startCommands.first {
        check(text == "Let's look at how a jet engine works.", "start speaks the intro right away")
    } else {
        check(false, "start emits speakIntro")
    }
}
do {
    var plan = LessonNarrationPlan()
    let startCommands = plan.handle(.start(introText: nil))
    check(startCommands.isEmpty, "start without an intro emits nothing until the page is ready")
    let readyCommands = plan.handle(.pageReady(steps: makeSteps(3)))
    check(seekIndexes(in: readyCommands) == [0] && spokenStepIndexes(in: readyCommands) == [0], "no intro: ready goes straight into step 0")
}
do {
    // Intro still speaking when the page becomes ready: finish the intro, then step 0.
    var (plan, startCommands) = makeStartedPlan()
    let introToken = speakToken(in: startCommands)!
    let readyCommands = plan.handle(.pageReady(steps: makeSteps(3)))
    check(spokenStepIndexes(in: readyCommands).isEmpty && seekIndexes(in: readyCommands).isEmpty, "ready during the intro does not interrupt it")
    check(prefetchIndexes(in: readyCommands) == [0], "ready during the intro prefetches step 0")
    let afterIntro = plan.handle(.stepSpeechFinished(token: introToken))
    check(seekIndexes(in: afterIntro) == [0] && spokenStepIndexes(in: afterIntro) == [0], "intro finished with the page ready goes into step 0")
}
do {
    // Intro finishes before the page is ready: wait, then go.
    var (plan, startCommands) = makeStartedPlan()
    let introToken = speakToken(in: startCommands)!
    let afterIntro = plan.handle(.stepSpeechFinished(token: introToken))
    check(afterIntro.isEmpty, "intro finished before ready waits for the page")
    let readyCommands = plan.handle(.pageReady(steps: makeSteps(3)))
    check(seekIndexes(in: readyCommands) == [0] && spokenStepIndexes(in: readyCommands) == [0], "ready after the intro goes into step 0")
}
do {
    // seekStep comes before speak so the scene leads the words, and prefetch(k+1) rides along.
    var (plan, startCommands) = makeStartedPlan()
    var token = speakToken(in: startCommands)!
    _ = plan.handle(.pageReady(steps: makeSteps(3)))
    var commands = plan.handle(.stepSpeechFinished(token: token))
    check(commands == [
        .seekStep(0),
        .prefetch(stepIndex: 1),
        .speak(text: "Narration 0.", stepIndex: 0, token: speakToken(in: commands)!),
    ], "step 0: seek first, prefetch k+1, then speak")
    token = speakToken(in: commands)!

    commands = plan.handle(.stepSpeechFinished(token: token))
    check(seekIndexes(in: commands) == [1] && spokenStepIndexes(in: commands) == [1], "steps play in order")
    check(prefetchIndexes(in: commands) == [2], "prefetches the next step while one speaks")
    check(commands.first == .seekStep(1), "seek is the first command of a step")
    token = speakToken(in: commands)!

    commands = plan.handle(.stepSpeechFinished(token: token))
    check(seekIndexes(in: commands) == [2] && spokenStepIndexes(in: commands) == [2], "last step is spoken")
    check(prefetchIndexes(in: commands).isEmpty, "no prefetch after the last step")
    token = speakToken(in: commands)!

    commands = plan.handle(.stepSpeechFinished(token: token))
    check(commands == [.finished], "finishing the last step emits finished")
    check(plan.handle(.stepSpeechFinished(token: token)).isEmpty, "a repeated finish after the end is ignored")
}
do {
    check(LessonNarrationPlan.sceneLeadSeconds == 0.12, "scene leads the words by 120 ms")
}
do {
    // Late finish from an older step is ignored.
    var plan = LessonNarrationPlan()
    _ = plan.handle(.start(introText: nil))
    let firstCommands = plan.handle(.pageReady(steps: makeSteps(4)))
    let firstToken = speakToken(in: firstCommands)!
    let selectedCommands = plan.handle(.userSelectedStep(2))
    let selectedToken = speakToken(in: selectedCommands)!
    check(selectedToken != firstToken, "each spoken line gets its own token")
    check(plan.handle(.stepSpeechFinished(token: firstToken)).isEmpty, "late finish from an older step is ignored")
    let advanceCommands = plan.handle(.stepSpeechFinished(token: selectedToken))
    check(seekIndexes(in: advanceCommands) == [3], "the current token still advances")
}
do {
    // Pause and resume.
    var plan = LessonNarrationPlan()
    _ = plan.handle(.start(introText: nil))
    let firstCommands = plan.handle(.pageReady(steps: makeSteps(4)))
    var token = speakToken(in: firstCommands)!
    token = speakToken(in: plan.handle(.stepSpeechFinished(token: token)))!   // now on step 1
    let pauseCommands = plan.handle(.userPaused)
    check(pauseCommands == [.stopSpeech, .pausePage], "pause stops speech and pauses the page")
    check(plan.handle(.stepSpeechFinished(token: token)).isEmpty, "a finish that arrives while paused is ignored")
    check(plan.handle(.userPaused).isEmpty, "pausing twice does nothing")
    let resumeCommands = plan.handle(.userResumed)
    check(seekIndexes(in: resumeCommands) == [1] && spokenStepIndexes(in: resumeCommands) == [1], "resume replays the paused step")
    check(speakToken(in: resumeCommands)! != token, "resume uses a fresh token")
    check(plan.handle(.userResumed).isEmpty, "resuming while playing does nothing")
}
do {
    // Pause during the intro, before the page is ready.
    var (plan, startCommands) = makeStartedPlan()
    let introToken = speakToken(in: startCommands)!
    check(plan.handle(.userPaused) == [.stopSpeech, .pausePage], "pause during the intro stops the intro")
    check(plan.handle(.stepSpeechFinished(token: introToken)).isEmpty, "the stopped intro's finish is ignored")
    check(plan.handle(.pageReady(steps: makeSteps(2))).isEmpty, "ready while paused does nothing")
    let resumeCommands = plan.handle(.userResumed)
    check(seekIndexes(in: resumeCommands) == [0] && spokenStepIndexes(in: resumeCommands) == [0], "resume after an intro pause starts step 0, not the intro")
}
do {
    // Select a step: stops what is speaking and starts the chosen step, even when paused or finished.
    var plan = LessonNarrationPlan()
    _ = plan.handle(.start(introText: nil))
    _ = plan.handle(.pageReady(steps: makeSteps(4)))
    let selectCommands = plan.handle(.userSelectedStep(2))
    check(selectCommands.first == .stopSpeech, "selecting a step stops the current line")
    check(seekIndexes(in: selectCommands) == [2] && spokenStepIndexes(in: selectCommands) == [2], "selecting a step seeks and speaks it")
    check(prefetchIndexes(in: selectCommands) == [3], "selecting a step prefetches the one after")
    _ = plan.handle(.userPaused)
    let selectWhilePaused = plan.handle(.userSelectedStep(1))
    check(spokenStepIndexes(in: selectWhilePaused) == [1], "selecting a step while paused plays it")
    check(plan.handle(.userSelectedStep(9)).isEmpty, "selecting a step out of range is ignored")
    check(plan.handle(.userSelectedStep(-1)).isEmpty, "selecting a negative step is ignored")
    let lastSelectCommands = plan.handle(.userSelectedStep(3))
    check(prefetchIndexes(in: lastSelectCommands).isEmpty, "selecting the last step prefetches nothing")
    let finishToken = speakToken(in: lastSelectCommands)!
    _ = plan.handle(.stepSpeechFinished(token: finishToken))
    let selectAfterFinish = plan.handle(.userSelectedStep(0))
    check(spokenStepIndexes(in: selectAfterFinish) == [0], "selecting a step after the end plays it")
}
do {
    // Selecting before the page is ready does nothing.
    var (plan, _) = makeStartedPlan()
    check(plan.handle(.userSelectedStep(1)).isEmpty, "selecting a step before ready is ignored")
}
do {
    // Selecting a step during the intro cancels the intro.
    var (plan, startCommands) = makeStartedPlan()
    let introToken = speakToken(in: startCommands)!
    _ = plan.handle(.pageReady(steps: makeSteps(3)))
    let selectCommands = plan.handle(.userSelectedStep(1))
    check(selectCommands.first == .stopSpeech && spokenStepIndexes(in: selectCommands) == [1], "selecting during the intro replaces it")
    check(plan.handle(.stepSpeechFinished(token: introToken)).isEmpty, "the replaced intro's finish is ignored")
}
do {
    // Close and failure.
    var (plan, startCommands) = makeStartedPlan()
    let introToken = speakToken(in: startCommands)!
    check(plan.handle(.lessonClosed) == [.stopSpeech], "close stops speech")
    check(plan.handle(.stepSpeechFinished(token: introToken)).isEmpty, "nothing happens after close")
    check(plan.handle(.pageReady(steps: makeSteps(2))).isEmpty, "ready after close is ignored")
    check(plan.handle(.userResumed).isEmpty, "resume after close is ignored")
    check(plan.handle(.userSelectedStep(0)).isEmpty, "select after close is ignored")

    var failingPlan = LessonNarrationPlan()
    _ = failingPlan.handle(.start(introText: "Hello."))
    check(failingPlan.handle(.pageFailed) == [.stopSpeech, .finished], "a failed page stops the intro and finishes")
}
do {
    check(LessonNarrationPlan.introSentence(forTopic: "a jet engine") == "Let's look at how a jet engine works.", "intro sentence uses the topic")
    check(LessonNarrationPlan.introSentence(forTopic: "  ") == nil, "blank topic gives no intro")
}

// MARK: - Muted timing

print("== muted timing")
do {
    check(LessonMutedSpeechTiming.durationSeconds(forText: "") == 2.5, "empty text takes the 2.5 s floor")
    check(LessonMutedSpeechTiming.durationSeconds(forText: "Air comes in.") == 2.5, "short text takes the 2.5 s floor")
    let twentySixWords = Array(repeating: "word", count: 26).joined(separator: " ")
    check(abs(LessonMutedSpeechTiming.durationSeconds(forText: twentySixWords) - 10.0) < 0.0001, "26 words at 2.6 words per second is 10 s")
    let multiLineText = "one two\nthree\tfour   five"
    check(LessonMutedSpeechTiming.wordCount(in: multiLineText) == 5, "words split on any whitespace")
}

// MARK: - Navigation policy

print("== navigation policy")
do {
    let lessonFileURL = URL(fileURLWithPath: "/tmp/lessons/turbofan/lesson.html")
    func decision(_ urlString: String?, isUserClickedLink: Bool = false) -> LessonNavigationDecision {
        LessonNavigationPolicy.decision(for: urlString.flatMap { URL(string: $0) }, isUserClickedLink: isUserClickedLink, lessonFileURL: lessonFileURL)
    }
    check(LessonNavigationPolicy.decision(for: lessonFileURL, isUserClickedLink: false, lessonFileURL: lessonFileURL) == .allow, "allows the lesson file itself")
    check(decision("file:///tmp/lessons/turbofan/lesson.html#step-2") == .allow, "allows the lesson file with a fragment")
    check(decision("about:blank") == .allow, "allows about:blank")
    check(decision("file:///tmp/lessons/turbofan/other.html") == .cancel, "cancels a different file")
    check(decision("file:///etc/passwd") == .cancel, "cancels a file outside the lesson folder")
    check(decision("https://example.com/page", isUserClickedLink: true) == .openInDefaultBrowser, "user-clicked https link opens in the browser")
    check(decision("http://example.com/page", isUserClickedLink: true) == .openInDefaultBrowser, "user-clicked http link opens in the browser")
    check(decision("https://example.com/page", isUserClickedLink: false) == .cancel, "script-driven https load is cancelled")
    check(decision("javascript:alert(1)", isUserClickedLink: true) == .cancel, "javascript: link is cancelled")
    check(decision("mailto:a@b.c", isUserClickedLink: true) == .cancel, "mailto: link is cancelled")
    check(decision("data:text/html,hi", isUserClickedLink: false) == .cancel, "data: load is cancelled")
    check(decision("ftp://example.com/x", isUserClickedLink: true) == .cancel, "ftp link is cancelled")
    check(decision(nil) == .cancel, "missing URL is cancelled")
}

// MARK: - Sample catalog and deep links

print("== sample catalog")
do {
    check(LessonSampleCatalog.sample(forDeepLink: URL(string: "deskbuddy://lesson/sample/turbofan")!)?.slug == "turbofan", "turbofan deep link")
    check(LessonSampleCatalog.sample(forDeepLink: URL(string: "deskbuddy://lesson/sample/lru")!)?.slug == "lru", "lru deep link")
    check(LessonSampleCatalog.sample(forDeepLink: URL(string: "deskbuddy://lesson/sample/LRU/")!)?.slug == "lru", "deep link ignores case and a trailing slash")
    check(LessonSampleCatalog.sample(forDeepLink: URL(string: "deskbuddy://lesson/sample/nope")!) == nil, "unknown sample is rejected")
    check(LessonSampleCatalog.sample(forDeepLink: URL(string: "deskbuddy://settings/voice")!) == nil, "settings link is not a lesson link")
    check(LessonSampleCatalog.sample(forDeepLink: URL(string: "https://lesson/sample/lru")!) == nil, "wrong scheme is rejected")
    check(LessonSampleCatalog.sample(forDeepLink: URL(string: "deskbuddy://lesson/other/lru")!) == nil, "wrong kind is rejected")
    check(LessonSampleCatalog.samples.map(\.slug) == ["turbofan", "lru"], "two bundled samples")
    check(LessonSampleCatalog.samples.allSatisfy { $0.bundledFileName.hasSuffix("-studio") }, "bundled names match the vendored files")
    check(LessonSampleCatalog.samples[0].spokenTopic == "a jet engine", "turbofan topic reads naturally")
}

// MARK: - Speech prefetcher (cache of at most two clips, keyed by text)

print("== speech prefetcher")
do {
    var clipCache = LessonAudioClipCache(maximumClipCount: 2)
    clipCache.store(Data([1]), forText: "a")
    clipCache.store(Data([2]), forText: "b")
    check(clipCache.clip(forText: "a") == Data([1]) && clipCache.clip(forText: "b") == Data([2]), "stores two clips")
    clipCache.store(Data([3]), forText: "c")
    check(clipCache.clip(forText: "a") == nil, "the oldest clip is evicted at three")
    check(clipCache.clip(forText: "b") != nil && clipCache.clip(forText: "c") != nil, "the two newest remain")
    check(clipCache.count == 2, "never holds more than two")
    clipCache.store(Data([9]), forText: "b")
    clipCache.store(Data([4]), forText: "d")
    check(clipCache.clip(forText: "b") == Data([9]), "re-storing a text refreshes it")
    check(clipCache.clip(forText: "c") == nil, "the least recently stored clip is evicted")
    clipCache.removeAll()
    check(clipCache.count == 0, "removeAll empties the cache")
}

/// Spins the main run loop until `condition` holds or a timeout passes, so
/// MainActor tasks started from this top-level script can run.
func waitOnMainRunLoop(timeoutSeconds: TimeInterval = 3, until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while !condition() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

do {
    final class FetchCounter: @unchecked Sendable {
        var fetchedTexts: [String] = []
    }
    let fetchCounter = FetchCounter()
    let prefetcher = LessonSpeechPrefetcher(maximumClipCount: 2) { text in
        fetchCounter.fetchedTexts.append(text)
        try await Task.sleep(nanoseconds: 20_000_000)
        return Data(text.utf8)
    }

    var firstAudio: Data?
    var secondAudio: Data?
    var failureMessage: String?
    var isDone = false
    Task { @MainActor in
        prefetcher.prefetch(text: "one")
        prefetcher.prefetch(text: "one")   // already in flight: must not fetch twice
        do {
            firstAudio = try await prefetcher.audio(forText: "one")
            secondAudio = try await prefetcher.audio(forText: "one")   // now cached
        } catch {
            failureMessage = "\(error)"
        }
        isDone = true
    }
    waitOnMainRunLoop { isDone }
    check(failureMessage == nil, "prefetcher does not throw")
    check(firstAudio == Data("one".utf8), "audio(forText:) returns the prefetched clip")
    check(secondAudio == Data("one".utf8), "audio(forText:) returns the cached clip again")
    check(fetchCounter.fetchedTexts == ["one"], "one fetch for a text prefetched twice and read twice")

    var uncachedAudio: Data?
    var isUncachedDone = false
    Task { @MainActor in
        uncachedAudio = try? await prefetcher.audio(forText: "two")   // never prefetched: fetches on demand
        isUncachedDone = true
    }
    waitOnMainRunLoop { isUncachedDone }
    check(uncachedAudio == Data("two".utf8), "audio(forText:) fetches on demand when nothing was prefetched")

    struct DeliberateFailure: Error {}
    let failingPrefetcher = LessonSpeechPrefetcher(maximumClipCount: 2) { _ in throw DeliberateFailure() }
    var didThrow = false
    var isFailureDone = false
    Task { @MainActor in
        failingPrefetcher.prefetch(text: "x")
        do { _ = try await failingPrefetcher.audio(forText: "x") } catch { didThrow = true }
        isFailureDone = true
    }
    waitOnMainRunLoop { isFailureDone }
    check(didThrow, "a failed fetch surfaces to the caller so it can fall back to the system voice")
}

// MARK: - Step image manifest and timeline

print("== step images")
do {
    let manifestJSON = """
    {"steps": {"0": "turbofan engine cutaway", "2": " jet engine combustion chamber ", "5": "turbine blades",
               "x": "not a number", "3": "   ", "-1": "negative"}}
    """
    let manifest = LessonImageManifest.decode(from: Data(manifestJSON.utf8))
    check(manifest?.query(forStep: 0) == "turbofan engine cutaway", "manifest maps a step to its query")
    check(manifest?.query(forStep: 2) == "jet engine combustion chamber", "manifest trims the query")
    check(manifest?.query(forStep: 5) == "turbine blades", "manifest keeps every valid step")
    check(manifest?.query(forStep: 1) == nil, "a step with no entry has no image")
    check(manifest?.query(forStep: 3) == nil, "a blank query is dropped")
    check(manifest?.query(forStep: -1) == nil, "a negative step is dropped")
    check(manifest?.queriesByStepIndex.count == 3, "non-numeric keys are dropped")
    check(LessonImageManifest.decode(from: Data("not json".utf8)) == nil, "invalid JSON gives no manifest")
    check(LessonImageManifest.decode(from: Data("{\"steps\": []}".utf8)) == nil, "wrong shape gives no manifest")
    check(LessonImageManifest.decode(from: Data("{}".utf8)) == nil, "missing steps gives no manifest")
    check(LessonImageManifest.empty.query(forStep: 0) == nil, "the empty manifest has no queries")
}
do {
    let manifest = LessonImageManifest(queriesByStepIndex: [0: "engine", 2: "combustor"])
    var timeline = LessonStepImageTimeline(manifest: manifest)

    // Step 0 begins: nothing shown yet, the search starts, and the photo appears when it is ready.
    var commands = timeline.handle(.stepBegan(0))
    check(commands == [.fetchImage(query: "engine", stepIndex: 0)], "a step with a query starts its search")
    commands = timeline.handle(.imageReady(stepIndex: 0))
    check(commands == [.showImage(stepIndex: 0)], "the photo shows when it arrives during its step")

    // Step 1 has no image: the photo from step 0 fades out.
    commands = timeline.handle(.stepBegan(1))
    check(commands == [.hideImage], "the photo hides when the step ends")

    // Prefetch ahead of step 2: searched once, not again on its step.
    commands = timeline.handle(.prefetchStep(2))
    check(commands == [.fetchImage(query: "combustor", stepIndex: 2)], "the next step's search starts early")
    check(timeline.handle(.prefetchStep(2)).isEmpty, "a step is never searched twice")
    check(timeline.handle(.prefetchStep(1)).isEmpty, "prefetching a step without a query does nothing")
    commands = timeline.handle(.imageReady(stepIndex: 2))
    check(commands.isEmpty, "an image that arrives before its step shows nothing yet")
    commands = timeline.handle(.stepBegan(2))
    check(commands == [.showImage(stepIndex: 2)], "a prefetched image shows the moment its step begins")
    check(timeline.handle(.stepBegan(2)).isEmpty == false, "re-entering a step (resume) shows its photo again")

    // Stopping (pause, finish, close) hides, and a late arrival after that does not pop up.
    commands = timeline.handle(.speechStopped)
    check(commands == [.hideImage], "stopping speech hides the photo")
    check(timeline.handle(.speechStopped).isEmpty, "stopping twice hides once")
}
do {
    let manifest = LessonImageManifest(queriesByStepIndex: [0: "engine", 1: "blades"])
    var timeline = LessonStepImageTimeline(manifest: manifest)
    _ = timeline.handle(.stepBegan(0))
    _ = timeline.handle(.stepBegan(1))
    check(timeline.handle(.imageReady(stepIndex: 0)).isEmpty, "a late image from an earlier step never shows")
    check(timeline.handle(.imageReady(stepIndex: 1)) == [.showImage(stepIndex: 1)], "the current step's image still shows")

    var failingTimeline = LessonStepImageTimeline(manifest: manifest)
    _ = failingTimeline.handle(.stepBegan(0))
    check(failingTimeline.handle(.imageFailed(stepIndex: 0)).isEmpty, "a failed search shows nothing")
    check(failingTimeline.handle(.stepBegan(0)).isEmpty, "a failed search is not retried on the same lesson")

    var selectingTimeline = LessonStepImageTimeline(manifest: manifest)
    _ = selectingTimeline.handle(.stepBegan(0))
    _ = selectingTimeline.handle(.imageReady(stepIndex: 0))
    _ = selectingTimeline.handle(.speechStopped)
    check(selectingTimeline.handle(.imageReady(stepIndex: 0)).isEmpty, "an image after speech stopped does not pop up")

    var emptyTimeline = LessonStepImageTimeline(manifest: .empty)
    check(emptyTimeline.handle(.stepBegan(0)).isEmpty, "a lesson without a manifest never shows images")
}

// MARK: - Callouts in the contract and label timing

print("== label timing")
do {
    let rawSteps: [[String: Any]] = [
        ["step": 0, "title": "A", "narration": "n", "callouts": [["target": "rear_turbine", "label": "Rear power turbine", "place": "top"], ["target": "shaft", "label": "Center drive shaft"]]],
        ["step": 1, "title": "B", "narration": "n"],
    ]
    let steps = LessonStep.decodeSteps(fromJSONArray: rawSteps, currentVariant: nil)
    check(steps[0].callouts == [LessonCallout(target: "rear_turbine", label: "Rear power turbine"), LessonCallout(target: "shaft", label: "Center drive shaft")], "decodes each step's callouts (target and label)")
    check(steps[1].callouts.isEmpty, "a step without callouts has none")
    check(LessonStep(index: 0, title: "t", narration: "n").callouts.isEmpty, "callouts default to none")
}
do {
    let narration = "Air enters the fan, then the center drive shaft spins the rear power turbine."
    let callouts = [
        LessonCallout(target: "shaft", label: "Center drive shaft"),
        LessonCallout(target: "rear_turbine", label: "Rear power turbine"),
    ]
    // Words: air(0) enters(1) the(2) fan(3) then(4) the(5) center(6) drive(7) shaft(8) spins(9) the(10) rear(11) power(12) turbine(13)
    let fallbackOffsets = LessonLabelTiming.labelRevealOffsets(narration: narration, callouts: callouts, speechDurationSeconds: nil)
    check(abs(fallbackOffsets[0] - 6.0 / 2.6) < 0.0001, "a label is revealed at its first word, using 2.6 words per second without a duration")
    check(abs(fallbackOffsets[1] - 11.0 / 2.6) < 0.0001, "a later part is revealed later")
    let measuredOffsets = LessonLabelTiming.labelRevealOffsets(narration: narration, callouts: callouts, speechDurationSeconds: 7.0)
    check(abs(measuredOffsets[0] - 3.0) < 0.0001, "with the real duration the offset is the word's share of it (6 of 14 words of 7 s)")
    check(abs(measuredOffsets[1] - 5.5) < 0.0001, "the second label uses the same scale (11 of 14 words of 7 s)")
    check(LessonLabelTiming.labelRevealOffsets(narration: narration, callouts: callouts, speechDurationSeconds: 0) == fallbackOffsets, "a zero duration falls back to 2.6 words per second")

    let unmentioned = LessonLabelTiming.labelRevealOffsets(narration: "Nothing relevant is said here.", callouts: callouts, speechDurationSeconds: 5)
    check(unmentioned == [0, 0], "callouts that are never mentioned appear at the start of the step")

    let byKey = LessonLabelTiming.labelRevealOffsets(
        narration: "First the intake, then the high pressure compressor squeezes the air.",
        callouts: [LessonCallout(target: "high_pressure_compressor", label: "HPC")], speechDurationSeconds: nil)
    check(abs(byKey[0] - 5.0 / 2.6) < 0.0001, "the part key counts when the label is not spoken (high_pressure_compressor)")

    let punctuated = LessonLabelTiming.labelRevealOffsets(
        narration: "Look at the CENTER, drive-shaft; it spins!",
        callouts: [LessonCallout(target: "shaft", label: "Center drive shaft")], speechDurationSeconds: nil)
    check(abs(punctuated[0] - 3.0 / 2.6) < 0.0001, "matching ignores case and punctuation")

    let plural = LessonLabelTiming.labelRevealOffsets(
        narration: "The turbine blades extract energy.",
        callouts: [LessonCallout(target: "blade", label: "Turbine blade")], speechDurationSeconds: nil)
    check(abs(plural[0] - 1.0 / 2.6) < 0.0001, "a plural in the narration still matches the singular label")

    let headNoun = LessonLabelTiming.labelRevealOffsets(
        narration: "Fuel burns inside the combustor.",
        callouts: [LessonCallout(target: "chamber", label: "Combustor")], speechDurationSeconds: nil)
    check(abs(headNoun[0] - 4.0 / 2.6) < 0.0001, "a one-word label matches that word")

    let lastWordOnly = LessonLabelTiming.labelRevealOffsets(
        narration: "Hot gas spins the turbine.",
        callouts: [LessonCallout(target: "rear_turbine", label: "Rear power turbine")], speechDurationSeconds: nil)
    check(abs(lastWordOnly[0] - 4.0 / 2.6) < 0.0001, "when only the label's last word is spoken (turbine) that word is used")

    check(LessonLabelTiming.labelRevealOffsets(narration: "", callouts: callouts, speechDurationSeconds: 3) == [0, 0], "empty narration reveals everything at the start")
    check(LessonLabelTiming.labelRevealOffsets(narration: "Hello there", callouts: [], speechDurationSeconds: 3).isEmpty, "no callouts, no offsets")
    check(LessonLabelTiming.labelRevealOffsets(narration: "the the the", callouts: [LessonCallout(target: "x", label: "The")], speechDurationSeconds: nil) == [0], "a label made only of filler words is not matched on the filler")
}

// MARK: - Pointer message from the page

print("== pointer message")
do {
    check(LessonPageMessage.parse(body: ["type": "pointerOverObject", "isOver": true]) == .pointerOverObject(isOver: true), "the page reports the pointer is over the object")
    check(LessonPageMessage.parse(body: ["type": "pointerOverObject", "isOver": false]) == .pointerOverObject(isOver: false), "the page reports the pointer is off the object")
    check(LessonPageMessage.parse(body: ["type": "pointerOverObject"]) == nil, "a pointer message without a value is dropped")
}

// MARK: - Pointer gestures

print("== pointer gestures")
do {
    // (button, Option held, over the grab bar, over the object) -> what the drag does
    func gesture(_ button: LessonPointerGesture.Button, option: Bool = false, handle: Bool = false, object: Bool) -> LessonPointerGesture.Action {
        LessonPointerGesture.action(forButton: button, optionKeyHeld: option, isOverMoveHandle: handle, isOverObject: object)
    }
    check(gesture(.left, object: true) == .rotateObject, "left-drag on the object rotates it")
    check(gesture(.left, object: false) == .moveWindow, "left-drag on empty transparent space moves the whole panel")
    check(gesture(.left, option: true, object: true) == .moveWindow, "option + left-drag on the object moves the whole panel")
    check(gesture(.left, option: true, object: false) == .moveWindow, "option + left-drag on empty space moves the whole panel")
    check(gesture(.left, handle: true, object: true) == .moveWindow, "dragging the grab bar moves the panel even where the object is behind it")
    check(gesture(.left, handle: true, object: false) == .moveWindow, "dragging the grab bar over empty space moves the panel")
    check(gesture(.right, object: true) == .panObject, "right-drag on the object pans it inside the panel")
    check(gesture(.right, object: false) == .panObject, "right-drag on empty space still goes to the page (pan)")
    check(gesture(.right, option: true, object: false) == .panObject, "option does not change right-drag")
    check(gesture(.right, handle: true, object: false) == .panObject, "only a left-drag on the grab bar moves the panel")
    check(LessonPointerGesture.shouldHandleNatively(.moveWindow), "moving the panel is handled by the app")
    check(!LessonPointerGesture.shouldHandleNatively(.rotateObject) && !LessonPointerGesture.shouldHandleNatively(.panObject), "rotate and pan go to the page")

    // The move handle is found by its frame in the window, so a mouse-down on
    // it reaches the native drag path whatever SwiftUI's hit testing does.
    let moveHandleFrame = CGRect(x: 900, y: 560, width: 26, height: 26)
    check(LessonPointerGesture.isPointOverMoveHandle(CGPoint(x: 913, y: 573), moveHandleFrameInWindow: moveHandleFrame, isMoveHandleVisible: true), "a press on the visible handle is over the handle")
    check(LessonPointerGesture.isPointOverMoveHandle(CGPoint(x: 900, y: 560), moveHandleFrameInWindow: moveHandleFrame, isMoveHandleVisible: true), "the handle's corner counts")
    check(!LessonPointerGesture.isPointOverMoveHandle(CGPoint(x: 500, y: 300), moveHandleFrameInWindow: moveHandleFrame, isMoveHandleVisible: true), "a press on the object is not over the handle")
    check(!LessonPointerGesture.isPointOverMoveHandle(CGPoint(x: 913, y: 573), moveHandleFrameInWindow: moveHandleFrame, isMoveHandleVisible: false), "a hidden handle cannot be grabbed")
    check(!LessonPointerGesture.isPointOverMoveHandle(CGPoint(x: 913, y: 573), moveHandleFrameInWindow: nil, isMoveHandleVisible: true), "no handle on screen yet, nothing to grab")

    // What the page reports about the pointer: a zone name; an older page's plain true / false; nothing at all.
    check(LessonPointerZone(pageResult: "object") == .object && LessonPointerZone(pageResult: "near") == .near && LessonPointerZone(pageResult: "outside") == .outside, "the page's zone names map to zones")
    check(LessonPointerZone(pageResult: true) == .object && LessonPointerZone(pageResult: false) == .outside, "a sample page's true / false still works")
    check(LessonPointerZone(pageResult: nil) == .object && LessonPointerZone(pageResult: "garbage") == .object, "an unknown answer counts as over the object: never steal a drag by guessing")
}

// MARK: - Panel placement (moved panel stays reachable)

print("== panel placement")
do {
    let leftScreen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let rightScreen = CGRect(x: 1440, y: -100, width: 1920, height: 1055)
    let screens = [leftScreen, rightScreen]
    let panelSize = CGSize(width: 800, height: 500)
    func clamped(_ origin: CGPoint) -> CGRect {
        LessonPanelPlacement.clampedFrame(CGRect(origin: origin, size: panelSize), visibleScreenFrames: screens, minimumVisibleLength: 80)
    }
    check(clamped(CGPoint(x: 300, y: 200)) == CGRect(x: 300, y: 200, width: 800, height: 500), "a panel well inside a screen is left alone")
    check(clamped(CGPoint(x: 1300, y: 200)) == CGRect(x: 1300, y: 200, width: 800, height: 500), "a panel straddling two displays is left alone")
    check(clamped(CGPoint(x: 2400, y: 300)) == CGRect(x: 2400, y: 300, width: 800, height: 500), "moving to the other display is allowed")
    check(clamped(CGPoint(x: -720, y: 200)).minX == -720, "exactly 80 pt still on screen at the left edge is allowed")
    check(clamped(CGPoint(x: -760, y: 200)).minX == -720, "dragged further off the left edge: pulled back so 80 pt stays visible")
    check(clamped(CGPoint(x: 3400, y: 200)).minX == 3280, "dragged off the right edge of the last display: 80 pt stays visible")
    check(clamped(CGPoint(x: 300, y: 5000)).minY == 795, "dragged far above the screen: pulled back so 80 pt of its height stays")
    check(clamped(CGPoint(x: 300, y: -900)).minY == -420, "dragged far below the screen: pulled back so 80 pt of its height stays")
    // The corner between screens that no display covers: pulled to the nearest display, not left stranded.
    let strandedFrame = clamped(CGPoint(x: 1350, y: -540))
    check(strandedFrame.size == panelSize && screens.contains { screen in screen.intersection(strandedFrame).width >= 80 && screen.intersection(strandedFrame).height >= 80 }, "a frame no display shows enough of is moved onto a display")
    let tinyPanel = LessonPanelPlacement.clampedFrame(CGRect(x: -500, y: 100, width: 60, height: 60), visibleScreenFrames: screens, minimumVisibleLength: 80)
    check(tinyPanel.minX == 0, "a panel smaller than 80 pt must be fully visible")
    check(LessonPanelPlacement.clampedFrame(CGRect(x: 5, y: 5, width: 800, height: 500), visibleScreenFrames: [], minimumVisibleLength: 80) == CGRect(x: 5, y: 5, width: 800, height: 500), "no screens known: leave the frame alone")
}

// MARK: - Streaming narration plan (live lessons)

print("== streaming plan")
func makeBeatSteps(_ range: Range<Int>) -> [LessonStep] {
    range.map { LessonStep(index: $0, title: "", narration: "Beat \($0).") }
}
do {
    var plan = LessonNarrationPlan(isStreamingLesson: true)
    let startCommands = plan.handle(.start(introText: "Let's look at how a bike works."))
    let introToken = speakToken(in: startCommands)!
    check(plan.handle(.pageReady(steps: [])).isEmpty, "a streaming lesson is ready with no steps yet")
    check(plan.handle(.beatsAppended(makeBeatSteps(0..<1))) == [.prefetch(stepIndex: 0)], "the first beat arriving during the intro is prefetched")
    let afterIntro = plan.handle(.stepSpeechFinished(token: introToken))
    check(seekIndexes(in: afterIntro) == [0] && spokenStepIndexes(in: afterIntro) == [0], "beat 1 is spoken as soon as the intro ends")
    check(prefetchIndexes(in: afterIntro).isEmpty, "nothing to prefetch while the next beat has not arrived")
    var token = speakToken(in: afterIntro)!

    // A beat arriving while the current one speaks is prefetched, then played with no waiting.
    check(plan.handle(.beatsAppended(makeBeatSteps(1..<2))) == [.prefetch(stepIndex: 1)], "a beat arriving while another speaks is prefetched")
    var commands = plan.handle(.stepSpeechFinished(token: token))
    check(seekIndexes(in: commands) == [1] && spokenStepIndexes(in: commands) == [1], "the next beat starts right after the current one")
    token = speakToken(in: commands)!

    // Nothing queued: wait, then play the moment a beat arrives.
    commands = plan.handle(.stepSpeechFinished(token: token))
    check(commands == [.stopSpeech], "with no beat ready the plan waits (and clears the step's labels)")
    check(plan.handle(.stepSpeechFinished(token: token)).isEmpty, "the finished line is not handled twice")
    commands = plan.handle(.beatsAppended(makeBeatSteps(2..<3)))
    check(seekIndexes(in: commands) == [2] && spokenStepIndexes(in: commands) == [2], "a beat that arrives while waiting is spoken at once")
    token = speakToken(in: commands)!
    check(plan.handle(.beatStreamEnded).isEmpty, "the stream ending while a beat speaks does nothing yet")
    check(plan.handle(.stepSpeechFinished(token: token)) == [.finished], "after the stream ended the last beat finishes the lesson")
}
do {
    var plan = LessonNarrationPlan(isStreamingLesson: true)
    _ = plan.handle(.start(introText: nil))
    _ = plan.handle(.pageReady(steps: []))
    check(plan.handle(.beatsAppended(makeBeatSteps(0..<1))).contains(.seekStep(0)), "with no intro the first beat starts when it arrives")
    var waiting = LessonNarrationPlan(isStreamingLesson: true)
    _ = waiting.handle(.start(introText: nil))
    _ = waiting.handle(.pageReady(steps: []))
    check(waiting.handle(.beatStreamEnded) == [.finished], "a stream that ends with no beats finishes the lesson")
    check(waiting.handle(.beatsAppended(makeBeatSteps(0..<1))).isEmpty, "beats after the end are ignored")
}
do {
    // Beats can arrive before the page is ready.
    var plan = LessonNarrationPlan(isStreamingLesson: true)
    let startCommands = plan.handle(.start(introText: "Intro."))
    let introToken = speakToken(in: startCommands)!
    check(plan.handle(.beatsAppended(makeBeatSteps(0..<2))).isEmpty, "beats before the page is ready are held")
    check(plan.handle(.pageReady(steps: [])) == [.prefetch(stepIndex: 0)], "when the page becomes ready the first held beat is prefetched")
    let afterIntro = plan.handle(.stepSpeechFinished(token: introToken))
    check(spokenStepIndexes(in: afterIntro) == [0] && prefetchIndexes(in: afterIntro) == [1], "held beats play in order and the next is prefetched")
}
do {
    // Pause while waiting for a beat.
    var plan = LessonNarrationPlan(isStreamingLesson: true)
    _ = plan.handle(.start(introText: nil))
    let firstCommands = plan.handle(.pageReady(steps: []))
    check(firstCommands.isEmpty, "ready with no beats starts nothing")
    let playing = plan.handle(.beatsAppended(makeBeatSteps(0..<1)))
    let token = speakToken(in: playing)!
    _ = plan.handle(.stepSpeechFinished(token: token))     // waiting for beat 1
    check(plan.handle(.userPaused) == [.stopSpeech, .pausePage], "pausing while waiting stops and pauses the page")
    check(plan.handle(.beatsAppended(makeBeatSteps(1..<2))).isEmpty, "a beat that arrives while paused waits")
    let resumed = plan.handle(.userResumed)
    check(seekIndexes(in: resumed) == [1] && spokenStepIndexes(in: resumed) == [1], "resume plays the beat that arrived meanwhile")
}
do {
    var plan = LessonNarrationPlan()
    _ = plan.handle(.start(introText: nil))
    _ = plan.handle(.pageReady(steps: makeSteps(2)))
    check(plan.handle(.beatsAppended(makeBeatSteps(2..<3))).isEmpty, "a static lesson ignores appended beats")
    check(plan.handle(.beatStreamEnded).isEmpty, "a static lesson ignores the stream end")
}

// MARK: - Photo queries that arrive while a lesson streams

print("== live photos")
do {
    var timeline = LessonStepImageTimeline(manifest: .empty)
    check(timeline.handle(.queryAvailable(stepIndex: 2, query: "  bicycle chain  ")) == [.fetchImage(query: "bicycle chain", stepIndex: 2)], "a photo query from a streamed beat starts its search at once")
    check(timeline.handle(.queryAvailable(stepIndex: 2, query: "bicycle chain")).isEmpty, "a step is searched once")
    check(timeline.handle(.queryAvailable(stepIndex: 3, query: "  ")).isEmpty, "a blank query is ignored")
    _ = timeline.handle(.imageReady(stepIndex: 2))
    check(timeline.handle(.stepBegan(2)) == [.showImage(stepIndex: 2)], "the early-searched photo shows when its beat is spoken")
}

// MARK: - Live lesson intro

print("== live intro")
do {
    check(LessonNarrationPlan.introSentence(forLiveTopic: "how a fridge works") == "Let's look at how a fridge works.", "a topic that already starts with 'how' is not given a second 'how'")
    check(LessonNarrationPlan.introSentence(forLiveTopic: "  How Does Wi-Fi Work  ") == "Let's look at how does wi-fi work.", "a 'how' question is lower-cased and trimmed")
    check(LessonNarrationPlan.introSentence(forLiveTopic: "black holes") == "Let's look at how black holes works.", "a plain topic uses the L1 wording")
    check(LessonNarrationPlan.introSentence(forLiveTopic: "   ") == nil, "a blank topic has no intro")
}

// MARK: - Lesson deep links

print("== lesson deep links")
do {
    func link(_ text: String) -> LessonDeepLink? { URL(string: text).flatMap { LessonDeepLink.parse($0) } }
    check(link("deskbuddy://lesson/sample/turbofan") == .staticSample(LessonSampleCatalog.samples[0]), "a static sample link still opens the Visualize lesson")
    if case .liveSample(let bicycle)? = link("deskbuddy://lesson/sample/bicycle") {
        check(bicycle.slug == "bicycle" && bicycle.fixtureFileName == "bicycle.live" && bicycle.topic == "how a bicycle drivetrain works", "deskbuddy://lesson/sample/bicycle opens the bundled live fixture")
    } else { check(false, "deskbuddy://lesson/sample/bicycle opens the bundled live fixture") }
    check(link("deskbuddy://lesson/live?topic=how%20a%20fridge%20works") == .liveTopic("how a fridge works"), "deskbuddy://lesson/live?topic= starts a live lesson")
    check(link("deskbuddy://lesson/live?topic=how+a+fridge+works") == .liveTopic("how a fridge works"), "a plus in the topic is a space")
    check(link("deskbuddy://lesson/live?topic=%20%20") == nil, "a blank topic is not a lesson")
    check(link("deskbuddy://lesson/live") == nil, "no topic is not a lesson")
    check(link("deskbuddy://lesson/live?other=1&topic=gears") == .liveTopic("gears"), "the topic may follow other parameters")
    if case .liveTopic(let longTopic)? = link("deskbuddy://lesson/live?topic=" + String(repeating: "a", count: 500)) {
        check(longTopic.count == LessonDeepLink.maximumTopicLength, "a very long topic is capped")
    } else { check(false, "a very long topic is capped") }
    check(link("deskbuddy://lesson/sample/nope") == nil, "an unknown sample is not a lesson")
    check(link("deskbuddy://settings/billing") == nil, "settings links are not lesson links")
    check(link("https://lesson/live?topic=x") == nil, "other schemes are not lesson links")
    check(link("deskbuddy://lesson/other/thing") == nil, "an unknown lesson path is not a lesson link")
}

print("")
print("lessons: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    for failedCheckName in failedCheckNames { print("  FAILED: \(failedCheckName)") }
    exit(1)
}
