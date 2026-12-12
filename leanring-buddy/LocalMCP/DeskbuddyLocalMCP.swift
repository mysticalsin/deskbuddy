//
//  DeskbuddyLocalMCP.swift
//  leanring-buddy
//
//  Integrator API for the app's local MCP server: owns `LocalMCPServer`,
//  the `BrowserBridge` and the tools, and wires them to the job list.
//
//  - `start(jobsProvider:)` at launch, `stop()` at quit.
//  - `agentServerConfiguration(forJobID:)` gives the `deskbuddy` MCP server
//    entry for a job's `/turn` request (tools `browser`, `find_jobs`,
//    `read_job`, plus the routine tools from `routineToolDefinitionsProvider`).
//  - `turnEnded(jobID:)` when a job's turn ends (turn_end, or a cancel), so
//    Chrome tidies that turn's tabs.
//  - `bridge` for the browser status UI; `onOpenAppRequested` for the
//    extension's "Open Deskbuddy" button.
//

import Combine
import Foundation

@MainActor
final class DeskbuddyLocalMCP: ObservableObject {
    /// The listening port once started, else nil.
    @Published private(set) var port: UInt16?
    @Published private(set) var startErrorMessage: String?

    let bridge: BrowserBridge

    /// The extension's popup or welcome page asked to open the app; show the
    /// browser settings (`deskbuddy://settings/browser`).
    var onOpenAppRequested: (() -> Void)? {
        get { bridge.onOpenAppRequested }
        set { bridge.onOpenAppRequested = newValue }
    }

    private let connectionFileURL: URL?
    private var server: LocalMCPServer?
    private var browserAgentTool: BrowserAgentTool?
    private var jobsProvider: () -> [AgentJob] = { [] }

    /// The routine tools (`routines_list` / `_create` / `_update` /
    /// `_delete`) added to every job's endpoint. The integrator sets it to
    /// `{ routinesController.localMCPToolDefinitions() }`; typed with the
    /// generic tool definition so this file doesn't depend on Routines/.
    var routineToolDefinitionsProvider: () -> [LocalMCPToolDefinition] = { [] }

    /// `connectionFileURL` nil skips writing `connection.json` (tests).
    init(bridge: BrowserBridge? = nil, connectionFileURL: URL? = LocalMCPConnectionFile.defaultFileURL) {
        self.bridge = bridge ?? BrowserBridge()
        self.connectionFileURL = connectionFileURL
    }

    static var serverVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }

    // MARK: - Lifecycle

    /// Starts the server (once). `jobsProvider` returns the current job list,
    /// for example `{ agentJobsController.jobs }`.
    func start(jobsProvider: @escaping () -> [AgentJob]) async {
        self.jobsProvider = jobsProvider
        guard server == nil else { return }

        let newBrowserAgentTool = BrowserAgentTool(bridge: bridge) { [weak self] jobID in
            self?.browserJobContext(forJobID: jobID)
        }
        browserAgentTool = newBrowserAgentTool
        bridge.liveTaskIDsProvider = { [weak self] in
            self?.runningJobTaskIDs() ?? []
        }

        let newServer = LocalMCPServer(
            connectionFileURL: connectionFileURL,
            serverVersion: Self.serverVersion,
            toolRegistryForEndpoint: { [weak self] endpoint in
                await self?.toolRegistry(for: endpoint)
            }
        )
        server = newServer
        do {
            port = try await newServer.start()
            startErrorMessage = nil
            bridge.startConnectionMonitoring()
        } catch {
            print("🌐 DeskbuddyLocalMCP: \(error.localizedDescription)")
            startErrorMessage = error.localizedDescription
            server = nil
            port = nil
        }
    }

    func stop() {
        server?.stop()
        server = nil
        port = nil
        bridge.shutDown()
    }

    // MARK: - Integration points

    /// The `deskbuddy` MCP server for a job's harness turn, or nil while the
    /// server isn't running (the job then simply has no browser tools).
    func agentServerConfiguration(forJobID jobID: String) -> (url: String, headers: [String: String])? {
        guard let server, let port else { return nil }
        return (
            url: "http://127.0.0.1:\(port)\(LocalMCPEndpoint.agentPathPrefix)\(jobID)",
            headers: ["Authorization": "Bearer \(server.bearerToken)"]
        )
    }

    func turnEnded(jobID: String) {
        bridge.turnEnded(jobID: jobID)
    }

    // MARK: - Tools

    private func toolRegistry(for endpoint: LocalMCPEndpoint) -> LocalMCPToolRegistry? {
        switch endpoint {
        case .host:
            return LocalMCPToolRegistry(tools: BrowserHostTools.toolDefinitions(bridge: bridge))
        case .agent(let jobID):
            // Only jobs the app knows get an endpoint.
            guard let browserAgentTool, jobsProvider().contains(where: { $0.id == jobID }) else { return nil }
            let jobTools = LocalMCPJobTools.toolDefinitions(jobRecordsProvider: { [weak self] in
                await self?.currentJobRecords() ?? []
            })
            return LocalMCPToolRegistry(tools: [BrowserAgentTool.toolDefinition(jobID: jobID, browserAgentTool: browserAgentTool)] + jobTools + routineToolDefinitionsProvider())
        }
    }

    private func currentJobRecords() -> [LocalMCPJobRecord] {
        jobsProvider().map(Self.jobRecord(for:))
    }

    private func browserJobContext(forJobID jobID: String) -> BrowserJobContext? {
        guard let job = jobsProvider().first(where: { $0.id == jobID }) else { return nil }
        return Self.browserJobContext(for: job)
    }

    /// `<jobId>/<turnNumber>` of every unfinished job, for the sweep.
    private func runningJobTaskIDs() -> [String] {
        jobsProvider()
            .filter { !$0.status.isFinished }
            .map { "\($0.id)/\(Self.turnNumber(for: $0))" }
    }

    // MARK: - AgentJob mapping

    /// Turns that have ended so far, plus one. The bridge moves past any id
    /// it already ended, which covers a cancelled turn that left no
    /// `turnEnded` timeline entry.
    nonisolated static func turnNumber(for job: AgentJob) -> Int {
        job.timeline.filter { $0.kind == .turnEnded }.count + 1
    }

    nonisolated static func browserJobContext(for job: AgentJob) -> BrowserJobContext {
        BrowserJobContext(
            title: job.title,
            turnNumber: turnNumber(for: job),
            latestProgressLine: job.latestCommentary,
            workspaceURL: job.workspaceURL
        )
    }

    nonisolated static func jobRecord(for job: AgentJob) -> LocalMCPJobRecord {
        LocalMCPJobRecord(
            id: job.id,
            title: job.title,
            status: job.status.rawValue,
            task: job.prompt,
            createdAt: job.createdAt,
            finishedAt: job.finishedAt,
            plan: job.plan.map { LocalMCPJobRecord.PlanStep(text: $0.title, status: $0.status) },
            workspaceURL: job.workspaceURL
        )
    }
}
