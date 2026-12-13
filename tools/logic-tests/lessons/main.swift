// Standalone logic tests for Live Lessons (L1): the lesson contract, the
// narration plan, the navigation policy, muted timing, the sample catalog
// and the speech prefetcher. Compiled with the app files in sources.txt
// (see ../run.sh).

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

print("")
print("lessons: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    for failedCheckName in failedCheckNames { print("  FAILED: \(failedCheckName)") }
    exit(1)
}
