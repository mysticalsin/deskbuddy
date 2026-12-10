//
//  IntegrationsController.swift
//  leanring-buddy
//
//  `@MainActor` integrator API for app integrations (contract §5.2):
//  Composio-connected apps (list, connect via browser OAuth, disconnect),
//  user-added custom MCP connectors, and `mcpServersForJob(jobID:)`, which
//  builds the MCP server list for a background job: the local `deskbuddy`
//  server, `composio` (when some app is connected and a session was created)
//  and the enabled custom connectors.
//

import AppKit
import Combine
import Foundation

extension KeychainStore: MCPConnectorSecretStoring {}

@MainActor
final class IntegrationsController: ObservableObject {
    /// How long `connect(toolkit:)` keeps refreshing while the user finishes OAuth in the browser.
    static let connectionPollingDurationSeconds: TimeInterval = 120
    static let connectionPollingIntervalSeconds: TimeInterval = 3

    @Published private(set) var integrations: [IntegrationSummary] = []
    @Published private(set) var customConnectors: [CustomMCPConnector] = []
    @Published private(set) var isRefreshing = false
    /// True when the worker answered 503 (no COMPOSIO_API_KEY).
    @Published private(set) var isIntegrationsServiceUnavailable = false
    /// The toolkit whose browser OAuth we are waiting on, if any.
    @Published private(set) var connectingToolkit: String?
    /// Account ids with a disconnect request in flight.
    @Published private(set) var disconnectingAccountIDs: Set<String> = []
    @Published private(set) var lastErrorMessage: String?

    /// Returns the local `deskbuddy` MCP server for a job (wired by the integrator).
    var localServerConfigurationProvider: ((String) -> AgentHarnessMCPServer?)?

    private let workerClient: IntegrationsWorkerClient
    private let customConnectorStore: CustomMCPConnectorStore
    private var hasLoadedIntegrations = false
    private var connectionPollingTask: Task<Void, Never>?

    /// Nil arguments mean the app defaults: a fresh worker client, and the
    /// connector store on `UserDefaults.standard` + `KeychainStore.shared`.
    init(workerClient: IntegrationsWorkerClient? = nil, customConnectorStore: CustomMCPConnectorStore? = nil) {
        let resolvedCustomConnectorStore = customConnectorStore
            ?? CustomMCPConnectorStore(userDefaults: .standard, secretStore: KeychainStore.shared)
        self.workerClient = workerClient ?? IntegrationsWorkerClient()
        self.customConnectorStore = resolvedCustomConnectorStore
        self.customConnectors = resolvedCustomConnectorStore.loadConnectors()
    }

    // MARK: - Connected apps

    func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            integrations = try await workerClient.fetchIntegrations()
            hasLoadedIntegrations = true
            isIntegrationsServiceUnavailable = false
            lastErrorMessage = nil
        } catch IntegrationsWorkerClientError.integrationsNotConfigured {
            integrations = []
            hasLoadedIntegrations = true
            isIntegrationsServiceUnavailable = true
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Opens the toolkit's OAuth page in the default browser, then refreshes
    /// every few seconds for up to 2 minutes until a new active account shows up.
    func connect(toolkit: String) async {
        let activeAccountIDsBeforeConnecting = activeAccountIDs(forToolkit: toolkit)
        do {
            let redirectURL = try await workerClient.startConnection(toolkit: toolkit)
            lastErrorMessage = nil
            NSWorkspace.shared.open(redirectURL)
        } catch {
            lastErrorMessage = error.localizedDescription
            return
        }

        connectionPollingTask?.cancel()
        connectingToolkit = toolkit
        connectionPollingTask = Task { [weak self] in
            let pollingDeadline = Date().addingTimeInterval(Self.connectionPollingDurationSeconds)
            while Date() < pollingDeadline {
                try? await Task.sleep(nanoseconds: UInt64(Self.connectionPollingIntervalSeconds * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                await self.refresh()
                let hasNewActiveAccount = !self.activeAccountIDs(forToolkit: toolkit).subtracting(activeAccountIDsBeforeConnecting).isEmpty
                if hasNewActiveAccount { break }
            }
            guard let self, !Task.isCancelled else { return }
            if self.connectingToolkit == toolkit {
                self.connectingToolkit = nil
            }
        }
    }

    /// Stops waiting for a browser OAuth to finish (e.g. the user gave up).
    func cancelPendingConnection() {
        connectionPollingTask?.cancel()
        connectionPollingTask = nil
        connectingToolkit = nil
    }

    func disconnect(accountID: String) async {
        disconnectingAccountIDs.insert(accountID)
        defer { disconnectingAccountIDs.remove(accountID) }
        do {
            try await workerClient.disconnect(accountID: accountID)
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refresh()
    }

    private func activeAccountIDs(forToolkit toolkit: String) -> Set<String> {
        let toolkitAccounts = integrations.first(where: { $0.toolkit == toolkit })?.accounts ?? []
        return Set(toolkitAccounts.filter(\.isActive).map(\.id))
    }

    // MARK: - Custom connectors

    @discardableResult
    func addCustomConnector(name: String, kind: CustomMCPConnector.Kind, secrets: CustomMCPConnectorSecrets) throws -> CustomMCPConnector {
        let addedConnector = try customConnectorStore.addConnector(name: name, kind: kind, secrets: secrets)
        customConnectors = customConnectorStore.loadConnectors()
        return addedConnector
    }

    func removeCustomConnector(id connectorID: String) {
        customConnectorStore.removeConnector(id: connectorID)
        customConnectors = customConnectorStore.loadConnectors()
    }

    func setCustomConnectorEnabled(id connectorID: String, isEnabled: Bool) {
        customConnectorStore.setConnectorEnabled(id: connectorID, isEnabled: isEnabled)
        customConnectors = customConnectorStore.loadConnectors()
    }

    // MARK: - Job servers

    /// The MCP servers a job gets: local `deskbuddy`, then `composio` (only
    /// when an app is connected and the session call succeeds), then the
    /// enabled custom connectors with their Keychain secrets merged in.
    func mcpServersForJob(jobID: String) async -> [AgentHarnessMCPServer] {
        var jobServers: [AgentHarnessMCPServer] = []
        if let localDeskbuddyServer = localServerConfigurationProvider?(jobID) {
            jobServers.append(localDeskbuddyServer)
        }

        if !hasLoadedIntegrations {
            await refresh()
        }

        var composioServer: IntegrationsMCPServerConfiguration?
        if IntegrationsMCPServerAssembly.shouldRequestComposioSession(integrations: integrations) {
            do {
                let sessionResponse = try await workerClient.createComposioSession()
                composioServer = IntegrationsMCPServerAssembly.composioServer(
                    sessionResponse: sessionResponse,
                    workerBaseURL: AppBundleConfiguration.workerBaseURL,
                    workerAuthenticationHeaders: IntegrationsWorkerClient.currentWorkerAuthenticationHeaders()
                )
            } catch {
                // A job still runs without connected apps; the user sees why in Integrations.
                print("⚠️ Integrations: Composio session for job \(jobID) failed: \(error.localizedDescription)")
            }
        }

        let currentCustomConnectors = customConnectorStore.loadConnectors()
        let remoteAndCustomServers = IntegrationsMCPServerAssembly.remoteAndCustomServers(
            composioServer: composioServer,
            customConnectors: currentCustomConnectors,
            secretsByConnectorID: customConnectorStore.secretsByConnectorID(for: currentCustomConnectors)
        )
        jobServers.append(contentsOf: remoteAndCustomServers.compactMap(IntegrationsHarnessServerMapping.agentHarnessMCPServer(from:)))
        return jobServers
    }
}

// MARK: - Harness mapping

/// Converts the contract §5.3 server shape into the harness protocol type
/// (one place to adapt if the harness type changes again).
enum IntegrationsHarnessServerMapping {
    static func agentHarnessMCPServer(from configuration: IntegrationsMCPServerConfiguration) -> AgentHarnessMCPServer? {
        // Exactly one transport, as the harness requires.
        guard (configuration.url == nil) != (configuration.command == nil) else { return nil }
        return AgentHarnessMCPServer(
            name: configuration.name,
            url: configuration.url,
            headers: configuration.headers,
            command: configuration.command,
            env: configuration.env
        )
    }
}
