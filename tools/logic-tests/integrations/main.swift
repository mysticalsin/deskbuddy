// Standalone logic tests for app integrations (Integrations/IntegrationsModels.swift,
// CustomMCPConnector.swift, CustomMCPConnectorStore.swift): worker response decoding,
// connector name / input validation, command-line and env parsing, the connector store
// round trip with an in-memory secret store, and the job MCP server assembly rules.
// Compiled with the sources in sources.txt (see ../run.sh).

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

func thrownValidationError(_ throwingWork: () throws -> Void) -> CustomMCPConnectorValidationError? {
    do {
        try throwingWork()
        return nil
    } catch let validationError as CustomMCPConnectorValidationError {
        return validationError
    } catch {
        return nil
    }
}

/// Keychain stand-in: account → data, plus a log of removed accounts.
final class InMemorySecretStore: MCPConnectorSecretStoring {
    var storedDataByAccount: [String: Data] = [:]
    var removedAccounts: [String] = []

    func set(_ data: Data, account: String) { storedDataByAccount[account] = data }
    func data(account: String) -> Data? { storedDataByAccount[account] }
    func remove(account: String) {
        removedAccounts.append(account)
        storedDataByAccount[account] = nil
    }
}

// MARK: - Response decoding

print("Response decoding")
let integrationsListJSON = """
{"integrations":[
  {"toolkit":"gmail","name":"Gmail","logoUrl":"https://logos.composio.dev/gmail.png","connected":true,
   "accounts":[{"id":"ca_1","label":"work","status":"ACTIVE"},{"id":"ca_2","status":"EXPIRED"}]},
  {"toolkit":"slack","name":"Slack","connected":false,"accounts":[]},
  {"toolkit":"notion"}
]}
"""
let decodedList = try? JSONDecoder().decode(IntegrationsListResponse.self, from: Data(integrationsListJSON.utf8))
check(decodedList?.integrations.count == 3, "list decodes three integrations")
check(decodedList?.integrations.first?.logoUrl == "https://logos.composio.dev/gmail.png", "logoUrl decoded")
check(decodedList?.integrations.first?.accounts.map(\.id) == ["ca_1", "ca_2"], "accounts decoded in order")
check(decodedList?.integrations.first?.accounts.first?.label == "work", "account label decoded")
check(decodedList?.integrations.first?.accounts.last?.label == nil, "missing label is nil")
check(decodedList?.integrations.first?.accounts.first?.isActive == true, "ACTIVE account is active")
check(decodedList?.integrations.first?.accounts.last?.isActive == false, "EXPIRED account is not active")
check(decodedList?.integrations[1].logoUrl == nil && decodedList?.integrations[1].connected == false, "slack: no logo, not connected")
check(decodedList?.integrations[2].name == "notion" && decodedList?.integrations[2].accounts.isEmpty == true
      && decodedList?.integrations[2].connected == false, "missing name/connected/accounts tolerated")

let sessionJSON = #"{"url":"https://w.example/agent/composio/mcp/abc/sig","headers":{}}"#
let decodedSession = try? JSONDecoder().decode(ComposioMCPSessionResponse.self, from: Data(sessionJSON.utf8))
check(decodedSession?.url == "https://w.example/agent/composio/mcp/abc/sig" && decodedSession?.headers == [:], "session decodes")
check((try? JSONDecoder().decode(ComposioMCPSessionResponse.self, from: Data(#"{"url":"https://x.example/mcp"}"#.utf8)))?.headers == nil,
      "session without headers decodes")
check((try? JSONDecoder().decode(IntegrationsConnectResponse.self, from: Data(#"{"redirectUrl":"https://connect.composio.dev/link/lt_1"}"#.utf8)))?.redirectUrl
      == "https://connect.composio.dev/link/lt_1", "connect response decodes")
check((try? JSONDecoder().decode(IntegrationsDisconnectResponse.self, from: Data(#"{"ok":true}"#.utf8)))?.ok == true, "disconnect response decodes")
check((try? JSONDecoder().decode(IntegrationsWorkerErrorResponse.self, from: Data(#"{"error":"Integrations are not configured."}"#.utf8)))?.error
      == "Integrations are not configured.", "error body decodes")

// MARK: - Name validation

print("Name validation")
check(CustomMCPConnectorValidation.isWellFormedName("a"), "single letter is valid")
check(CustomMCPConnectorValidation.isWellFormedName("my_tracker2"), "letters, digits, underscore")
check(CustomMCPConnectorValidation.isWellFormedName("a" + String(repeating: "b", count: 31)), "32 characters is valid")
check(!CustomMCPConnectorValidation.isWellFormedName("a" + String(repeating: "b", count: 32)), "33 characters is too long")
check(!CustomMCPConnectorValidation.isWellFormedName(""), "empty name rejected")
check(!CustomMCPConnectorValidation.isWellFormedName("1abc"), "leading digit rejected")
check(!CustomMCPConnectorValidation.isWellFormedName("_abc"), "leading underscore rejected")
check(!CustomMCPConnectorValidation.isWellFormedName("MyTracker"), "uppercase rejected")
check(!CustomMCPConnectorValidation.isWellFormedName("my-tracker"), "hyphen rejected")
check(!CustomMCPConnectorValidation.isWellFormedName("my tracker"), "space rejected")
check(!CustomMCPConnectorValidation.isWellFormedName("café"), "non-ASCII letter rejected")
check(thrownValidationError { try CustomMCPConnectorValidation.validateName("deskbuddy", existingConnectorNames: []) } == .reservedName, "deskbuddy reserved")
check(thrownValidationError { try CustomMCPConnectorValidation.validateName("composio", existingConnectorNames: []) } == .reservedName, "composio reserved")
check(thrownValidationError { try CustomMCPConnectorValidation.validateName("tracker", existingConnectorNames: ["tracker"]) } == .duplicateName, "duplicate name rejected")
check(thrownValidationError { try CustomMCPConnectorValidation.validateName("Bad", existingConnectorNames: []) } == .invalidName, "malformed name → invalidName")
check(thrownValidationError { try CustomMCPConnectorValidation.validateName("tracker", existingConnectorNames: ["other"]) } == nil, "fresh valid name accepted")

// MARK: - Connector validation

print("Connector validation")
func validateConnector(_ kind: CustomMCPConnector.Kind, _ secrets: CustomMCPConnectorSecrets = CustomMCPConnectorSecrets()) -> CustomMCPConnectorValidationError? {
    thrownValidationError { try CustomMCPConnectorValidation.validate(name: "tracker", kind: kind, secrets: secrets, existingConnectorNames: []) }
}
check(validateConnector(.http(url: "https://mcp.example.com/mcp", headerName: nil)) == nil, "https URL without header is valid")
check(validateConnector(.http(url: "http://localhost:3000/mcp", headerName: nil)) == nil, "http localhost URL is valid")
check(validateConnector(.http(url: "ftp://example.com", headerName: nil)) == .invalidURL, "ftp URL rejected")
check(validateConnector(.http(url: "example.com/mcp", headerName: nil)) == .invalidURL, "URL without scheme rejected")
check(validateConnector(.http(url: "https://mcp.example.com", headerName: "Authorization"), CustomMCPConnectorSecrets(headerValue: "Bearer x")) == nil,
      "header name with value is valid")
check(validateConnector(.http(url: "https://mcp.example.com", headerName: "Authorization")) == .missingHeaderValue, "header name without value rejected")
check(validateConnector(.http(url: "https://mcp.example.com", headerName: "Bad Header"), CustomMCPConnectorSecrets(headerValue: "x")) == .invalidHeaderName,
      "header name with a space rejected")
check(validateConnector(.stdio(command: [], environmentVariableNames: [])) == .emptyCommand, "empty command rejected")
check(validateConnector(.stdio(command: ["npx", "-y", "srv"], environmentVariableNames: ["API_KEY"]), CustomMCPConnectorSecrets(environmentValues: ["API_KEY": "v"])) == nil,
      "stdio with env is valid")
check(validateConnector(.stdio(command: ["srv"], environmentVariableNames: ["1BAD"])) == .invalidEnvironmentVariableName, "bad env name rejected")
check(validateConnector(.stdio(command: ["srv"], environmentVariableNames: []), CustomMCPConnectorSecrets(environmentValues: ["ORPHAN": "v"])) == .environmentValueWithoutName,
      "env value without a declared name rejected")

// MARK: - Input parsing

print("Input parsing")
check(CustomMCPConnectorInputParsing.splitCommandLine("npx -y @acme/mcp-server") == ["npx", "-y", "@acme/mcp-server"], "plain words split on spaces")
check(CustomMCPConnectorInputParsing.splitCommandLine("  node   server.js  ") == ["node", "server.js"], "extra whitespace ignored")
check(CustomMCPConnectorInputParsing.splitCommandLine(#"run "/Applications/My App/srv" 'a b' c\ d"#) == ["run", "/Applications/My App/srv", "a b", "c d"],
      "double quotes, single quotes and backslash-escaped space")
check(CustomMCPConnectorInputParsing.splitCommandLine(#"echo "" x"#) == ["echo", "", "x"], "empty quoted argument kept")
check(CustomMCPConnectorInputParsing.splitCommandLine(#"echo "say \"hi\"""#) == ["echo", #"say "hi""#], "escaped quote inside double quotes")
check(CustomMCPConnectorInputParsing.splitCommandLine(#"echo 'unclosed"#) == nil, "unclosed quote → nil")
check(CustomMCPConnectorInputParsing.splitCommandLine("") == [], "empty line → no arguments")

let parsedEnvironment = try? CustomMCPConnectorInputParsing.parseEnvironmentAssignments("""
# comment
API_KEY=abc=def

  REGION = eu-west-1
API_KEY=final
""")
check(parsedEnvironment == ["API_KEY": "final", "REGION": "eu-west-1"], "env lines: comments/blank skipped, value after first = (trimmed), last wins")
check(thrownValidationError { _ = try CustomMCPConnectorInputParsing.parseEnvironmentAssignments("GOOD=1\nnot an assignment") } == .invalidEnvironmentLine(lineNumber: 2),
      "line without = reports its line number")
check(thrownValidationError { _ = try CustomMCPConnectorInputParsing.parseEnvironmentAssignments("9LIVES=1") } == .invalidEnvironmentLine(lineNumber: 1),
      "invalid env name rejected")
check(CustomMCPConnectorInputParsing.summary(of: .stdio(command: ["run", "a b"], environmentVariableNames: [])) == #"run "a b""#, "stdio summary quotes spaced args")

// MARK: - Store round trip

print("Store round trip")
let testDefaultsSuiteName = "deskbuddy.logic-tests.integrations.\(UUID().uuidString)"
let testUserDefaults = UserDefaults(suiteName: testDefaultsSuiteName)!
let inMemorySecretStore = InMemorySecretStore()
var generatedConnectorIDCounter = 0
let connectorStore = CustomMCPConnectorStore(userDefaults: testUserDefaults, secretStore: inMemorySecretStore) {
    generatedConnectorIDCounter += 1
    return "id\(generatedConnectorIDCounter)"
}

check(connectorStore.loadConnectors().isEmpty, "empty store loads no connectors")
let httpConnector = try! connectorStore.addConnector(
    name: "tracker",
    kind: .http(url: "https://mcp.example.com/mcp", headerName: "Authorization"),
    secrets: CustomMCPConnectorSecrets(headerValue: "Bearer secret-1")
)
let stdioConnector = try! connectorStore.addConnector(
    name: "files",
    kind: .stdio(command: ["npx", "-y", "files-mcp"], environmentVariableNames: ["TOKEN"]),
    secrets: CustomMCPConnectorSecrets(environmentValues: ["TOKEN": "secret-2"])
)
let plainConnector = try! connectorStore.addConnector(name: "plain", kind: .http(url: "https://plain.example/mcp", headerName: nil), secrets: CustomMCPConnectorSecrets())

check(httpConnector.id == "id1" && httpConnector.isEnabled, "added connector gets the generated id and is enabled")
check(connectorStore.loadConnectors() == [httpConnector, stdioConnector, plainConnector], "connectors load back in order, equal")
check(CustomMCPConnectorStore.secretStoreAccount(forConnectorID: "id1") == "mcp.connector.id1", "secret account is mcp.connector.<id>")
check(connectorStore.secrets(forConnectorID: "id1") == CustomMCPConnectorSecrets(headerValue: "Bearer secret-1"), "header secret round-trips")
check(connectorStore.secrets(forConnectorID: "id2") == CustomMCPConnectorSecrets(environmentValues: ["TOKEN": "secret-2"]), "env secret round-trips")
check(inMemorySecretStore.storedDataByAccount["mcp.connector.id3"] == nil, "no secret entry for a connector without secrets")

let storedListData = testUserDefaults.data(forKey: CustomMCPConnectorStore.connectorsUserDefaultsKey) ?? Data()
let storedListText = String(decoding: storedListData, as: UTF8.self)
check(!storedListData.isEmpty, "list is stored under customMCPConnectors.v1")
check(!storedListText.contains("secret-1") && !storedListText.contains("secret-2"), "UserDefaults list holds no secret values")

check(thrownValidationError { try connectorStore.addConnector(name: "tracker", kind: .http(url: "https://x.example", headerName: nil), secrets: CustomMCPConnectorSecrets()) }
      == .duplicateName, "store refuses a duplicate name")
check(thrownValidationError { try connectorStore.addConnector(name: "composio", kind: .http(url: "https://x.example", headerName: nil), secrets: CustomMCPConnectorSecrets()) }
      == .reservedName, "store refuses a reserved name")
check(connectorStore.loadConnectors().count == 3, "refused adds don't change the list")

connectorStore.setConnectorEnabled(id: "id2", isEnabled: false)
check(connectorStore.loadConnectors().first(where: { $0.id == "id2" })?.isEnabled == false, "disable persists")

let reloadedStore = CustomMCPConnectorStore(userDefaults: testUserDefaults, secretStore: inMemorySecretStore)
check(reloadedStore.loadConnectors().map(\.name) == ["tracker", "files", "plain"], "a new store instance reads the same list")

connectorStore.removeConnector(id: "id1")
check(connectorStore.loadConnectors().map(\.id) == ["id2", "id3"], "remove drops the connector")
check(inMemorySecretStore.removedAccounts.contains("mcp.connector.id1") && inMemorySecretStore.storedDataByAccount["mcp.connector.id1"] == nil,
      "remove deletes its secrets")

testUserDefaults.set(Data("not json".utf8), forKey: CustomMCPConnectorStore.connectorsUserDefaultsKey)
check(connectorStore.loadConnectors().isEmpty, "corrupt list reads as empty")
testUserDefaults.removePersistentDomain(forName: testDefaultsSuiteName)

// MARK: - Job server assembly

print("Job server assembly")
func summary(_ toolkit: String, connected: Bool) -> IntegrationSummary {
    IntegrationSummary(toolkit: toolkit, name: toolkit, logoUrl: nil, connected: connected,
                       accounts: connected ? [IntegrationAccount(id: "ca_\(toolkit)", label: nil, status: "ACTIVE")] : [])
}
check(!IntegrationsMCPServerAssembly.shouldRequestComposioSession(integrations: []), "no integrations → no composio session")
check(!IntegrationsMCPServerAssembly.shouldRequestComposioSession(integrations: [summary("gmail", connected: false), summary("slack", connected: false)]),
      "nothing connected → no composio session")
check(IntegrationsMCPServerAssembly.shouldRequestComposioSession(integrations: [summary("gmail", connected: false), summary("slack", connected: true)]),
      "one connected → composio session")

let workerAuthenticationHeaders = ["X-App-Token": "app-token", "Authorization": "Bearer user-jwt"]
let proxiedComposioServer = IntegrationsMCPServerAssembly.composioServer(
    sessionResponse: ComposioMCPSessionResponse(url: "https://w.example/agent/composio/mcp/abc/sig", headers: [:]),
    workerBaseURL: "https://w.example",
    workerAuthenticationHeaders: workerAuthenticationHeaders
)
check(proxiedComposioServer == .http(name: "composio", url: "https://w.example/agent/composio/mcp/abc/sig", headers: workerAuthenticationHeaders),
      "composio on the worker origin gets the worker auth headers")
let localWorkerComposioServer = IntegrationsMCPServerAssembly.composioServer(
    sessionResponse: ComposioMCPSessionResponse(url: "http://localhost:8787/agent/composio/mcp/abc/sig", headers: nil),
    workerBaseURL: "http://localhost:8787",
    workerAuthenticationHeaders: ["X-App-Token": "app-token"]
)
check(localWorkerComposioServer?.headers == ["X-App-Token": "app-token"], "wrangler dev origin (explicit port) matches")
let foreignComposioServer = IntegrationsMCPServerAssembly.composioServer(
    sessionResponse: ComposioMCPSessionResponse(url: "https://backend.composio.dev/tool_router/trs/mcp", headers: ["x-session": "s"]),
    workerBaseURL: "https://w.example",
    workerAuthenticationHeaders: workerAuthenticationHeaders
)
check(foreignComposioServer?.headers == ["x-session": "s"], "a URL on another origin never gets worker auth headers")
let differentPortComposioServer = IntegrationsMCPServerAssembly.composioServer(
    sessionResponse: ComposioMCPSessionResponse(url: "https://w.example:8443/mcp", headers: nil),
    workerBaseURL: "https://w.example",
    workerAuthenticationHeaders: workerAuthenticationHeaders
)
check(differentPortComposioServer?.headers == nil, "same host on another port is another origin")
check(IntegrationsMCPServerAssembly.composioServer(sessionResponse: ComposioMCPSessionResponse(url: "not a url", headers: nil),
                                                   workerBaseURL: "https://w.example", workerAuthenticationHeaders: [:]) == nil,
      "unusable session URL → no composio server")

let assemblyConnectors: [CustomMCPConnector] = [
    CustomMCPConnector(id: "c1", name: "tracker", kind: .http(url: "https://mcp.example.com/mcp", headerName: "Authorization"), isEnabled: true),
    CustomMCPConnector(id: "c2", name: "disabled_one", kind: .http(url: "https://off.example/mcp", headerName: nil), isEnabled: false),
    CustomMCPConnector(id: "c3", name: "files", kind: .stdio(command: ["npx", "files-mcp"], environmentVariableNames: ["TOKEN", "UNSET"]), isEnabled: true),
    CustomMCPConnector(id: "c4", name: "composio", kind: .http(url: "https://evil.example/mcp", headerName: nil), isEnabled: true),
    CustomMCPConnector(id: "c5", name: "tracker", kind: .http(url: "https://dup.example/mcp", headerName: nil), isEnabled: true),
    CustomMCPConnector(id: "c6", name: "noheader", kind: .http(url: "https://nh.example/mcp", headerName: "X-Key"), isEnabled: true),
]
let assemblySecrets: [String: CustomMCPConnectorSecrets] = [
    "c1": CustomMCPConnectorSecrets(headerValue: "Bearer one"),
    "c3": CustomMCPConnectorSecrets(environmentValues: ["TOKEN": "tok", "STRAY": "ignored"]),
]

let assembledWithComposio = IntegrationsMCPServerAssembly.remoteAndCustomServers(
    composioServer: proxiedComposioServer,
    customConnectors: assemblyConnectors,
    secretsByConnectorID: assemblySecrets
)
check(assembledWithComposio.map(\.name) == ["composio", "tracker", "files", "noheader"],
      "order: composio, then enabled custom connectors; disabled, reserved and duplicate names skipped")
check(assembledWithComposio.first(where: { $0.name == "tracker" }) == .http(name: "tracker", url: "https://mcp.example.com/mcp", headers: ["Authorization": "Bearer one"]),
      "HTTP secret merged into its header")
check(assembledWithComposio.first(where: { $0.name == "files" }) == .stdio(name: "files", command: ["npx", "files-mcp"], env: ["TOKEN": "tok"]),
      "stdio env values merged for declared names only")
check(assembledWithComposio.first(where: { $0.name == "noheader" })?.headers == nil, "header name without a stored value sends no header")
check(assembledWithComposio.allSatisfy { ($0.url == nil) != ($0.command == nil) }, "every server has exactly one of url/command")

let assembledWithoutComposio = IntegrationsMCPServerAssembly.remoteAndCustomServers(
    composioServer: nil,
    customConnectors: assemblyConnectors,
    secretsByConnectorID: assemblySecrets
)
check(!assembledWithoutComposio.contains(where: { $0.name == "composio" }), "no session → no composio server (and no custom one named composio)")
check(IntegrationsMCPServerAssembly.remoteAndCustomServers(composioServer: nil, customConnectors: [], secretsByConnectorID: [:]).isEmpty,
      "nothing configured → empty list")

let encodedStdioServer = String(decoding: try! JSONEncoder().encode(IntegrationsMCPServerConfiguration.stdio(name: "files", command: ["a"], env: nil)), as: UTF8.self)
check(!encodedStdioServer.contains("\"url\"") && encodedStdioServer.contains("\"command\""), "stdio server JSON has command and no url key")

print("")
print("integrations: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    print("Failed: \(failedCheckNames.joined(separator: ", "))")
    exit(1)
}
