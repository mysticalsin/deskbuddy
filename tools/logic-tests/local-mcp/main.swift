// Standalone logic tests for the app's local MCP server and browser bridge:
// HTTP parsing (split reads, oversize, auth), JSON-RPC/MCP dispatch and
// errors, tools per endpoint, browser_poll (immediate vs timed, selection
// changes, sweep), command correlation, timeouts and error codes, turn
// metadata, upload path containment and chunking, screenshots, find_jobs /
// read_job, end-on-turn-end, and a live loopback smoke test of the server.
// Compiled with the app sources in sources.txt (see ../run.sh).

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

func json(_ jsonText: String) -> LocalMCPJSONValue {
    (try? LocalMCPJSONValue.parse(Data(jsonText.utf8))) ?? .null
}

func httpRequestBytes(method: String = "POST", path: String, headers: [String: String] = [:], body: String = "") -> Data {
    var requestText = "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
    for (headerName, headerValue) in headers.sorted(by: { $0.key < $1.key }) {
        requestText += "\(headerName): \(headerValue)\r\n"
    }
    requestText += "Content-Length: \(Data(body.utf8).count)\r\n\r\n"
    return Data(requestText.utf8) + Data(body.utf8)
}

func makeTemporaryFolder(_ folderName: String) -> URL {
    let folderURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("deskbuddy-local-mcp-tests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent(folderName, isDirectory: true)
    try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
    return folderURL
}

/// Polls `condition` every 5 ms on the main actor.
@MainActor
func waitUntil(timeoutSeconds: Double = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

func echoRegistry(toolNames: [String]) -> LocalMCPToolRegistry {
    LocalMCPToolRegistry(tools: toolNames.map { toolName in
        LocalMCPToolDefinition(
            name: toolName,
            description: "test tool \(toolName)",
            inputSchema: .object(["type": .string("object")]),
            handler: { toolArguments in
                if toolArguments["fail"]?.boolValue == true {
                    return .failure("it failed")
                }
                return .success(.object(["echo": toolArguments]))
            }
        )
    })
}

// MARK: - JSON value

print("JSON value")
check(json("{\"tabId\":812,\"x\":1.5}").serializedString() == "{\"tabId\":812,\"x\":1.5}", "whole numbers stay integers, fractions stay fractions")
check(json("true") == .bool(true) && json("1") == .number(1), "true decodes as bool and 1 as a number")
check(json("{\"a\":[null,\"s\",{\"b\":false}]}")["a"]?.arrayValue?.count == 3, "nested arrays and objects decode")
check(json("812").integerValue == 812 && json("1.5").integerValue == nil, "integerValue only for whole numbers")

// MARK: - HTTP parsing

print("HTTP parsing")
let initializeBody = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}"
let wholeRequestBytes = httpRequestBytes(path: "/mcp/host?x=1", headers: ["Authorization": "Bearer abc", "X-Thing": " spaced "], body: initializeBody)

if case .complete(let parsedRequest, let consumedByteCount) = LocalMCPHTTPRequestParser.parse(wholeRequestBytes) {
    check(parsedRequest.method == "POST" && parsedRequest.path == "/mcp/host", "method and path (query dropped)")
    check(parsedRequest.headerValue("AUTHORIZATION") == "Bearer abc" && parsedRequest.headerValue("x-thing") == "spaced", "headers are case-insensitive and trimmed")
    check(String(decoding: parsedRequest.body, as: UTF8.self) == initializeBody, "body is read by Content-Length")
    check(consumedByteCount == wholeRequestBytes.count, "consumed count covers the whole request")
    check(parsedRequest.wantsKeepAlive, "HTTP/1.1 keeps the connection alive by default")
} else {
    check(false, "a whole request parses")
}

var sawEarlyCompletion = false
for prefixLength in 0..<wholeRequestBytes.count {
    if case .complete = LocalMCPHTTPRequestParser.parse(wholeRequestBytes.prefix(prefixLength)) {
        sawEarlyCompletion = true
    }
}
check(!sawEarlyCompletion, "every strict prefix (split reads, byte by byte) needs more data")

let twoRequestsBytes = wholeRequestBytes + httpRequestBytes(path: "/mcp/agent/job-1", body: "{}")
if case .complete(_, let firstConsumedByteCount) = LocalMCPHTTPRequestParser.parse(twoRequestsBytes),
   case .complete(let secondRequest, _) = LocalMCPHTTPRequestParser.parse(Data(twoRequestsBytes.dropFirst(firstConsumedByteCount))) {
    check(secondRequest.path == "/mcp/agent/job-1", "bytes after the first request parse as the next request")
} else {
    check(false, "back-to-back requests parse")
}

let oversizeHeaderBytes = Data("POST /mcp/host HTTP/1.1\r\nContent-Length: \(8 * 1024 * 1024 + 1)\r\n\r\n".utf8)
check(LocalMCPHTTPRequestParser.parse(oversizeHeaderBytes) == .failure(statusCode: 413, message: "Request body is larger than 8 MB."), "a body over 8 MB is refused with 413 before it arrives")
let exactLimitHeaderBytes = Data("POST /mcp/host HTTP/1.1\r\nContent-Length: \(8 * 1024 * 1024)\r\n\r\n".utf8)
check(LocalMCPHTTPRequestParser.parse(exactLimitHeaderBytes) == .needsMoreData, "exactly 8 MB is allowed (waits for the body)")
if case .failure(let statusCode, _) = LocalMCPHTTPRequestParser.parse(Data("GARBAGE\r\n\r\n".utf8)) {
    check(statusCode == 400, "a malformed request line is 400")
} else { check(false, "a malformed request line fails") }
if case .failure(let statusCode, _) = LocalMCPHTTPRequestParser.parse(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) {
    check(statusCode == 411, "chunked bodies are refused with 411")
} else { check(false, "chunked bodies fail") }
if case .failure(let statusCode, _) = LocalMCPHTTPRequestParser.parse(Data(repeating: 0x41, count: 70 * 1024)) {
    check(statusCode == 431, "endless headers are refused with 431")
} else { check(false, "endless headers fail") }
if case .complete(let closingRequest, _) = LocalMCPHTTPRequestParser.parse(Data("POST /mcp/host HTTP/1.1\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)) {
    check(!closingRequest.wantsKeepAlive, "Connection: close is honoured")
} else { check(false, "a request with Connection: close parses") }

let serializedResponse = String(decoding: LocalMCPHTTPResponse.json(Data("{}".utf8)).serialized(keepAlive: false), as: UTF8.self)
check(serializedResponse.hasPrefix("HTTP/1.1 200 OK\r\n") && serializedResponse.contains("Content-Length: 2\r\n")
      && serializedResponse.contains("Content-Type: application/json\r\n") && serializedResponse.contains("Connection: close\r\n")
      && serializedResponse.hasSuffix("\r\n\r\n{}"), "responses carry status, content type, length and body")

// MARK: - Bearer auth

print("Bearer auth")
let expectedToken = String(repeating: "ab", count: 32)
check(LocalMCPBearerAuthorization.isAuthorized(authorizationHeaderValue: "Bearer \(expectedToken)", expectedToken: expectedToken), "the right token is accepted")
check(LocalMCPBearerAuthorization.isAuthorized(authorizationHeaderValue: "bearer \(expectedToken)", expectedToken: expectedToken), "the scheme is case-insensitive")
check(!LocalMCPBearerAuthorization.isAuthorized(authorizationHeaderValue: "Bearer " + String(repeating: "ab", count: 31) + "ac", expectedToken: expectedToken), "a wrong token of the same length is refused")
check(!LocalMCPBearerAuthorization.isAuthorized(authorizationHeaderValue: "Bearer " + String(expectedToken.dropLast()), expectedToken: expectedToken), "a prefix of the token is refused")
check(!LocalMCPBearerAuthorization.isAuthorized(authorizationHeaderValue: "Bearer \(expectedToken)x", expectedToken: expectedToken), "a longer token is refused")
check(!LocalMCPBearerAuthorization.isAuthorized(authorizationHeaderValue: nil, expectedToken: expectedToken), "no header is refused")
check(!LocalMCPBearerAuthorization.isAuthorized(authorizationHeaderValue: "Basic \(expectedToken)", expectedToken: expectedToken), "another scheme is refused")
check(!LocalMCPBearerAuthorization.isAuthorized(authorizationHeaderValue: "Bearer ", expectedToken: ""), "an empty expected token never matches")
check(LocalMCPServer.makeRandomBearerToken().count == 64 && LocalMCPServer.makeRandomBearerToken() != LocalMCPServer.makeRandomBearerToken(), "tokens are 64 hex characters and fresh each time")

// MARK: - Routing and dispatch

print("Routing and dispatch")
let routerToken = "test-token"
let hostRegistry = echoRegistry(toolNames: ["browser_poll", "browser_reply"])
let agentRegistry = echoRegistry(toolNames: ["browser", "find_jobs", "read_job"])
let registryForEndpoint: @Sendable (LocalMCPEndpoint) async -> LocalMCPToolRegistry? = { endpoint in
    switch endpoint {
    case .host: return hostRegistry
    case .agent(let jobID): return jobID == "job-1" ? agentRegistry : nil
    }
}

func route(_ requestBytes: Data) async -> LocalMCPHTTPResponse {
    guard case .complete(let request, _) = LocalMCPHTTPRequestParser.parse(requestBytes) else {
        return LocalMCPHTTPResponse(statusCode: 0)
    }
    return await LocalMCPRequestRouter.response(for: request, expectedBearerToken: routerToken, serverVersion: "9.9", toolRegistryForEndpoint: registryForEndpoint)
}

func rpcBody(_ method: String, id: String = "1", params: String? = nil) -> String {
    let paramsPart = params.map { ",\"params\":\($0)" } ?? ""
    return "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"\(method)\"\(paramsPart)}"
}

func rpc(_ path: String, _ body: String, token: String? = routerToken) async -> (status: Int, body: LocalMCPJSONValue) {
    var headers: [String: String] = [:]
    if let token { headers["Authorization"] = "Bearer \(token)" }
    let response = await route(httpRequestBytes(path: path, headers: headers, body: body))
    return (response.statusCode, (try? LocalMCPJSONValue.parse(response.body)) ?? .null)
}

check(await rpc("/mcp/host", rpcBody("ping"), token: nil).status == 401, "no token → 401")
check(await rpc("/mcp/host", rpcBody("ping"), token: "nope").status == 401, "wrong token → 401")
check(await rpc("/mcp/elsewhere", rpcBody("ping")).status == 404, "unknown path → 404")
check(await rpc("/mcp/agent/../host", rpcBody("ping")).status == 404, "a job id with path tricks → 404")
check(await rpc("/mcp/agent/job-unknown", rpcBody("ping")).status == 404, "an unknown job's endpoint → 404")
check(await route(httpRequestBytes(method: "GET", path: "/mcp/host", headers: ["Authorization": "Bearer \(routerToken)"])).statusCode == 405, "GET → 405 (no server-sent stream)")

let initializeReply = await rpc("/mcp/host", rpcBody("initialize", params: "{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"1\"}}"))
check(initializeReply.status == 200, "initialize → 200")
check(initializeReply.body["result"]?["protocolVersion"]?.stringValue == "2025-06-18", "initialize returns protocol 2025-06-18")
check(initializeReply.body["result"]?["capabilities"]?["tools"] == .object([:]), "initialize advertises tools")
check(initializeReply.body["result"]?["serverInfo"]?["name"]?.stringValue == "deskbuddy"
      && initializeReply.body["result"]?["serverInfo"]?["version"]?.stringValue == "9.9", "initialize names the server deskbuddy with its version")
check(initializeReply.body["id"] == .number(1) && initializeReply.body["jsonrpc"]?.stringValue == "2.0", "the numeric id is echoed")

let initializedNotification = await route(httpRequestBytes(path: "/mcp/host", headers: ["Authorization": "Bearer \(routerToken)"], body: "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"))
check(initializedNotification.statusCode == 202 && initializedNotification.body.isEmpty, "notifications/initialized → 202, empty body")

let pingReply = await rpc("/mcp/agent/job-1", rpcBody("ping", id: "\"abc\""))
check(pingReply.body["result"] == .object([:]) && pingReply.body["id"] == .string("abc"), "ping → {} with the string id echoed")

let hostToolNames = (await rpc("/mcp/host", rpcBody("tools/list"))).body["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
let agentToolNames = (await rpc("/mcp/agent/job-1", rpcBody("tools/list"))).body["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
check(hostToolNames == ["browser_poll", "browser_reply"], "the host endpoint lists only the host tools")
check(agentToolNames == ["browser", "find_jobs", "read_job"], "the agent endpoint lists browser, find_jobs, read_job")

check((await rpc("/mcp/host", rpcBody("resources/list"))).body["error"]?["code"] == .number(-32601), "unknown method → -32601")
let parseErrorReply = await rpc("/mcp/host", "{not json")
check(parseErrorReply.status == 200 && parseErrorReply.body["error"]?["code"] == .number(-32700) && parseErrorReply.body["id"] == .null, "bad JSON → -32700 with id null")
check((await rpc("/mcp/host", "[\(rpcBody("ping"))]")).body["error"]?["code"] == .number(-32600), "a batch array → -32600")
check((await rpc("/mcp/host", "{\"jsonrpc\":\"2.0\",\"id\":3}")).body["error"]?["code"] == .number(-32600), "no method → -32600")
check((await rpc("/mcp/host", rpcBody("tools/call", params: "{\"name\":\"browser\"}"))).body["error"]?["code"] == .number(-32602), "calling a tool the endpoint lacks → -32602")
check((await rpc("/mcp/host", rpcBody("tools/call", params: "{}"))).body["error"]?["code"] == .number(-32602), "tools/call without a name → -32602")
check((await rpc("/mcp/host", rpcBody("tools/call", params: "{\"name\":\"browser_poll\",\"arguments\":[1]}"))).body["error"]?["code"] == .number(-32602), "non-object arguments → -32602")

let toolCallReply = await rpc("/mcp/host", rpcBody("tools/call", params: "{\"name\":\"browser_poll\",\"arguments\":{\"profileId\":\"p\"}}"))
let toolCallResult = toolCallReply.body["result"]
check(toolCallResult?["isError"] == .bool(false), "a tool success has isError false")
check(toolCallResult?["structuredContent"]?["echo"]?["profileId"]?.stringValue == "p", "structuredContent holds the result object")
check(toolCallResult?["content"]?.arrayValue?.first?["type"]?.stringValue == "text"
      && json(toolCallResult?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "") == toolCallResult?["structuredContent"], "the text content is the result as a JSON string")
let toolFailureResult = (await rpc("/mcp/host", rpcBody("tools/call", params: "{\"name\":\"browser_poll\",\"arguments\":{\"fail\":true}}"))).body["result"]
check(toolFailureResult?["isError"] == .bool(true) && toolFailureResult?["content"]?.arrayValue?.first?["text"]?.stringValue == "it failed", "a tool failure is a normal result with isError true and the message")
check((await rpc("/mcp/host", "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}")).status == 202, "a client response (result, no method) → 202")

// MARK: - Bridge core (pure)

print("Bridge core")
let coreStartDate = Date(timeIntervalSince1970: 1_800_000_000)
var bridgeCore = BrowserBridgeCore(selectedProfileID: nil)
let firstPollRegistration = bridgeCore.registerPoll(profileID: "profile-A", now: coreStartDate)
check(firstPollRegistration.didAutoSelect && firstPollRegistration.isSelected && bridgeCore.selectedProfileID == "profile-A", "the first profile to poll is selected")
check(bridgeCore.consumeSweepIfDue(profileID: "profile-A") && !bridgeCore.consumeSweepIfDue(profileID: "profile-A"), "a newly connected profile is due one sweep")
check(bridgeCore.hasPendingResponse(profileID: "profile-A"), "the first poll answers at once (selected changed from unknown)")
check(bridgeCore.takePollResponse(profileID: "profile-A").isSelected, "and says selected: true")
_ = bridgeCore.registerPoll(profileID: "profile-A", now: coreStartDate.addingTimeInterval(1))
check(!bridgeCore.hasPendingResponse(profileID: "profile-A"), "a later poll with nothing queued waits")
let secondProfileRegistration = bridgeCore.registerPoll(profileID: "profile-B", now: coreStartDate.addingTimeInterval(2))
check(!secondProfileRegistration.isSelected && !secondProfileRegistration.didAutoSelect, "a second profile is not selected")
check(bridgeCore.hasPendingResponse(profileID: "profile-B") && !bridgeCore.takePollResponse(profileID: "profile-B").isSelected, "its first poll answers at once with selected: false")
check(!bridgeCore.hasPendingResponse(profileID: "profile-B"), "then it waits")
check(bridgeCore.enqueueForSelectedProfile(json("{\"type\":\"command\",\"id\":\"c1\"}")), "commands queue for the selected profile")
check(bridgeCore.hasPendingResponse(profileID: "profile-A") && !bridgeCore.hasPendingResponse(profileID: "profile-B"), "only the selected profile has something to collect")
check(bridgeCore.removeQueuedCommand(commandID: "c1") && !bridgeCore.removeQueuedCommand(commandID: "c1"), "an undelivered command can be taken back once")
_ = bridgeCore.enqueueForSelectedProfile(json("{\"type\":\"command\",\"id\":\"c2\"}"))
let droppedOnSelection = bridgeCore.selectProfile("profile-B")
check(droppedOnSelection.count == 1 && droppedOnSelection.first?["id"]?.stringValue == "c2", "switching profiles drops the old profile's queue")
check(bridgeCore.hasPendingResponse(profileID: "profile-A") && !bridgeCore.takePollResponse(profileID: "profile-A").isSelected, "the old profile is told selected: false")
check(bridgeCore.hasPendingResponse(profileID: "profile-B") && bridgeCore.takePollResponse(profileID: "profile-B").isSelected, "the new profile is told selected: true")
check(bridgeCore.consumeSweepIfDue(profileID: "profile-B"), "the newly selected profile is due a sweep")
check(bridgeCore.isExtensionConnected(now: coreStartDate.addingTimeInterval(36)), "connected while the selected profile polled within 35 s")
check(!bridgeCore.isExtensionConnected(now: coreStartDate.addingTimeInterval(38)), "not connected 36 s after its last poll")
_ = bridgeCore.registerPoll(profileID: "profile-B", now: coreStartDate.addingTimeInterval(100))
check(bridgeCore.consumeSweepIfDue(profileID: "profile-B"), "a reconnect after going stale is due a sweep")
check(bridgeCore.profileStatuses(now: coreStartDate.addingTimeInterval(100)).map(\.profileID) == ["profile-B", "profile-A"], "profiles list most recent first")

// MARK: - Turn tracker (pure)

print("Turn tracker")
var turnTracker = BrowserTurnTracker()
check(turnTracker.taskID(forJobID: "job-7", turnNumber: 1) == "job-7/1", "task id is <jobId>/<turnNumber>")
check(turnTracker.taskID(forJobID: "job-7", turnNumber: 1) == "job-7/1", "the same turn keeps its task id")
check(turnTracker.turnEnded(jobID: "job-7") == nil, "a turn that never used the browser sends no end")
check(turnTracker.taskID(forJobID: "job-7", turnNumber: 1) == "job-7/2", "a repeated turn number moves past the ended id")
turnTracker.markBrowserUsed(jobID: "job-7", taskID: "job-7/2")
check(turnTracker.liveTaskIDs == ["job-7/2"], "a turn using the browser is live")
check(turnTracker.turnEnded(jobID: "job-7") == "job-7/2", "a turn that used the browser is ended at turn end")
check(turnTracker.liveTaskIDs.isEmpty, "and is no longer live")
let timedOutTaskID = turnTracker.taskID(forJobID: "job-8", turnNumber: 3)
turnTracker.markBrowserUsed(jobID: "job-8", taskID: timedOutTaskID)
turnTracker.markEnded(taskID: timedOutTaskID, reason: "timeout")
check(turnTracker.stopReason(taskID: timedOutTaskID) == "timeout", "an ended task remembers why")
check(turnTracker.turnEnded(jobID: "job-8") == nil, "a task already ended by a timeout gets no second end")
turnTracker.markBrowserUsed(jobID: "job-9", taskID: turnTracker.taskID(forJobID: "job-9", turnNumber: 1))
check(turnTracker.stopAllBrowserUsingTasks(reason: "user") == ["job-9/1"] && turnTracker.stopReason(taskID: "job-9/1") == "user", "Stop in Chrome stops every live turn")
check(turnTracker.taskID(forJobID: "job-1", turnNumber: 1) == "job-1/1" && turnTracker.taskID(forJobID: "job-10", turnNumber: 1) == "job-10/1", "job ids that share a prefix don't collide")

// MARK: - Browser tool logic (pure)

print("Browser tool logic")
if case .valid(let operation, let parameters) = BrowserAgentToolLogic.validate(arguments: json("{\"operation\":\"click\",\"tabId\":5,\"ref\":\"e3\"}")) {
    check(operation == "click" && parameters["tabId"] == .number(5) && parameters["operation"] == nil, "a valid call splits into operation and parameters")
} else { check(false, "click validates") }
for appOnlyOperation in ["sweep", "end", "show", "stage_file", "upload_approval", "nonsense"] {
    if case .invalid = BrowserAgentToolLogic.validate(arguments: json("{\"operation\":\"\(appOnlyOperation)\"}")) {
        check(true, "\(appOnlyOperation) is not offered to the model")
    } else { check(false, "\(appOnlyOperation) is not offered to the model") }
}
if case .invalid = BrowserAgentToolLogic.validate(arguments: json("{\"tabId\":1}")) { check(true, "a call without operation is refused") } else { check(false, "a call without operation is refused") }
if case .invalid = BrowserAgentToolLogic.validate(arguments: json("{\"operation\":\"batch\",\"steps\":[{\"operation\":\"click\",\"ref\":\"e1\"},{\"operation\":\"upload\",\"paths\":[\"/x\"]}]}")) {
    check(true, "a batch with an upload step is refused before anything runs")
} else { check(false, "a batch with an upload step is refused before anything runs") }
if case .invalid = BrowserAgentToolLogic.validate(arguments: json("{\"operation\":\"upload\",\"tabId\":1,\"ref\":\"e1\"}")) { check(true, "upload without paths is refused") } else { check(false, "upload without paths is refused") }

let filledCommand = BrowserAgentToolLogic.makeCommand(
    commandID: "c9",
    operation: "open",
    parameters: json("{\"url\":\"https://example.com\",\"task\":\"other/9\",\"owner\":\"other\",\"say\":\"evil\",\"cursorColor\":\"#000000\",\"deadline\":1,\"type\":\"stop\",\"id\":\"x\"}").objectValue ?? [:],
    taskID: "job-1/2",
    jobID: "job-1",
    jobContext: BrowserJobContext(title: "Weekly groceries", turnNumber: 2, latestProgressLine: "  Opening the store  ", workspaceURL: URL(fileURLWithPath: "/tmp"))
)
check(filledCommand["type"]?.stringValue == "command" && filledCommand["id"]?.stringValue == "c9" && filledCommand["operation"]?.stringValue == "open", "the envelope is type command with our id")
check(filledCommand["task"]?.stringValue == "job-1/2" && filledCommand["owner"]?.stringValue == "job-1", "task and owner come from the job, not the model")
check(filledCommand["groupTitle"]?.stringValue == "Weekly groceries" && filledCommand["cursorColor"]?.stringValue == "#3380FF", "group title is the job title and the cursor is #3380FF")
check(filledCommand["say"]?.stringValue == "Opening the store", "say is the trimmed latest progress line")
check(filledCommand["deadline"] == nil && filledCommand["url"]?.stringValue == "https://example.com", "internal fields are dropped and op params kept")
let commandWithoutProgress = BrowserAgentToolLogic.makeCommand(commandID: "c1", operation: "tabs", parameters: [:], taskID: "j/1", jobID: "j", jobContext: BrowserJobContext(title: "T", turnNumber: 1, latestProgressLine: nil, workspaceURL: URL(fileURLWithPath: "/tmp")))
check(commandWithoutProgress["say"] == nil, "no progress line → no say")

check(BrowserAgentToolLogic.timeoutSeconds(forOperation: "click") == 25 && BrowserAgentToolLogic.timeoutSeconds(forOperation: "batch") == 45
      && BrowserAgentToolLogic.timeoutSeconds(forOperation: "wait_for") == 45 && BrowserAgentToolLogic.timeoutSeconds(forOperation: "download") == 60, "per-op timeouts are 25/45/45/60 s")

let classificationCases: [(String, String?)] = [
    ("Stale or unknown reference. Take a new snapshot.", "stale_ref"),
    ("Step 2 (click) failed: The page changed after an earlier step, so this reference no longer applies.", "stale_ref"),
    ("The page did not respond in time (it may be a sleeping background tab). Nothing was changed; …", "read_timeout"),
    ("The batch ran out of time before step 3.", "action_timeout"),
    ("The page is still loading. Wait and retry.", "page_loading"),
    ("The page is navigating. Retry.", "page_loading"),
    ("Element is not clickable.", "not_clickable"),
    ("Element is obscured by dialog \"Cookies\". Retry the click with dismiss:true…", "not_clickable"),
    ("Browser access stopped for this turn: the user pressed Stop. …", "access_stopped"),
    ("Debugger is not attached to the tab with id: 4.", "chrome_detached"),
    ("No tab with id: 812.", "tab_closed"),
    (BrowserAgentToolLogic.notConnectedMessage, "not_connected"),
    ("No option matches. Options: a, b", nil),
]
for (errorMessage, expectedCode) in classificationCases {
    check(BrowserAgentToolLogic.errorCode(forMessage: errorMessage) == expectedCode, "classifies \"\(errorMessage.prefix(40))…\" as \(expectedCode ?? "nothing")")
}
let classifiedResult = BrowserAgentToolLogic.classifiedFailure("Stale or unknown reference. Take a new snapshot.")
check(classifiedResult.isError && classifiedResult.firstText == "Stale or unknown reference. Take a new snapshot. [code: stale_ref]"
      && classifiedResult.structuredContent?["code"]?.stringValue == "stale_ref", "a classified failure keeps the message prefix and adds the code")
check(BrowserAgentToolLogic.errorCode(forMessage: BrowserAgentToolLogic.timeoutMessage(operation: "click", timeoutSeconds: 25)) == "action_timeout"
      && BrowserAgentToolLogic.errorCode(forMessage: BrowserAgentToolLogic.timeoutMessage(operation: "snapshot", timeoutSeconds: 25)) == "read_timeout", "app timeouts classify as action or read timeouts")

// Chunking math.
let chunkSize = BrowserAgentToolLogic.maximumStageChunkByteCount
check(chunkSize == 512 * 1024, "chunks are 512 KiB decoded")
check(BrowserAgentToolLogic.chunkRanges(byteCount: 0) == [0..<0], "an empty file is one empty chunk")
check(BrowserAgentToolLogic.chunkRanges(byteCount: chunkSize) == [0..<chunkSize], "exactly one chunk's worth is one chunk")
check(BrowserAgentToolLogic.chunkRanges(byteCount: chunkSize + 1) == [0..<chunkSize, chunkSize..<(chunkSize + 1)], "one byte more spills into a second chunk")
let largeFileRanges = BrowserAgentToolLogic.chunkRanges(byteCount: 3 * chunkSize / 2 + 7)
check(largeFileRanges.count == 2 && largeFileRanges.map(\.count).reduce(0, +) == 3 * chunkSize / 2 + 7 && largeFileRanges.last?.upperBound == 3 * chunkSize / 2 + 7, "chunks cover the file exactly, in order")
check(((chunkSize + 2) / 3) * 4 < 1_000_000, "a full chunk's base64 stays under Chrome's 1 MB host→extension limit")

// Upload path containment.
let workspaceURL = makeTemporaryFolder("workspace")
let outsideFolderURL = workspaceURL.deletingLastPathComponent().appendingPathComponent("outside", isDirectory: true)
try? FileManager.default.createDirectory(at: outsideFolderURL, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: workspaceURL.appendingPathComponent("output"), withIntermediateDirectories: true)
let insideFileURL = workspaceURL.appendingPathComponent("output/report.pdf")
try? Data("%PDF-1.4 fake".utf8).write(to: insideFileURL)
let outsideFileURL = outsideFolderURL.appendingPathComponent("secret.txt")
try? Data("secret".utf8).write(to: outsideFileURL)
try? FileManager.default.createSymbolicLink(at: workspaceURL.appendingPathComponent("escape.txt"), withDestinationURL: outsideFileURL)
try? FileManager.default.createSymbolicLink(at: workspaceURL.appendingPathComponent("linked-folder"), withDestinationURL: outsideFolderURL)
try? Data("machine x".utf8).write(to: workspaceURL.appendingPathComponent(".netrc"))

func uploadCheck(_ paths: [String]) -> BrowserAgentToolLogic.UploadPathCheck {
    BrowserAgentToolLogic.checkUploadPaths(paths, workspaceURL: workspaceURL)
}
if case .allowed(let allowedFiles) = uploadCheck([insideFileURL.path]) {
    check(allowedFiles.count == 1 && allowedFiles[0].fileName == "report.pdf" && allowedFiles[0].byteCount == 13 && allowedFiles[0].mimeType == "application/pdf", "a file inside the workspace is allowed with name, size and MIME type")
} else { check(false, "a file inside the workspace is allowed") }
func isRefused(_ uploadPathCheck: BrowserAgentToolLogic.UploadPathCheck) -> Bool {
    if case .refused = uploadPathCheck { return true }
    return false
}
check(isRefused(uploadCheck([outsideFileURL.path])), "a file outside the workspace is refused")
check(isRefused(uploadCheck([workspaceURL.path + "/../outside/secret.txt"])), "a .. escape is refused")
check(isRefused(uploadCheck([workspaceURL.appendingPathComponent("escape.txt").path])), "a symlink inside the workspace pointing outside is refused")
check(isRefused(uploadCheck([workspaceURL.appendingPathComponent("linked-folder/secret.txt").path])), "a path through a symlinked folder is refused")
check(isRefused(uploadCheck(["output/report.pdf"])), "a relative path is refused")
check(isRefused(uploadCheck([workspaceURL.appendingPathComponent("output").path])), "a folder is refused")
check(isRefused(uploadCheck([workspaceURL.appendingPathComponent("missing.txt").path])), "a missing file is refused")
check(isRefused(uploadCheck([workspaceURL.appendingPathComponent(".netrc").path])), "a credentials file is refused even inside the workspace")
check(isRefused(uploadCheck(Array(repeating: insideFileURL.path, count: 11))), "more than 10 files are refused")
check(isRefused(uploadCheck([workspaceURL.path + "-sibling/x.txt"])), "a sibling folder sharing the workspace name prefix is refused")

// Screenshot parsing.
let screenshotResult = json("{\"imageUrl\":\"data:image/jpeg;base64,/9j/AAAA\",\"width\":800,\"height\":600,\"url\":\"https://example.com/\"}")
if let screenshotParts = BrowserAgentToolLogic.screenshotParts(fromResult: screenshotResult) {
    check(screenshotParts.base64JPEG == "/9j/AAAA" && screenshotParts.mimeType == "image/jpeg", "the data URL splits into base64 and MIME type")
    check(screenshotParts.resultWithoutImage["imageUrl"] == nil && screenshotParts.resultWithoutImage["width"] == .number(800), "the structured result drops the data URL and keeps the size")
} else { check(false, "a screenshot result parses") }
check(BrowserAgentToolLogic.screenshotParts(fromResult: json("{\"width\":1}")) == nil, "a result without imageUrl isn't a screenshot")
let takenFileNames: Set<String> = ["screenshot-20261210-171405.jpg"]
var screenshotCalendar = Calendar(identifier: .gregorian)
screenshotCalendar.timeZone = .current
let screenshotDate = screenshotCalendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 17, minute: 14, second: 5))!
check(BrowserAgentToolLogic.screenshotFileURL(outputFolderURL: URL(fileURLWithPath: "/o"), date: screenshotDate, fileExists: { takenFileNames.contains($0.lastPathComponent) }).lastPathComponent == "screenshot-20261210-171405-2.jpg", "a taken screenshot name gets a -2 suffix")

// MARK: - Job tools

print("Job tools")
let jobsFolderURL = makeTemporaryFolder("jobs")
func makeJobRecord(_ jobID: String, title: String, task: String, createdAtOffset: TimeInterval, finished: Bool = false) -> LocalMCPJobRecord {
    LocalMCPJobRecord(
        id: jobID,
        title: title,
        status: finished ? "done" : "running",
        task: task,
        createdAt: Date(timeIntervalSince1970: 1_800_000_000 + createdAtOffset),
        finishedAt: finished ? Date(timeIntervalSince1970: 1_800_000_100 + createdAtOffset) : nil,
        plan: [LocalMCPJobRecord.PlanStep(text: "Search", status: "completed"), LocalMCPJobRecord.PlanStep(text: "Write", status: "pending")],
        workspaceURL: jobsFolderURL.appendingPathComponent(jobID, isDirectory: true)
    )
}
let jobRecords = [
    makeJobRecord("job-a", title: "Research flights", task: "Find flights to Lisbon", createdAtOffset: 10, finished: true),
    makeJobRecord("job-b", title: "Draft newsletter", task: "Write the December newsletter about Lisbon", createdAtOffset: 30),
    makeJobRecord("job-c", title: "Compare laptops", task: "Compare three laptops", createdAtOffset: 20, finished: true),
]
let allJobsResult = LocalMCPJobTools.findJobs(arguments: .object([:]), jobRecords: jobRecords)
check(allJobsResult.structuredContent?["jobs"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["job-b", "job-c", "job-a"], "find_jobs lists newest first")
let lisbonJobs = LocalMCPJobTools.findJobs(arguments: json("{\"query\":\"LISBON\"}"), jobRecords: jobRecords)
check(lisbonJobs.structuredContent?["jobs"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["job-b", "job-a"], "the query matches title or task, case-insensitively")
check(LocalMCPJobTools.findJobs(arguments: json("{\"query\":\"laptop\",\"limit\":1}"), jobRecords: jobRecords).structuredContent?["jobs"]?.arrayValue?.count == 1, "limit caps the list")
check(LocalMCPJobTools.findJobs(arguments: json("{\"limit\":500}"), jobRecords: Array(repeating: jobRecords[0], count: 80)).structuredContent?["jobs"]?.arrayValue?.count == 50, "limit is capped at 50")
check(LocalMCPJobTools.findJobs(arguments: json("{\"limit\":0}"), jobRecords: jobRecords).isError, "limit 0 is refused")
let firstListedJob = allJobsResult.structuredContent?["jobs"]?.arrayValue?.first
check(firstListedJob?["finishedAt"] == nil && firstListedJob?["createdAt"]?.stringValue?.hasSuffix("Z") == true && firstListedJob?["title"]?.stringValue == "Draft newsletter", "a running job has no finishedAt; dates are ISO 8601")
check(allJobsResult.structuredContent?["jobs"]?.arrayValue?.last?["finishedAt"]?.stringValue != nil, "a finished job has finishedAt")

let jobAWorkspaceURL = jobsFolderURL.appendingPathComponent("job-a", isDirectory: true)
try? FileManager.default.createDirectory(at: jobAWorkspaceURL.appendingPathComponent("output/charts"), withIntermediateDirectories: true)
try? Data("# Flights\nCheapest is TAP.".utf8).write(to: jobAWorkspaceURL.appendingPathComponent("report.md"))
try? Data("a,b".utf8).write(to: jobAWorkspaceURL.appendingPathComponent("output/flights.csv"))
try? Data("png".utf8).write(to: jobAWorkspaceURL.appendingPathComponent("output/charts/prices.png"))
try? Data("hidden".utf8).write(to: jobAWorkspaceURL.appendingPathComponent("output/.DS_Store"))
let readJobResult = LocalMCPJobTools.readJob(arguments: json("{\"job\":\"job-a\"}"), jobRecords: jobRecords)
let readJobObject = readJobResult.structuredContent
check(!readJobResult.isError && readJobObject?["id"]?.stringValue == "job-a" && readJobObject?["task"]?.stringValue == "Find flights to Lisbon" && readJobObject?["status"]?.stringValue == "done", "read_job returns id, task and status")
check(readJobObject?["report"]?.stringValue == "# Flights\nCheapest is TAP.", "read_job includes report.md")
check(readJobObject?["outputFiles"]?.arrayValue?.compactMap(\.stringValue) == ["output/charts/prices.png", "output/flights.csv"], "outputFiles are workspace-relative, recursive, sorted, hidden files skipped")
check(readJobObject?["plan"]?.arrayValue?.first == json("{\"text\":\"Search\",\"status\":\"completed\"}"), "plan steps are {text, status}")
check(readJobObject?["workspace"]?.stringValue == jobAWorkspaceURL.path, "workspace is the absolute path")
let jobWithoutReport = LocalMCPJobTools.readJob(arguments: json("{\"job\":\"job-b\"}"), jobRecords: jobRecords).structuredContent
check(jobWithoutReport?["report"] == nil && jobWithoutReport?["outputFiles"] == .array([]), "no report.md → no report; no output → []")
check(LocalMCPJobTools.readJob(arguments: json("{\"job\":\"job-zzz\"}"), jobRecords: jobRecords).isError, "an unknown job is a tool error")
check(LocalMCPJobTools.readJob(arguments: .object([:]), jobRecords: jobRecords).isError, "read_job without job is a tool error")
try? Data(String(repeating: "x", count: 45_000).utf8).write(to: jobAWorkspaceURL.appendingPathComponent("report.md"))
let longReport = LocalMCPJobTools.readJob(arguments: json("{\"job\":\"job-a\"}"), jobRecords: jobRecords).structuredContent?["report"]?.stringValue ?? ""
check(longReport.hasPrefix(String(repeating: "x", count: 40_000)) && longReport.count < 40_100 && longReport.contains("longer"), "report.md is cut to 40 000 characters with a note")

// MARK: - AgentJob mapping

print("AgentJob mapping")
var mappedJob = AgentJob(id: "job-m", title: "Map me", prompt: "Map me please", workspaceURL: URL(fileURLWithPath: "/tmp/ws"), createdAt: Date(timeIntervalSince1970: 1_800_000_000))
check(DeskbuddyLocalMCP.turnNumber(for: mappedJob) == 1, "a new job is on turn 1")
mappedJob = mappedJob.apply(event: AgentHarnessEvent(sequenceNumber: 1, timestampMilliseconds: nil, jobID: "job-m", kind: .commentary(text: "Looking things up")))
mappedJob = mappedJob.apply(event: AgentHarnessEvent(sequenceNumber: 2, timestampMilliseconds: nil, jobID: "job-m", kind: .turnEnd(status: .done, errorMessage: nil)))
check(DeskbuddyLocalMCP.turnNumber(for: mappedJob) == 2, "after one turn_end the next turn is 2")
let mappedContext = DeskbuddyLocalMCP.browserJobContext(for: mappedJob)
check(mappedContext.title == "Map me" && mappedContext.latestProgressLine == "Looking things up" && mappedContext.workspaceURL.path == "/tmp/ws", "the browser context takes title, latest progress line and workspace")
let mappedRecord = DeskbuddyLocalMCP.jobRecord(for: mappedJob)
check(mappedRecord.status == "done" && mappedRecord.task == "Map me please" && mappedRecord.finishedAt != nil, "the job record takes status, task and finish time")

// MARK: - Bridge (async)

print("Bridge (async)")

@MainActor
func makeTestUserDefaults() -> UserDefaults {
    let suiteName = "deskbuddy-local-mcp-tests-\(UUID().uuidString)"
    let testUserDefaults = UserDefaults(suiteName: suiteName)!
    testUserDefaults.removePersistentDomain(forName: suiteName)
    return testUserDefaults
}

/// Simulates the native host + extension: long-polls the bridge and answers
/// each command with `responder` (nil = never answer).
@MainActor
final class FakeExtensionHost {
    let bridge: BrowserBridge
    let profileID: String
    var receivedMessages: [LocalMCPJSONValue] = []
    var responder: (LocalMCPJSONValue) -> LocalMCPJSONValue? = { _ in nil }
    private var pollingTask: Task<Void, Never>?

    init(bridge: BrowserBridge, profileID: String) {
        self.bridge = bridge
        self.profileID = profileID
    }

    var receivedCommands: [LocalMCPJSONValue] {
        receivedMessages.filter { $0["type"]?.stringValue == "command" }
    }

    func receivedCommands(operation: String) -> [LocalMCPJSONValue] {
        receivedCommands.filter { $0["operation"]?.stringValue == operation }
    }

    func start() {
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let pollResult = await self.bridge.poll(profileID: self.profileID, waitMilliseconds: 40)
                for message in pollResult["messages"]?.arrayValue ?? [] {
                    self.receivedMessages.append(message)
                    if let replyMessage = self.responder(message) {
                        self.bridge.reply(profileID: self.profileID, message: replyMessage)
                    }
                }
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
    }
}

func resultReply(to command: LocalMCPJSONValue, result: LocalMCPJSONValue) -> LocalMCPJSONValue {
    .object(["type": .string("result"), "id": command["id"] ?? .null, "result": result])
}

func errorReply(to command: LocalMCPJSONValue, error: String) -> LocalMCPJSONValue {
    .object(["type": .string("result"), "id": command["id"] ?? .null, "error": .string(error)])
}

let pollBridgeDefaults = makeTestUserDefaults()
let pollBridge = BrowserBridge(userDefaults: pollBridgeDefaults)
pollBridge.liveTaskIDsProvider = { ["job-live/4"] }
check(await pollBridge.sendCommand(operation: "tabs", taskID: nil, timeoutSeconds: 1) { _ in .object([:]) } == .failure(message: BrowserAgentToolLogic.notConnectedMessage), "a command before any poll fails as not connected")
check(pollBridge.statusResult()["connected"] == .bool(false) && pollBridge.statusResult()["message"]?.stringValue == BrowserAgentToolLogic.notConnectedMessage, "status says not connected")

let firstPollStart = Date()
let firstPoll = await pollBridge.poll(profileID: "profile-1", waitMilliseconds: 5000)
check(Date().timeIntervalSince(firstPollStart) < 0.5, "the first poll answers at once")
check(firstPoll["ready"] == json("{\"selected\":true,\"app\":true}"), "it carries ready {selected:true, app:true}")
let sweepMessage = firstPoll["messages"]?.arrayValue?.first
check(sweepMessage?["operation"]?.stringValue == "sweep" && sweepMessage?["running"] == json("[\"job-live/4\"]"), "the (re)connect sends a sweep with the live task ids")
check(pollBridge.selectedProfileID == "profile-1" && pollBridge.isExtensionConnected, "the first poller is selected and connected")

let timedPollStart = Date()
let timedPoll = await pollBridge.poll(profileID: "profile-1", waitMilliseconds: 150)
let timedPollDuration = Date().timeIntervalSince(timedPollStart)
check(timedPollDuration >= 0.13 && timedPollDuration < 1.5 && timedPoll["messages"] == .array([]), "with nothing queued the poll returns after waitMs with no messages")

// A waiting poll is woken by a command; the reply resolves the command.
let wokenPollTask = Task { await pollBridge.poll(profileID: "profile-1", waitMilliseconds: 5000) }
_ = await waitUntil { false } // let the poll register
let correlatedCommandTask = Task {
    await pollBridge.sendCommand(operation: "tabs", taskID: "job-1/1", timeoutSeconds: 5) { commandID in
        .object(["type": .string("command"), "id": .string(commandID), "operation": .string("tabs")])
    }
}
let wokenPollStart = Date()
let wokenPoll = await wokenPollTask.value
check(Date().timeIntervalSince(wokenPollStart) < 1, "a waiting poll answers as soon as a command is queued")
let deliveredCommand = wokenPoll["messages"]?.arrayValue?.first ?? .null
check(deliveredCommand["operation"]?.stringValue == "tabs" && deliveredCommand["id"]?.stringValue != nil, "the poll delivers the command with an id")
pollBridge.reply(profileID: "profile-1", message: resultReply(to: .object(["id": .string("c-unknown")]), result: .object([:])))
pollBridge.reply(profileID: "profile-1", message: resultReply(to: deliveredCommand, result: json("{\"tabs\":[],\"truncated\":false}")))
check(await correlatedCommandTask.value == .result(json("{\"tabs\":[],\"truncated\":false}")), "the result with the matching id resolves the command (an unknown id is ignored)")

let erroringCommandTask = Task {
    await pollBridge.sendCommand(operation: "click", taskID: "job-1/1", timeoutSeconds: 5) { commandID in
        .object(["type": .string("command"), "id": .string(commandID), "operation": .string("click")])
    }
}
let erroringPoll = await pollBridge.poll(profileID: "profile-1", waitMilliseconds: 2000)
let erroringCommand = erroringPoll["messages"]?.arrayValue?.first ?? .null
pollBridge.reply(profileID: "profile-1", message: errorReply(to: erroringCommand, error: "Element is not clickable."))
check(await erroringCommandTask.value == .failure(message: "Element is not clickable."), "an error reply resolves the command as a failure")

let timingOutStart = Date()
let timingOutOutcome = await pollBridge.sendCommand(operation: "snapshot", taskID: "job-1/1", timeoutSeconds: 0.1) { commandID in
    .object(["type": .string("command"), "id": .string(commandID), "operation": .string("snapshot")])
}
check(timingOutOutcome == .timedOut && Date().timeIntervalSince(timingOutStart) < 1, "an unanswered command times out")
check(pollBridge.queuedMessagesForSelectedProfile().isEmpty && pollBridge.pendingCommandCount == 0, "a timed-out command is taken back out of the queue")

// Selection change wakes the old profile's waiting poll with selected:false.
_ = await pollBridge.poll(profileID: "profile-2", waitMilliseconds: 0)
let oldProfilePollTask = Task { await pollBridge.poll(profileID: "profile-1", waitMilliseconds: 5000) }
_ = await waitUntil(timeoutSeconds: 0.05) { false }
let selectionChangeStart = Date()
pollBridge.selectProfile("profile-2")
let oldProfilePoll = await oldProfilePollTask.value
check(Date().timeIntervalSince(selectionChangeStart) < 1 && oldProfilePoll["ready"]?["selected"] == .bool(false), "selecting another profile wakes the old one's poll with selected:false")
check(pollBridge.selectedProfileID == "profile-2" && pollBridgeDefaults.string(forKey: "browserSelectedProfileID") == "profile-2", "the selection is published and stored in browserSelectedProfileID")
let newProfilePoll = await pollBridge.poll(profileID: "profile-2", waitMilliseconds: 0)
check(newProfilePoll["ready"]?["selected"] == .bool(true) && newProfilePoll["messages"]?.arrayValue?.first?["operation"]?.stringValue == "sweep", "the newly selected profile is told selected:true and gets a sweep")

let storedSelectionDefaults = makeTestUserDefaults()
storedSelectionDefaults.set("profile-stored", forKey: BrowserBridge.selectedProfileDefaultsKey)
let storedSelectionBridge = BrowserBridge(userDefaults: storedSelectionDefaults)
check(await storedSelectionBridge.poll(profileID: "profile-other", waitMilliseconds: 0)["ready"]?["selected"] == .bool(false), "a stored selection wins over auto-selecting the first poller")
let autoSelectDefaults = makeTestUserDefaults()
_ = await BrowserBridge(userDefaults: autoSelectDefaults).poll(profileID: "profile-auto", waitMilliseconds: 0)
check(autoSelectDefaults.string(forKey: BrowserBridge.selectedProfileDefaultsKey) == "profile-auto", "auto-selection is persisted to UserDefaults")

// Stop from Chrome and openApp.
let stopBridge = BrowserBridge(userDefaults: makeTestUserDefaults())
var openAppRequestCount = 0
var userStoppedTaskIDs: [String] = []
stopBridge.onOpenAppRequested = { openAppRequestCount += 1 }
stopBridge.onBrowserAccessStoppedByUser = { userStoppedTaskIDs = $0 }
_ = await stopBridge.poll(profileID: "profile-s", waitMilliseconds: 0)
stopBridge.markBrowserUsed(jobID: "job-s", taskID: stopBridge.taskID(forJobID: "job-s", turnNumber: 1))
let commandStoppedMidFlight = Task {
    await stopBridge.sendCommand(operation: "click", taskID: "job-s/1", timeoutSeconds: 5) { commandID in
        .object(["type": .string("command"), "id": .string(commandID), "operation": .string("click")])
    }
}
_ = await waitUntil { stopBridge.pendingCommandCount == 1 }
stopBridge.reply(profileID: "profile-other", message: json("{\"type\":\"stop\"}"))
check(stopBridge.pendingCommandCount == 1, "Stop from a profile that isn't selected changes nothing")
stopBridge.reply(profileID: "profile-s", message: json("{\"type\":\"stop\"}"))
if case .failure(let stopMessage) = await commandStoppedMidFlight.value {
    check(BrowserAgentToolLogic.errorCode(forMessage: stopMessage) == "access_stopped", "Stop in Chrome fails the turn's in-flight command as access_stopped")
} else { check(false, "Stop in Chrome fails the in-flight command") }
check(userStoppedTaskIDs == ["job-s/1"], "the stop callback names the stopped turns")
if case .failure(let laterMessage) = await stopBridge.sendCommand(operation: "tabs", taskID: "job-s/1", timeoutSeconds: 1, buildCommand: { _ in .object([:]) }) {
    check(BrowserAgentToolLogic.errorCode(forMessage: laterMessage) == "access_stopped", "later calls in the stopped turn fail fast as access_stopped")
} else { check(false, "later calls in the stopped turn fail") }
stopBridge.reply(profileID: "profile-s", message: json("{\"type\":\"openApp\"}"))
check(openAppRequestCount == 1, "openApp calls the open-app hook")

// MARK: - Browser agent tool

print("Browser agent tool")
let toolBridge = BrowserBridge(userDefaults: makeTestUserDefaults())
let toolWorkspaceURL = makeTemporaryFolder("tool-workspace")
try? FileManager.default.createDirectory(at: toolWorkspaceURL.appendingPathComponent("output"), withIntermediateDirectories: true)
var toolJobContexts: [String: BrowserJobContext] = [
    "job-1": BrowserJobContext(title: "Weekly groceries", turnNumber: 1, latestProgressLine: "Opening the store", workspaceURL: toolWorkspaceURL),
    "job-2": BrowserJobContext(title: "Other job", turnNumber: 1, latestProgressLine: nil, workspaceURL: toolWorkspaceURL),
]
let browserAgentTool = BrowserAgentTool(bridge: toolBridge, jobContextProvider: { toolJobContexts[$0] }, timeoutSecondsForOperation: { _ in 0.3 })

let disconnectedCall = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"tabs\"}"))
check(disconnectedCall.isError && disconnectedCall.structuredContent?["code"]?.stringValue == "not_connected"
      && disconnectedCall.firstText?.hasPrefix("Browser not connected: install the Deskbuddy extension and open it once.") == true, "a call with no extension fails as not_connected")
let statusWhileDisconnected = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"status\"}"))
check(!statusWhileDisconnected.isError && statusWhileDisconnected.structuredContent?["connected"] == .bool(false) && statusWhileDisconnected.structuredContent?["browsers"] == .array([]), "status is answered by the app even when disconnected")
check(toolBridge.liveBrowserTaskIDs.isEmpty, "a failed not-connected call doesn't mark the turn as using the browser")

let fakeExtension = FakeExtensionHost(bridge: toolBridge, profileID: "profile-tool")
var stagedChunks: [LocalMCPJSONValue] = []
fakeExtension.responder = { command in
    guard command["type"]?.stringValue == "command" else { return nil }
    switch command["operation"]?.stringValue {
    case "tabs": return resultReply(to: command, result: json("{\"tabs\":[{\"id\":1,\"title\":\"A\",\"url\":\"https://a.example/\"}],\"truncated\":false}"))
    case "click": return errorReply(to: command, error: "Stale or unknown reference. Take a new snapshot.")
    case "screenshot": return resultReply(to: command, result: json("{\"imageUrl\":\"data:image/jpeg;base64,\(Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString())\",\"width\":640,\"height\":480,\"url\":\"https://a.example/\"}"))
    case "stage_file":
        stagedChunks.append(command)
        return resultReply(to: command, result: .object(["stored": .integer((command["index"]?.integerValue ?? 0) + 1)]))
    case "upload": return resultReply(to: command, result: json("{\"done\":true,\"uploaded\":[\"big.bin\"]}"))
    case "snapshot": return nil // never answers: exercises the timeout
    default: return resultReply(to: command, result: .object([:]))
    }
}
fakeExtension.start()
_ = await waitUntil { toolBridge.isConnectedNow }

let tabsCall = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"tabs\",\"task\":\"job-2/9\",\"owner\":\"job-2\"}"))
check(!tabsCall.isError && tabsCall.structuredContent?["tabs"]?.arrayValue?.count == 1, "tabs returns the extension's result")
let sentTabsCommand = fakeExtension.receivedCommands(operation: "tabs").last ?? .null
check(sentTabsCommand["task"]?.stringValue == "job-1/1" && sentTabsCommand["owner"]?.stringValue == "job-1", "the command carries this job's task and owner, whatever the model sent")
check(sentTabsCommand["groupTitle"]?.stringValue == "Weekly groceries" && sentTabsCommand["say"]?.stringValue == "Opening the store" && sentTabsCommand["cursorColor"]?.stringValue == "#3380FF", "group title, say and cursor colour are filled in")
check(fakeExtension.receivedCommands(operation: "sweep").count == 1, "connecting sent one sweep")

let staleClick = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"click\",\"tabId\":1,\"ref\":\"e9\"}"))
check(staleClick.isError && staleClick.structuredContent?["code"]?.stringValue == "stale_ref" && staleClick.firstText?.hasPrefix("Stale or unknown reference.") == true, "an extension error comes back classified with its prefix intact")

let unsupportedCall = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"sweep\",\"running\":[]}"))
check(unsupportedCall.isError && fakeExtension.receivedCommands(operation: "sweep").count == 1, "the model can't send a sweep")
check(await browserAgentTool.handle(jobID: "job-unknown", arguments: json("{\"operation\":\"tabs\"}")).isError, "an unknown job gets a tool error")

// Screenshot: image content, and save:true writes into output/.
let screenshotCall = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"screenshot\",\"tabId\":1,\"save\":true}"))
let screenshotImageItems = screenshotCall.content.filter { if case .image = $0 { return true } else { return false } }
check(!screenshotCall.isError && screenshotImageItems == [.image(base64Data: Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString(), mimeType: "image/jpeg")], "a screenshot returns MCP image content")
check(screenshotCall.structuredContent?["width"] == .number(640) && screenshotCall.structuredContent?["imageUrl"] == nil, "the structured result keeps width/height and drops the data URL")
let savedScreenshotPath = screenshotCall.structuredContent?["savedPath"]?.stringValue ?? ""
check(savedScreenshotPath.hasPrefix(toolWorkspaceURL.appendingPathComponent("output").path + "/screenshot-") && (try? Data(contentsOf: URL(fileURLWithPath: savedScreenshotPath))) == Data([0xFF, 0xD8, 0xFF, 0xD9]), "save:true writes the JPEG into the job's output/ and returns savedPath")
check(fakeExtension.receivedCommands(operation: "screenshot").last?["save"] == nil, "save is handled by the app, not sent to the extension")

// Upload: staged in order, then upload with the stage id.
let bigFileByteCount = BrowserAgentToolLogic.maximumStageChunkByteCount * 2 + 100
let bigFileData = Data((0..<bigFileByteCount).map { UInt8(truncatingIfNeeded: $0 &* 31) })
let bigFileURL = toolWorkspaceURL.appendingPathComponent("output/big.bin")
try? bigFileData.write(to: bigFileURL)
let refusedUpload = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"upload\",\"tabId\":1,\"ref\":\"e4\",\"paths\":[\"/etc/hosts\"]}"))
check(refusedUpload.isError && fakeExtension.receivedCommands(operation: "stage_file").isEmpty, "an upload from outside the workspace is refused before anything is sent")
let uploadCall = await browserAgentTool.handle(jobID: "job-1", arguments: .object([
    "operation": .string("upload"), "tabId": .integer(1), "ref": .string("e4"), "paths": .array([.string(bigFileURL.path)]),
]))
check(!uploadCall.isError && uploadCall.structuredContent?["uploaded"] == json("[\"big.bin\"]"), "a workspace file uploads")
check(stagedChunks.count == 3 && stagedChunks.map { $0["index"]?.integerValue ?? -1 } == [0, 1, 2] && stagedChunks.allSatisfy { $0["total"]?.integerValue == 3 }, "the file is staged as 3 ordered chunks with total 3")
let reassembledData = stagedChunks.reduce(Data()) { partialData, chunk in partialData + (Data(base64Encoded: chunk["data"]?.stringValue ?? "") ?? Data()) }
check(reassembledData == bigFileData, "the chunks reassemble into the file")
check(stagedChunks.allSatisfy { $0["size"]?.integerValue == bigFileByteCount && $0["name"]?.stringValue == "big.bin" && $0["fileIndex"]?.integerValue == 0 && $0["task"]?.stringValue == "job-1/1" }, "each chunk carries size, name, file index and the turn's task")
let sentUploadCommand = fakeExtension.receivedCommands(operation: "upload").last ?? .null
check(sentUploadCommand["stageId"] == stagedChunks.first?["stageId"] && sentUploadCommand["paths"] == nil && sentUploadCommand["ref"]?.stringValue == "e4", "upload is sent with the stage id instead of paths")

// Turn end: end{tidy:true} only when the turn used the browser.
toolBridge.turnEnded(jobID: "job-2")
_ = await waitUntil(timeoutSeconds: 0.2) { false }
check(fakeExtension.receivedCommands(operation: "end").isEmpty, "a turn that never used the browser sends no end")
toolBridge.turnEnded(jobID: "job-1")
check(await waitUntil { fakeExtension.receivedCommands(operation: "end").count == 1 }, "a turn that used the browser sends one end at turn end")
let turnEndCommand = fakeExtension.receivedCommands(operation: "end").first ?? .null
check(turnEndCommand["task"]?.stringValue == "job-1/1" && turnEndCommand["tidy"] == .bool(true), "it is end{task, tidy:true}")
toolBridge.turnEnded(jobID: "job-1")
_ = await waitUntil(timeoutSeconds: 0.2) { false }
check(fakeExtension.receivedCommands(operation: "end").count == 1, "ending the same turn twice sends nothing more")

// Timeout: action_timeout/read_timeout, end{tidy:false}, then access_stopped.
toolJobContexts["job-1"] = BrowserJobContext(title: "Weekly groceries", turnNumber: 2, latestProgressLine: "Checking out", workspaceURL: toolWorkspaceURL)
let timedOutSnapshot = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"snapshot\",\"tabId\":1}"))
check(timedOutSnapshot.isError && timedOutSnapshot.structuredContent?["code"]?.stringValue == "read_timeout", "an unanswered snapshot times out as read_timeout")
check(fakeExtension.receivedCommands(operation: "snapshot").last?["task"]?.stringValue == "job-1/2", "the follow-up turn uses task job-1/2")
check(await waitUntil { fakeExtension.receivedCommands(operation: "end").contains { $0["task"]?.stringValue == "job-1/2" && $0["tidy"] == .bool(false) } }, "a timeout ends the turn's browser access with end{tidy:false}")
let callAfterTimeout = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"tabs\"}"))
check(callAfterTimeout.isError && callAfterTimeout.structuredContent?["code"]?.stringValue == "access_stopped", "later calls in that turn fail as access_stopped")
let endCountBeforeTurnEnd = fakeExtension.receivedCommands(operation: "end").count
toolBridge.turnEnded(jobID: "job-1")
_ = await waitUntil(timeoutSeconds: 0.2) { false }
check(fakeExtension.receivedCommands(operation: "end").count == endCountBeforeTurnEnd, "a timed-out turn gets no second end at turn end")
toolJobContexts["job-1"] = BrowserJobContext(title: "Weekly groceries", turnNumber: 2, latestProgressLine: nil, workspaceURL: toolWorkspaceURL)
let callInNextTurnWithRepeatedNumber = await browserAgentTool.handle(jobID: "job-1", arguments: json("{\"operation\":\"tabs\"}"))
check(!callInNextTurnWithRepeatedNumber.isError && fakeExtension.receivedCommands(operation: "tabs").last?["task"]?.stringValue == "job-1/3", "a new turn that repeats an ended turn number gets the next free task id")
fakeExtension.stop()
toolBridge.shutDown()

// MARK: - Live server smoke test

print("Live server")
let liveConnectionFileURL = makeTemporaryFolder("support").appendingPathComponent("BrowserBridge/connection.json")
let liveJobsWorkspaceURL = makeTemporaryFolder("live-job")
let liveJob = AgentJob(id: "job-live-1", title: "Live job", prompt: "Do a live thing", workspaceURL: liveJobsWorkspaceURL, createdAt: Date())
let liveLocalMCP = DeskbuddyLocalMCP(bridge: BrowserBridge(userDefaults: makeTestUserDefaults()), connectionFileURL: liveConnectionFileURL)
check(liveLocalMCP.agentServerConfiguration(forJobID: "job-live-1") == nil, "no agent configuration before start")
await liveLocalMCP.start(jobsProvider: { [liveJob] })

if let livePort = liveLocalMCP.port, let agentConfiguration = liveLocalMCP.agentServerConfiguration(forJobID: "job-live-1") {
    check(agentConfiguration.url == "http://127.0.0.1:\(livePort)/mcp/agent/job-live-1", "the agent URL points at this job's endpoint")
    let connectionFileContents = LocalMCPConnectionFile.read(from: liveConnectionFileURL)
    check(connectionFileContents?.port == Int(livePort) && connectionFileContents?.pid == Int(ProcessInfo.processInfo.processIdentifier)
          && agentConfiguration.headers["Authorization"] == "Bearer \(connectionFileContents?.token ?? "-")" && connectionFileContents?.token.count == 64, "connection.json holds port, pid and the bearer token")
    let connectionFilePermissions = (try? FileManager.default.attributesOfItem(atPath: liveConnectionFileURL.path)[.posixPermissions] as? NSNumber)?.intValue
    let connectionFolderPermissions = (try? FileManager.default.attributesOfItem(atPath: liveConnectionFileURL.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber)?.intValue
    check(connectionFilePermissions == 0o600 && connectionFolderPermissions == 0o700, "connection.json is 0600 in a 0700 folder")

    let liveSession = URLSession(configuration: .ephemeral)
    func livePost(_ path: String, _ body: String, authorization: String? = agentConfiguration.headers["Authorization"]) async -> (status: Int, body: LocalMCPJSONValue, elapsed: TimeInterval) {
        var liveRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(livePort)\(path)")!)
        liveRequest.httpMethod = "POST"
        liveRequest.httpBody = Data(body.utf8)
        liveRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authorization { liveRequest.setValue(authorization, forHTTPHeaderField: "Authorization") }
        let requestStart = Date()
        guard let (responseData, urlResponse) = try? await liveSession.data(for: liveRequest) else { return (-1, .null, 0) }
        return ((urlResponse as? HTTPURLResponse)?.statusCode ?? -1, (try? LocalMCPJSONValue.parse(responseData)) ?? .null, Date().timeIntervalSince(requestStart))
    }

    let liveInitialize = await livePost("/mcp/agent/job-live-1", rpcBody("initialize", params: "{}"))
    check(liveInitialize.status == 200 && liveInitialize.body["result"]?["serverInfo"]?["name"]?.stringValue == "deskbuddy", "live: initialize over HTTP")
    let liveAgentTools = await livePost("/mcp/agent/job-live-1", rpcBody("tools/list"))
    check(liveAgentTools.body["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["browser", "find_jobs", "read_job"], "live: the agent endpoint lists browser, find_jobs, read_job")
    let liveHostTools = await livePost("/mcp/host", rpcBody("tools/list"))
    check(liveHostTools.body["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } == ["browser_poll", "browser_reply"], "live: the host endpoint lists browser_poll, browser_reply")
    check((await livePost("/mcp/host", rpcBody("ping"), authorization: nil)).status == 401, "live: no token → 401")
    check((await livePost("/mcp/agent/job-nobody", rpcBody("ping"))).status == 404, "live: an unknown job → 404")
    let liveFindJobs = await livePost("/mcp/agent/job-live-1", rpcBody("tools/call", params: "{\"name\":\"find_jobs\",\"arguments\":{\"query\":\"live\"}}"))
    check(liveFindJobs.body["result"]?["structuredContent"]?["jobs"]?.arrayValue?.first?["id"]?.stringValue == "job-live-1", "live: find_jobs reaches the jobs provider")

    // A long poll must not hold up other requests.
    _ = await livePost("/mcp/host", rpcBody("tools/call", params: "{\"name\":\"browser_poll\",\"arguments\":{\"profileId\":\"live-profile\",\"protocol\":1,\"waitMs\":0}}"))
    let longPollTask = Task { await livePost("/mcp/host", rpcBody("tools/call", params: "{\"name\":\"browser_poll\",\"arguments\":{\"profileId\":\"live-profile\",\"protocol\":1,\"waitMs\":1500}}")) }
    _ = await waitUntil(timeoutSeconds: 0.2) { false }
    let pingDuringLongPoll = await livePost("/mcp/host", rpcBody("ping"))
    check(pingDuringLongPoll.status == 200 && pingDuringLongPoll.elapsed < 1.0, "live: a ping is answered while a long poll waits")
    let longPollReply = await longPollTask.value
    check(longPollReply.elapsed >= 1.3 && longPollReply.body["result"]?["structuredContent"]?["ready"]?["selected"] == .bool(true), "live: the long poll returns after waitMs with ready")
    let liveStatus = await livePost("/mcp/agent/job-live-1", rpcBody("tools/call", params: "{\"name\":\"browser\",\"arguments\":{\"operation\":\"status\"}}"))
    check(liveStatus.body["result"]?["structuredContent"]?["connected"] == .bool(true), "live: browser status reports the polling profile as connected")

    liveLocalMCP.stop()
    check(!FileManager.default.fileExists(atPath: liveConnectionFileURL.path) && liveLocalMCP.port == nil, "stop removes connection.json")
} else {
    check(false, "live: the server starts (\(liveLocalMCP.startErrorMessage ?? "no port"))")
}

// MARK: - Summary

print("")
if failedCheckNames.isEmpty {
    print("local-mcp: all \(passedCheckCount) checks passed")
    exit(0)
} else {
    print("local-mcp: \(failedCheckNames.count) FAILED of \(passedCheckCount + failedCheckNames.count)")
    for failedCheckName in failedCheckNames {
        print("  - \(failedCheckName)")
    }
    exit(1)
}
