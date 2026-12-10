// Standalone logic tests for background agent jobs: harness event decoding,
// the job reducer, the job store, naming, [JOB:…] tag parsing, the ready-line
// parser, launch command and restart backoff.
// Compiled together with the app sources listed in sources.txt (see ../run.sh).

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

func decodeEvent(_ json: String) -> AgentHarnessEvent? {
    try? JSONDecoder().decode(AgentHarnessEvent.self, from: Data(json.utf8))
}

func makeEvent(_ sequenceNumber: Int, _ kind: AgentHarnessEventKind, jobID: String = "job-1") -> AgentHarnessEvent {
    AgentHarnessEvent(sequenceNumber: sequenceNumber, timestampMilliseconds: 1_700_000_000_000 + Double(sequenceNumber), jobID: jobID, kind: kind)
}

func makeJob(id: String = "job-1", createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> AgentJob {
    AgentJob(
        id: id,
        title: "Research flights",
        prompt: "Research flights to Lisbon",
        workspaceURL: URL(fileURLWithPath: "/tmp/deskbuddy-tests/research-flights-abc123", isDirectory: true),
        createdAt: createdAt
    )
}

// MARK: - Event decoding

print("Event decoding")

check(decodeEvent(#"{"seq":1,"ts":1700000000123,"job":"job-1","kind":"commentary","text":"Looking up flights"}"#)
      == makeEventWithTimestamp(1, 1_700_000_000_123, .commentary(text: "Looking up flights")),
      "commentary decodes text, seq, ts and job")

func makeEventWithTimestamp(_ sequenceNumber: Int, _ timestampMilliseconds: Double, _ kind: AgentHarnessEventKind) -> AgentHarnessEvent {
    AgentHarnessEvent(sequenceNumber: sequenceNumber, timestampMilliseconds: timestampMilliseconds, jobID: "job-1", kind: kind)
}

check(decodeEvent(#"{"seq":2,"kind":"thinking","text":"hmm"}"#)?.kind == .thinking(text: "hmm"), "thinking decodes")
check(decodeEvent(#"{"seq":2,"kind":"thinking"}"#)?.kind == .thinking(text: ""), "thinking without text decodes as empty")
check(decodeEvent(#"{"seq":3,"kind":"tool","phase":"start","name":"bash","summary":"ls output"}"#)?.kind
      == .tool(phase: .start, name: "bash", summary: "ls output"), "tool start decodes")
check(decodeEvent(#"{"seq":4,"kind":"tool","phase":"end","name":"bash"}"#)?.kind
      == .tool(phase: .end, name: "bash", summary: nil), "tool end without summary decodes")
check(decodeEvent(#"{"seq":4,"kind":"tool","phase":"middle","name":"bash"}"#)?.kind == .unknown(kindName: "tool"),
      "tool with an unknown phase becomes unknown")
check(decodeEvent(#"{"seq":5,"kind":"plan","steps":[{"title":"Search","status":"completed"},{"title":"Compare","status":"in_progress"}]}"#)?.kind
      == .plan(steps: [AgentHarnessPlanStep(title: "Search", status: "completed"), AgentHarnessPlanStep(title: "Compare", status: "in_progress")]),
      "plan decodes steps")
check(decodeEvent(#"{"seq":5,"kind":"plan"}"#)?.kind == .plan(steps: []), "plan without steps decodes as empty")
check(decodeEvent(#"{"seq":6,"kind":"compacted"}"#)?.kind == .compacted, "compacted decodes")
check(decodeEvent(#"{"seq":7,"kind":"question","questionId":"q1","text":"Window or aisle?","options":["Window","Aisle"]}"#)?.kind
      == .question(questionID: "q1", text: "Window or aisle?", options: ["Window", "Aisle"]), "question decodes with options")
check(decodeEvent(#"{"seq":7,"kind":"question","questionId":"q1","text":"Budget?"}"#)?.kind
      == .question(questionID: "q1", text: "Budget?", options: []), "question without options decodes")
check(decodeEvent(#"{"seq":7,"kind":"question","questionId":"q2","text":"Pick","choices":["A","B"]}"#)?.kind
      == .question(questionID: "q2", text: "Pick", options: ["A", "B"]), "question accepts choices as options")
check(decodeEvent(#"{"seq":7,"kind":"question","text":"no id"}"#)?.kind == .unknown(kindName: "question"),
      "question without an id becomes unknown")
check(decodeEvent(#"{"seq":8,"kind":"answer","questionId":"q1","text":"Window"}"#)?.kind
      == .answer(questionID: "q1", text: "Window"), "answer decodes")
check(decodeEvent(#"{"seq":9,"kind":"stats","inputTokens":1200,"outputTokens":300}"#)?.kind
      == .stats(inputTokens: 1200, outputTokens: 300), "stats decodes")
check(decodeEvent(#"{"seq":10,"kind":"turn_end","status":"done"}"#)?.kind
      == .turnEnd(status: .done, errorMessage: nil), "turn_end done decodes")
check(decodeEvent(#"{"seq":10,"kind":"turn_end","status":"failed","error":"model timeout"}"#)?.kind
      == .turnEnd(status: .failed, errorMessage: "model timeout"), "turn_end failed decodes a string error")
check(decodeEvent(#"{"seq":10,"kind":"turn_end","status":"failed","error":{"message":"boom"}}"#)?.kind
      == .turnEnd(status: .failed, errorMessage: "boom"), "turn_end failed decodes an object error")
check(decodeEvent(#"{"seq":10,"kind":"turn_end","status":"cancelled"}"#)?.kind
      == .turnEnd(status: .cancelled, errorMessage: nil), "turn_end cancelled decodes")
check(decodeEvent(#"{"seq":10,"kind":"turn_end","status":"exploded"}"#)?.kind
      == .turnEnd(status: .failed, errorMessage: nil), "turn_end with an unknown status counts as failed")
check(decodeEvent(#"{"seq":11,"kind":"log","message":"warming"}"#)?.kind == .log(message: "warming"), "log decodes message")
check(decodeEvent(#"{"seq":12,"kind":"batch","items":[1,2]}"#)?.kind == .unknown(kindName: "batch"), "unknown kind becomes unknown")
check(decodeEvent(#"{"seq":13}"#)?.kind == .unknown(kindName: ""), "event without a kind becomes unknown")
check(decodeEvent(#"{"kind":"commentary","text":"no seq"}"#) == nil, "event without seq fails to decode")
check(decodeEvent(#"{"seq":14,"ts":"2026-12-10T10:00:00.500Z","kind":"compacted"}"#)?.timestampMilliseconds == 1_796_896_800_500,
      "ISO-8601 ts decodes to milliseconds")

let mixedEventsJSON = #"{"events":[{"seq":1,"kind":"commentary","text":"a"},{"kind":"broken"},{"seq":3,"kind":"brand_new"}],"latest":3}"#
let mixedEventsResponse = try? JSONDecoder().decode(AgentHarnessEventsResponse.self, from: Data(mixedEventsJSON.utf8))
check(mixedEventsResponse?.events.count == 2, "events response skips a malformed event and keeps the rest")
check(mixedEventsResponse?.events.last?.kind == .unknown(kindName: "brand_new"), "events response keeps unknown kinds")
check(mixedEventsResponse?.latest == 3, "events response decodes latest")
let emptyEventsResponse = try? JSONDecoder().decode(AgentHarnessEventsResponse.self, from: Data("{}".utf8))
check(emptyEventsResponse?.events == [] && emptyEventsResponse?.latest == nil, "events response tolerates missing fields")

// MARK: - Request encoding

print("Request encoding")

let turnRequest = AgentHarnessTurnRequest(
    job: "job-1", text: "do it", images: ["data:image/png;base64,AA=="], workspace: "/tmp/w", model: "claude-sonnet-5-5",
    instructions: nil, mcp: nil, worker: AgentHarnessWorkerConfiguration(base: "http://localhost:8787", authHeaders: ["X-App-Token": "t"]),
    planTool: true
)
let encodedTurnObject = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(turnRequest))) as? [String: Any]
check(encodedTurnObject?["job"] as? String == "job-1", "turn request encodes job")
check(encodedTurnObject?["instructions"] == nil && encodedTurnObject?["mcp"] == nil, "turn request omits nil optionals")
check(((encodedTurnObject?["worker"] as? [String: Any])?["authHeaders"] as? [String: String])?["X-App-Token"] == "t",
      "turn request nests worker auth headers")
check(encodedTurnObject?["skills"] == nil, "turn request omits skills by default")

func encodedJSONObject<Value: Encodable>(_ value: Value) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(value))) as? [String: Any]
}
let httpServerObject = encodedJSONObject(AgentHarnessMCPServer(name: "deskbuddy", url: "http://127.0.0.1:1/mcp/agent/j", headers: ["Authorization": "Bearer x"]))
check(httpServerObject?["url"] as? String == "http://127.0.0.1:1/mcp/agent/j" && httpServerObject?["command"] == nil && httpServerObject?["env"] == nil,
      "HTTP MCP server encodes url and omits command/env")
let stdioServerObject = encodedJSONObject(AgentHarnessMCPServer(name: "files", command: ["npx", "-y", "files-mcp"], env: ["API_KEY": "k"]))
check(stdioServerObject?["command"] as? [String] == ["npx", "-y", "files-mcp"] && stdioServerObject?["env"] as? [String: String] == ["API_KEY": "k"]
      && stdioServerObject?["url"] == nil && stdioServerObject?["headers"] == nil,
      "stdio MCP server encodes command/env and omits url/headers")
let turnRequestWithSkills = AgentHarnessTurnRequest(
    job: "job-1", text: "do it", images: [], workspace: "/tmp/w", model: "claude-sonnet-5-5", instructions: nil,
    mcp: [AgentHarnessMCPServer(name: "files", command: ["files-mcp"], env: nil)],
    worker: AgentHarnessWorkerConfiguration(base: "http://localhost:8787", authHeaders: [:]), planTool: true,
    skills: [AgentHarnessSkillReference(name: "pdf-tools", description: "Work with PDFs", path: "/s/pdf-tools/SKILL.md")]
)
let encodedSkills = encodedJSONObject(turnRequestWithSkills)?["skills"] as? [[String: String]]
check(encodedSkills == [["name": "pdf-tools", "description": "Work with PDFs", "path": "/s/pdf-tools/SKILL.md"]], "turn request encodes skills")
check((try? JSONDecoder().decode(AgentHarnessTurnRequest.self, from: JSONEncoder().encode(turnRequestWithSkills))) == turnRequestWithSkills,
      "turn request with skills and a stdio server round-trips")
let answerObject = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(AgentHarnessAnswerRequest(job: "j", questionId: "q", text: "yes")))) as? [String: String]
check(answerObject == ["job": "j", "questionId": "q", "text": "yes"], "answer request uses questionId")
check((try? JSONDecoder().decode(AgentHarnessTurnResponse.self, from: Data(#"{"ok":true,"after":41,"turnRef":"t1"}"#.utf8)))
      == AgentHarnessTurnResponse(ok: true, after: 41, turnRef: "t1"), "turn response decodes")

check(AgentHarnessImageEncoding.mimeType(forImageData: Data([0x89, 0x50, 0x4E, 0x47, 0x0D])) == "image/png", "PNG is sniffed")
check(AgentHarnessImageEncoding.mimeType(forImageData: Data([0xFF, 0xD8, 0xFF])) == "image/jpeg", "JPEG is sniffed")
check(AgentHarnessImageEncoding.dataURL(forImageData: Data([0xFF, 0xD8])) == "data:image/jpeg;base64,/9g=", "data URL is built")

// MARK: - Reducer

print("Reducer")

let freshJob = makeJob()
check(freshJob.status == .queued, "a new job starts queued")

let commentedJob = freshJob.apply(event: makeEvent(1, .commentary(text: "  Searching flights  ")))
check(commentedJob.status == .running, "commentary moves queued to running")
check(commentedJob.latestCommentary == "Searching flights", "commentary sets latestCommentary (trimmed)")
check(commentedJob.lastEventSeq == 1, "events advance lastEventSeq")
check(commentedJob.timeline.last?.kind == .commentary, "commentary lands in the timeline")

check(commentedJob.apply(event: makeEvent(1, .commentary(text: "again"))) == commentedJob, "a repeated sequence number is ignored")
check(commentedJob.apply(event: makeEvent(0, .commentary(text: "old"))) == commentedJob, "an older sequence number is ignored")
check(commentedJob.apply(event: makeEvent(5, .commentary(text: "x"), jobID: "job-2")) == commentedJob, "another job's event is ignored")

let thinkingJob = freshJob.apply(event: makeEvent(1, .thinking(text: "considering")))
check(thinkingJob.status == .running && thinkingJob.latestCommentary == nil && thinkingJob.timeline.last?.kind == .thinking,
      "thinking runs the job and is timeline-only")

let toolStartedJob = commentedJob.apply(event: makeEvent(2, .tool(phase: .start, name: "web_search", summary: "Searching Lisbon fares")))
check(toolStartedJob.currentToolSummary == "Searching Lisbon fares", "tool start sets the current tool summary")
let toolEndedJob = toolStartedJob.apply(event: makeEvent(3, .tool(phase: .end, name: "web_search", summary: nil)))
check(toolEndedJob.currentToolSummary == nil, "tool end clears the current tool summary")
check(toolEndedJob.timeline.last == AgentJobTimelineEntry(sequenceNumber: 3, date: Date(timeIntervalSince1970: 1_700_000_000.003), kind: .toolFinished, text: "web_search"),
      "tool end without a summary uses the tool name")

let plannedJob = toolEndedJob.apply(event: makeEvent(4, .plan(steps: [
    AgentHarnessPlanStep(title: "Search", status: "completed"),
    AgentHarnessPlanStep(title: "Compare prices", status: "in_progress"),
    AgentHarnessPlanStep(title: "Write report", status: "pending"),
])))
check(plannedJob.plan.count == 3, "plan replaces the plan")
check(plannedJob.currentPlanStepTitle == "Compare prices", "the in-progress step is the current step")
check(plannedJob.currentActivityDescription == "Compare prices", "a running card shows the current plan step")
check(plannedJob.timeline.last?.text == "Plan: 1 of 3 steps done", "plan update is summarised in the timeline")

let compactedJob = plannedJob.apply(event: makeEvent(5, .compacted))
check(compactedJob.timeline.last?.kind == .compacted && compactedJob.status == .running, "compacted is timeline-only")

let questionJob = compactedJob.apply(event: makeEvent(6, .question(questionID: "q1", text: "Window or aisle?", options: ["Window", "Aisle"])))
check(questionJob.status == .waitingForAnswer, "question moves the job to waitingForAnswer")
check(questionJob.pendingQuestion == AgentJobPendingQuestion(questionID: "q1", text: "Window or aisle?", options: ["Window", "Aisle"]), "question sets pendingQuestion")
check(questionJob.currentActivityDescription == "Window or aisle?", "a waiting card shows the question")

let otherAnswerJob = questionJob.apply(event: makeEvent(7, .answer(questionID: "q-other", text: "no")))
check(otherAnswerJob.pendingQuestion != nil && otherAnswerJob.status == .waitingForAnswer, "an answer to another question keeps the pending one")
let answeredJob = questionJob.apply(event: makeEvent(7, .answer(questionID: "q1", text: "Window")))
check(answeredJob.pendingQuestion == nil && answeredJob.status == .running, "the matching answer clears the question and resumes")
check(answeredJob.timeline.last?.kind == .answer && answeredJob.timeline.last?.text == "Window", "the answer lands in the timeline")

let statsJob = answeredJob
    .apply(event: makeEvent(8, .stats(inputTokens: 1000, outputTokens: 200)))
    .apply(event: makeEvent(9, .stats(inputTokens: 2500, outputTokens: nil)))
check(statsJob.inputTokenCount == 3500 && statsJob.outputTokenCount == 200, "stats add up per model call")
check(statsJob.apply(event: makeEvent(9, .stats(inputTokens: 999, outputTokens: 999))) == statsJob, "a replayed stats event is not counted twice")

let logJob = statsJob.apply(event: makeEvent(10, .log(message: "debug")))
check(logJob.timeline == statsJob.timeline && logJob.lastEventSeq == 10, "log only advances the cursor")
let unknownJob = logJob.apply(event: makeEvent(11, .unknown(kindName: "batch")))
check(unknownJob.timeline == logJob.timeline && unknownJob.lastEventSeq == 11, "unknown only advances the cursor")

let doneJob = questionJob.apply(event: makeEvent(12, .turnEnd(status: .done, errorMessage: nil)))
check(doneJob.status == .done && doneJob.pendingQuestion == nil && doneJob.errorMessage == nil, "turn_end done finishes and clears the question")
check(doneJob.finishedAt == Date(timeIntervalSince1970: 1_700_000_000.012), "turn_end stamps finishedAt from ts")
check(doneJob.status.isFinished, "done is finished")
let failedJob = plannedJob.apply(event: makeEvent(12, .turnEnd(status: .failed, errorMessage: "model timeout")))
check(failedJob.status == .failed && failedJob.errorMessage == "model timeout", "turn_end failed keeps the error")
check(failedJob.currentActivityDescription == "model timeout", "a failed card shows the error")
let failedWithoutMessageJob = plannedJob.apply(event: makeEvent(12, .turnEnd(status: .failed, errorMessage: nil)))
check(failedWithoutMessageJob.errorMessage != nil, "turn_end failed without a message still explains")
let cancelledJob = plannedJob.apply(event: makeEvent(12, .turnEnd(status: .cancelled, errorMessage: nil)))
check(cancelledJob.status == .cancelled && cancelledJob.errorMessage == nil, "turn_end cancelled cancels")

let questionAfterFinishJob = doneJob.apply(event: makeEvent(13, .question(questionID: "q9", text: "late?", options: [])))
check(questionAfterFinishJob.status == .done, "a late question does not reopen a finished job")

let batchAppliedJob = freshJob.apply(events: [
    makeEvent(1, .commentary(text: "one")),
    makeEvent(2, .commentary(text: "two")),
    makeEvent(2, .commentary(text: "dup")),
])
check(batchAppliedJob.latestCommentary == "two" && batchAppliedJob.lastEventSeq == 2, "apply(events:) folds in order and skips duplicates")

var longTimelineJob = freshJob
for sequenceNumber in 1...(AgentJob.maximumTimelineEntryCount + 25) {
    longTimelineJob = longTimelineJob.apply(event: makeEvent(sequenceNumber, .commentary(text: "step \(sequenceNumber)")))
}
check(longTimelineJob.timeline.count == AgentJob.maximumTimelineEntryCount, "timeline is capped")
check(longTimelineJob.timeline.first?.text == "step 26", "the timeline cap drops the oldest entries")
let longTextJob = freshJob.apply(event: makeEvent(1, .commentary(text: String(repeating: "a", count: 5000))))
check(longTextJob.timeline.last?.text.count == AgentJob.maximumTimelineEntryTextLength + 1, "long timeline text is truncated with an ellipsis")

// MARK: - Store

print("Store")

let testSuiteName = "deskbuddy-agents-logic-tests-\(UUID().uuidString)"
let testUserDefaults = UserDefaults(suiteName: testSuiteName)!
let jobStore = AgentJobStore(userDefaults: testUserDefaults)
check(jobStore.loadJobs().isEmpty, "an empty store loads no jobs")

let roundTripJob = questionJob
jobStore.saveJobs([roundTripJob])
let reloadedJobs = jobStore.loadJobs()
check(reloadedJobs == [roundTripJob], "a job round-trips through the store unchanged")
check(testUserDefaults.data(forKey: "deskbuddy.jobs.v1") != nil, "the store writes deskbuddy.jobs.v1")

let manyJobs = (0..<60).map { jobIndex in
    makeJob(id: "job-\(jobIndex)", createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(jobIndex)))
}
jobStore.saveJobs(manyJobs.shuffled())
let cappedJobs = jobStore.loadJobs()
check(cappedJobs.count == 50, "the store keeps 50 jobs")
check(cappedJobs.first?.id == "job-59" && cappedJobs.last?.id == "job-10", "the store keeps the newest, newest first")

testUserDefaults.set(Data("not json".utf8), forKey: AgentJobStore.userDefaultsKey)
check(jobStore.loadJobs().isEmpty, "corrupt stored data loads as no jobs")
testUserDefaults.removePersistentDomain(forName: testSuiteName)

// MARK: - Naming

print("Naming")

check(AgentJobNaming.title(fromPrompt: "research the best flights to Lisbon next month for two") == "Research the best flights to Lisbon…",
      "title is the first six words with an ellipsis")
check(AgentJobNaming.title(fromPrompt: "  summarise   my inbox ") == "Summarise my inbox", "a short prompt is the whole title")
check(AgentJobNaming.title(fromPrompt: "compare these, then decide which one wins") == "Compare these, then decide which one…",
      "inner punctuation is kept")
check(AgentJobNaming.title(fromPrompt: "find a cheap hotel near station, then book it") == "Find a cheap hotel near station…",
      "trailing punctuation of a cut title is dropped")
check(AgentJobNaming.title(fromPrompt: "   ") == "Untitled job", "an empty prompt gets a fallback title")

check(AgentJobNaming.slug(fromTitle: "Research the best flights to Lisbon…") == "research-the-best-flights-to-lisbon", "slug lowercases and hyphenates")
check(AgentJobNaming.slug(fromTitle: "Café crème & the Zürich trip") == "cafe-creme-the-zurich-trip", "slug folds accents and drops symbols")
check(AgentJobNaming.slug(fromTitle: "!!!") == "job", "a slug with no usable characters falls back")
check(AgentJobNaming.slug(fromTitle: "日本語のタイトル") == "job", "non-Latin titles fall back")
let longSlug = AgentJobNaming.slug(fromTitle: String(repeating: "abcdefghi ", count: 10))
check(longSlug.count <= 40 && !longSlug.hasSuffix("-"), "slug is capped at 40 characters without a trailing hyphen")

check(AgentJobNaming.makeJobID(createdAt: Date(timeIntervalSince1970: 1_700_000_000.5), randomSuffix: "a1b2c3") == "job-1700000000500-a1b2c3",
      "job id is job-<ms>-<suffix>")
let randomSuffix = AgentJobNaming.makeRandomSuffix()
check(randomSuffix.count == 6 && randomSuffix.allSatisfy(\.isHexDigit), "random suffix is six hex digits")
check(AgentJobNaming.workspaceFolderName(title: "Summarise my inbox", randomSuffix: "abc123") == "summarise-my-inbox-abc123",
      "workspace folder is <slug>-<short id>")

// MARK: - [JOB:] tags

print("[JOB:] tags")

let singleTagResult = AgentJobTagParser.parse("On it, I'll dig into that. [JOB:Research flights to Lisbon in March, under 300 euros]")
check(singleTagResult.jobTaskDescriptions == ["Research flights to Lisbon in March, under 300 euros"], "a trailing tag yields its task")
check(singleTagResult.spokenText == "On it, I'll dig into that.", "the tag is removed from the spoken text")

let twoTagResult = AgentJobTagParser.parse("Sure. [JOB: first task ] and [job:second task] done")
check(twoTagResult.jobTaskDescriptions == ["first task", "second task"], "several tags, any case, are trimmed and kept in order")
check(twoTagResult.spokenText == "Sure. and done", "double spaces left by removed tags collapse")

let emptyTagResult = AgentJobTagParser.parse("Hello [JOB:   ] there")
check(emptyTagResult.jobTaskDescriptions.isEmpty && emptyTagResult.spokenText == "Hello there", "an empty tag is dropped")

let noTagResult = AgentJobTagParser.parse("Just a normal answer [POINT:10,20:button]")
check(noTagResult.jobTaskDescriptions.isEmpty && noTagResult.spokenText == "Just a normal answer [POINT:10,20:button]",
      "other tags are left alone")

let unclosedTagResult = AgentJobTagParser.parse("Working [JOB:never closes")
check(unclosedTagResult.jobTaskDescriptions.isEmpty && unclosedTagResult.spokenText == "Working [JOB:never closes",
      "an unclosed tag is not a job")

let multilineResult = AgentJobTagParser.parse("Line one\nLine two [JOB:task]\n")
check(multilineResult.spokenText == "Line one\nLine two", "line breaks are kept")

check(AgentJobTagParser.liveSpokenText(fromStreamingResponse: "On it. [JO") == "On it.", "a partial opening is held back while streaming")
check(AgentJobTagParser.liveSpokenText(fromStreamingResponse: "On it. [JOB:write the rep") == "On it.", "a partial tag body is held back")
check(AgentJobTagParser.liveSpokenText(fromStreamingResponse: "On it. [JOB:write]") == "On it.", "a complete tag is removed while streaming")
check(AgentJobTagParser.liveSpokenText(fromStreamingResponse: "Look at [POI") == "Look at [POI", "other partial tags are not this parser's business")

// MARK: - Harness launch

print("Harness launch")

check(AgentHarnessReadyLineParser.port(fromReadyLine: #"{"ready":true,"port":51234}"#) == 51234, "ready line yields the port")
check(AgentHarnessReadyLineParser.port(fromReadyLine: "  {\"ready\": true, \"port\": 8080, \"pid\": 42}\r\n") == 8080, "ready line tolerates whitespace and extra fields")
check(AgentHarnessReadyLineParser.port(fromReadyLine: #"{"ready":false,"port":51234}"#) == nil, "ready:false is not ready")
check(AgentHarnessReadyLineParser.port(fromReadyLine: #"{"ready":true}"#) == nil, "ready without a port is rejected")
check(AgentHarnessReadyLineParser.port(fromReadyLine: #"{"ready":true,"port":70000}"#) == nil, "an out-of-range port is rejected")
check(AgentHarnessReadyLineParser.port(fromReadyLine: "booting harness…") == nil, "a log line is not a ready line")
check(AgentHarnessReadyLineParser.port(fromReadyLine: "") == nil, "an empty line is not a ready line")

check(AgentHarnessLaunchCommand.resolve(harnessExecutablePath: "/x/deskbuddy-harness", bunExecutablePath: "/b/bun")
      == AgentHarnessLaunchCommand(executablePath: "/x/deskbuddy-harness", arguments: []), "a binary runs directly")
check(AgentHarnessLaunchCommand.resolve(harnessExecutablePath: "/repo/harness/src/main.ts", bunExecutablePath: "/b/bun")
      == AgentHarnessLaunchCommand(executablePath: "/b/bun", arguments: ["run", "/repo/harness/src/main.ts"]), "a .ts entry point runs with bun run")

let backoffDelays = (1...8).map { AgentHarnessRestartBackoff.delaySeconds(forRestartAttemptNumber: $0) }
check(backoffDelays == [1, 2, 4, 8, 16, 30, 30, 30], "restart backoff doubles up to 30 s")
check(AgentHarnessRestartBackoff.delaySeconds(forRestartAttemptNumber: 0) == 1, "attempt 0 is treated as the first")
check(AgentHarnessRestartBackoff.delaySeconds(forRestartAttemptNumber: 500) == 30, "huge attempt numbers stay at 30 s")

// MARK: - Plan steps as the harness sends them

let harnessPlanEventJSON = #"{"seq":9,"ts":1,"job":"j","kind":"plan","steps":[{"text":"Find invoices","status":"done"},{"text":"Write PDF","status":"in_progress"}]}"#
if let decodedPlanEvent = try? JSONDecoder().decode(AgentHarnessEvent.self, from: Data(harnessPlanEventJSON.utf8)),
   case .plan(let decodedSteps) = decodedPlanEvent.kind {
    check(decodedSteps.map(\.title) == ["Find invoices", "Write PDF"], "plan steps decode the harness's text field")
    check(decodedSteps.first?.isCompleted == true && decodedSteps.last?.isInProgress == true, "plan step statuses decode")
} else {
    check(false, "plan event with text steps decodes")
}
let legacyPlanStepJSON = #"{"title":"Old step","status":"completed"}"#
check((try? JSONDecoder().decode(AgentHarnessPlanStep.self, from: Data(legacyPlanStepJSON.utf8)))?.title == "Old step", "legacy title plan steps still decode")
let reencodedPlanStep = try! JSONEncoder().encode(AgentHarnessPlanStep(title: "Round trip", status: "pending"))
check((try? JSONDecoder().decode(AgentHarnessPlanStep.self, from: reencodedPlanStep)) == AgentHarnessPlanStep(title: "Round trip", status: "pending"), "plan steps round-trip")

// MARK: - Skill catalog

check(AgentSkillCatalog.parseFrontmatter("---\nname: gmail\ndescription: \"Use for: mail\"\n---\nbody") == ["name": "gmail", "description": "Use for: mail"], "frontmatter parses quoted values containing colons")
check(AgentSkillCatalog.parseFrontmatter("name: gmail\n") == nil, "no opening fence is not frontmatter")
check(AgentSkillCatalog.parseFrontmatter("---\nname: gmail\n") == nil, "no closing fence is not frontmatter")
check(AgentSkillCatalog.isValidSkillName("google-docs") && !AgentSkillCatalog.isValidSkillName("-x") && !AgentSkillCatalog.isValidSkillName("Gmail") && !AgentSkillCatalog.isValidSkillName(String(repeating: "a", count: 65)), "skill name rule matches the harness")

let skillCatalogTestRootURL = FileManager.default.temporaryDirectory.appendingPathComponent("skill-catalog-\(UUID().uuidString)", isDirectory: true)
func writeTestSkill(_ folderURL: URL, folderName: String, fileContents: String) {
    let skillFolderURL = folderURL.appendingPathComponent(folderName, isDirectory: true)
    try! FileManager.default.createDirectory(at: skillFolderURL, withIntermediateDirectories: true)
    try! fileContents.write(to: skillFolderURL.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
}
let bundledTestSkillsURL = skillCatalogTestRootURL.appendingPathComponent("skills", isDirectory: true)
let userTestSkillsURL = skillCatalogTestRootURL.appendingPathComponent("user-skills", isDirectory: true)
writeTestSkill(bundledTestSkillsURL, folderName: "gmail", fileContents: "---\nname: gmail\ndescription: bundled mail\n---\nx")
writeTestSkill(bundledTestSkillsURL, folderName: "browser", fileContents: "---\nname: browser\ndescription: web\n---\nx")
writeTestSkill(bundledTestSkillsURL, folderName: "broken", fileContents: "no frontmatter")
writeTestSkill(bundledTestSkillsURL, folderName: "long", fileContents: "---\nname: long\ndescription: \(String(repeating: "d", count: 401))\n---\nx")
writeTestSkill(userTestSkillsURL, folderName: "my-gmail", fileContents: "---\nname: gmail\ndescription: my mail\n---\nx")
let discoveredTestSkills = AgentSkillCatalog.discoverSkills(bundledSkillsDirectoryURL: bundledTestSkillsURL, userSkillsDirectoryURL: userTestSkillsURL)
check(discoveredTestSkills.map(\.name) == ["browser", "gmail"], "catalog skips invalid skills and sorts by name")
check(discoveredTestSkills.last?.description == "my mail", "a user skill overrides the bundled skill of the same name")
check(discoveredTestSkills.last?.path.hasSuffix("/user-skills/my-gmail/SKILL.md") == true, "skill path points at the SKILL.md")
check(AgentSkillCatalog.discoverSkills(bundledSkillsDirectoryURL: skillCatalogTestRootURL.appendingPathComponent("missing"), userSkillsDirectoryURL: skillCatalogTestRootURL.appendingPathComponent("missing2")).isEmpty, "missing folders give no skills")
try? FileManager.default.removeItem(at: skillCatalogTestRootURL)

// MARK: - Summary

print("")
if failedCheckNames.isEmpty {
    print("agents: all \(passedCheckCount) checks passed")
    exit(0)
} else {
    print("agents: \(failedCheckNames.count) FAILED of \(passedCheckCount + failedCheckNames.count)")
    for failedCheckName in failedCheckNames {
        print("  - \(failedCheckName)")
    }
    exit(1)
}
