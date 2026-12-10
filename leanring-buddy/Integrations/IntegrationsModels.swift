//
//  IntegrationsModels.swift
//  leanring-buddy
//
//  Pure (Foundation-only) models for app integrations: the worker's
//  `/agent/integrations*` and `/agent/composio/session` responses, the MCP
//  server configuration the harness receives (contract §5.3 shape, kept here
//  so stdio connectors can be described before `AgentHarnessMCPServer` gains
//  `command`/`env`), and the rules that assemble a job's MCP server list.
//

import Foundation

// MARK: - Worker responses

/// One connected account of a toolkit, e.g. a second Gmail address.
nonisolated struct IntegrationAccount: Codable, Equatable, Identifiable, Sendable {
    let id: String
    /// Composio alias or generated word id (`gmail_red-castle`), when known.
    let label: String?
    /// Composio status: `ACTIVE`, `EXPIRED`, `FAILED`, `INACTIVE`, `DISABLED`, …
    let status: String

    var isActive: Bool { status == "ACTIVE" }
}

/// One supported toolkit (gmail, slack, …) with this user's accounts.
nonisolated struct IntegrationSummary: Codable, Equatable, Identifiable, Sendable {
    let toolkit: String
    let name: String
    let logoUrl: String?
    let connected: Bool
    let accounts: [IntegrationAccount]

    var id: String { toolkit }

    init(toolkit: String, name: String, logoUrl: String?, connected: Bool, accounts: [IntegrationAccount]) {
        self.toolkit = toolkit
        self.name = name
        self.logoUrl = logoUrl
        self.connected = connected
        self.accounts = accounts
    }

    /// Tolerant: a missing `accounts` or `connected` reads as none / false.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        toolkit = try container.decode(String.self, forKey: .toolkit)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? toolkit
        logoUrl = try container.decodeIfPresent(String.self, forKey: .logoUrl)
        connected = try container.decodeIfPresent(Bool.self, forKey: .connected) ?? false
        accounts = try container.decodeIfPresent([IntegrationAccount].self, forKey: .accounts) ?? []
    }
}

/// `GET /agent/integrations`
nonisolated struct IntegrationsListResponse: Codable, Equatable, Sendable {
    let integrations: [IntegrationSummary]
}

/// `POST /agent/composio/session`: an MCP endpoint for this user's Composio
/// session. The worker returns its own proxy URL (the upstream URL needs the
/// Composio project key, which never leaves the worker) and no headers; the
/// app adds its worker auth headers (see `IntegrationsMCPServerAssembly.composioServer`).
nonisolated struct ComposioMCPSessionResponse: Codable, Equatable, Sendable {
    let url: String
    let headers: [String: String]?
}

/// `POST /agent/integrations/connect`
nonisolated struct IntegrationsConnectResponse: Codable, Equatable, Sendable {
    let redirectUrl: String
}

/// `POST /agent/integrations/disconnect`
nonisolated struct IntegrationsDisconnectResponse: Codable, Equatable, Sendable {
    let ok: Bool
}

/// Every worker error body: `{error}`.
nonisolated struct IntegrationsWorkerErrorResponse: Codable, Equatable, Sendable {
    let error: String
}

// MARK: - MCP server configuration (contract §5.3)

/// What the harness `/turn` body takes per MCP server: exactly one of `url`
/// (Streamable HTTP, with `headers`) or `command` (stdio argv, with `env`).
nonisolated struct IntegrationsMCPServerConfiguration: Codable, Equatable, Sendable {
    let name: String
    let url: String?
    let headers: [String: String]?
    let command: [String]?
    let env: [String: String]?

    static func http(name: String, url: String, headers: [String: String]?) -> IntegrationsMCPServerConfiguration {
        IntegrationsMCPServerConfiguration(name: name, url: url, headers: headers, command: nil, env: nil)
    }

    static func stdio(name: String, command: [String], env: [String: String]?) -> IntegrationsMCPServerConfiguration {
        IntegrationsMCPServerConfiguration(name: name, url: nil, headers: nil, command: command, env: env)
    }
}

// MARK: - Job server assembly

nonisolated enum IntegrationsMCPServerAssembly {
    static let localDeskbuddyServerName = "deskbuddy"
    static let composioServerName = "composio"

    /// A Composio session is only worth creating when some toolkit is connected.
    static func shouldRequestComposioSession(integrations: [IntegrationSummary]) -> Bool {
        integrations.contains { $0.connected }
    }

    /// The `composio` server from the worker's session response. Worker auth
    /// headers are added only when the URL is on the worker's own origin, so
    /// the app token or access token never goes to a third party.
    static func composioServer(
        sessionResponse: ComposioMCPSessionResponse,
        workerBaseURL: String,
        workerAuthenticationHeaders: [String: String]
    ) -> IntegrationsMCPServerConfiguration? {
        guard let sessionURL = URL(string: sessionResponse.url),
              let sessionURLScheme = sessionURL.scheme?.lowercased(),
              sessionURLScheme == "https" || sessionURLScheme == "http",
              sessionURL.host != nil else {
            return nil
        }

        var mergedHeaders = sessionResponse.headers ?? [:]
        if let workerURL = URL(string: workerBaseURL), isSameOrigin(sessionURL, workerURL) {
            for (headerName, headerValue) in workerAuthenticationHeaders where mergedHeaders[headerName] == nil {
                mergedHeaders[headerName] = headerValue
            }
        }
        return .http(name: composioServerName, url: sessionResponse.url, headers: mergedHeaders.isEmpty ? nil : mergedHeaders)
    }

    /// Enabled custom connectors as servers, with their secrets merged in
    /// (the HTTP header value, the stdio env values). Disabled, invalid,
    /// reserved-name and duplicate-name connectors are skipped.
    static func customConnectorServers(
        customConnectors: [CustomMCPConnector],
        secretsByConnectorID: [String: CustomMCPConnectorSecrets]
    ) -> [IntegrationsMCPServerConfiguration] {
        var usedServerNames: Set<String> = [localDeskbuddyServerName, composioServerName]
        var customServers: [IntegrationsMCPServerConfiguration] = []

        for customConnector in customConnectors where customConnector.isEnabled {
            guard CustomMCPConnectorValidation.isWellFormedName(customConnector.name),
                  !usedServerNames.contains(customConnector.name) else { continue }
            let connectorSecrets = secretsByConnectorID[customConnector.id] ?? CustomMCPConnectorSecrets()

            switch customConnector.kind {
            case .http(let url, let headerName):
                var connectorHeaders: [String: String] = [:]
                if let headerName, !headerName.isEmpty,
                   let headerValue = connectorSecrets.headerValue, !headerValue.isEmpty {
                    connectorHeaders[headerName] = headerValue
                }
                customServers.append(.http(name: customConnector.name, url: url, headers: connectorHeaders.isEmpty ? nil : connectorHeaders))

            case .stdio(let command, let environmentVariableNames):
                guard !command.isEmpty else { continue }
                var connectorEnvironment: [String: String] = [:]
                for environmentVariableName in environmentVariableNames {
                    if let environmentValue = connectorSecrets.environmentValues[environmentVariableName] {
                        connectorEnvironment[environmentVariableName] = environmentValue
                    }
                }
                customServers.append(.stdio(name: customConnector.name, command: command, env: connectorEnvironment.isEmpty ? nil : connectorEnvironment))
            }
            usedServerNames.insert(customConnector.name)
        }
        return customServers
    }

    /// Everything after the local `deskbuddy` server, in order: `composio`
    /// (when present), then the enabled custom connectors.
    static func remoteAndCustomServers(
        composioServer: IntegrationsMCPServerConfiguration?,
        customConnectors: [CustomMCPConnector],
        secretsByConnectorID: [String: CustomMCPConnectorSecrets]
    ) -> [IntegrationsMCPServerConfiguration] {
        var assembledServers: [IntegrationsMCPServerConfiguration] = []
        if let composioServer {
            assembledServers.append(composioServer)
        }
        assembledServers.append(contentsOf: customConnectorServers(customConnectors: customConnectors, secretsByConnectorID: secretsByConnectorID))
        return assembledServers
    }

    private static func isSameOrigin(_ firstURL: URL, _ secondURL: URL) -> Bool {
        firstURL.scheme?.lowercased() == secondURL.scheme?.lowercased()
            && firstURL.host?.lowercased() == secondURL.host?.lowercased()
            && effectivePort(of: firstURL) == effectivePort(of: secondURL)
    }

    private static func effectivePort(of url: URL) -> Int? {
        if let explicitPort = url.port { return explicitPort }
        switch url.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
}
