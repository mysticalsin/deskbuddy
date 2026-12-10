//
//  CustomMCPConnectorStore.swift
//  leanring-buddy
//
//  Persists custom MCP connectors: the list (no secrets) as JSON in
//  UserDefaults `customMCPConnectors.v1`, each connector's secret values as
//  JSON in the secret store under account `mcp.connector.<id>`. The secret
//  store is injected so tests can use an in-memory one; the app passes
//  `KeychainStore.shared` (see IntegrationsController).
//

import Foundation

/// The slice of `KeychainStore` the connector store needs.
nonisolated protocol MCPConnectorSecretStoring: AnyObject {
    func set(_ data: Data, account: String)
    func data(account: String) -> Data?
    func remove(account: String)
}

nonisolated final class CustomMCPConnectorStore {
    static let connectorsUserDefaultsKey = "customMCPConnectors.v1"

    static func secretStoreAccount(forConnectorID connectorID: String) -> String {
        "mcp.connector.\(connectorID)"
    }

    private let userDefaults: UserDefaults
    private let secretStore: MCPConnectorSecretStoring
    private let makeConnectorID: () -> String

    init(
        userDefaults: UserDefaults,
        secretStore: MCPConnectorSecretStoring,
        makeConnectorID: @escaping () -> String = { UUID().uuidString.lowercased() }
    ) {
        self.userDefaults = userDefaults
        self.secretStore = secretStore
        self.makeConnectorID = makeConnectorID
    }

    // MARK: - Reading

    /// Saved connectors in the order they were added. Unreadable data reads as none.
    func loadConnectors() -> [CustomMCPConnector] {
        guard let storedConnectorsData = userDefaults.data(forKey: Self.connectorsUserDefaultsKey),
              let storedConnectors = try? JSONDecoder().decode([CustomMCPConnector].self, from: storedConnectorsData) else {
            return []
        }
        return storedConnectors
    }

    func secrets(forConnectorID connectorID: String) -> CustomMCPConnectorSecrets {
        guard let storedSecretsData = secretStore.data(account: Self.secretStoreAccount(forConnectorID: connectorID)),
              let storedSecrets = try? JSONDecoder().decode(CustomMCPConnectorSecrets.self, from: storedSecretsData) else {
            return CustomMCPConnectorSecrets()
        }
        return storedSecrets
    }

    /// Secrets of every connector, keyed by connector id (for job assembly).
    func secretsByConnectorID(for connectors: [CustomMCPConnector]) -> [String: CustomMCPConnectorSecrets] {
        var collectedSecrets: [String: CustomMCPConnectorSecrets] = [:]
        for connector in connectors {
            collectedSecrets[connector.id] = secrets(forConnectorID: connector.id)
        }
        return collectedSecrets
    }

    // MARK: - Writing

    /// Validates, saves the connector (enabled) and its secrets, and returns it.
    @discardableResult
    func addConnector(name: String, kind: CustomMCPConnector.Kind, secrets: CustomMCPConnectorSecrets) throws -> CustomMCPConnector {
        var existingConnectors = loadConnectors()
        try CustomMCPConnectorValidation.validate(
            name: name,
            kind: kind,
            secrets: secrets,
            existingConnectorNames: existingConnectors.map(\.name)
        )

        let newConnector = CustomMCPConnector(id: makeConnectorID(), name: name, kind: kind, isEnabled: true)
        if !secrets.isEmpty, let encodedSecrets = try? JSONEncoder().encode(secrets) {
            secretStore.set(encodedSecrets, account: Self.secretStoreAccount(forConnectorID: newConnector.id))
        }
        existingConnectors.append(newConnector)
        saveConnectors(existingConnectors)
        return newConnector
    }

    /// Removes the connector and its secrets.
    func removeConnector(id connectorID: String) {
        let remainingConnectors = loadConnectors().filter { $0.id != connectorID }
        saveConnectors(remainingConnectors)
        secretStore.remove(account: Self.secretStoreAccount(forConnectorID: connectorID))
    }

    func setConnectorEnabled(id connectorID: String, isEnabled: Bool) {
        var storedConnectors = loadConnectors()
        guard let connectorIndex = storedConnectors.firstIndex(where: { $0.id == connectorID }) else { return }
        storedConnectors[connectorIndex].isEnabled = isEnabled
        saveConnectors(storedConnectors)
    }

    private func saveConnectors(_ connectors: [CustomMCPConnector]) {
        guard let encodedConnectors = try? JSONEncoder().encode(connectors) else { return }
        userDefaults.set(encodedConnectors, forKey: Self.connectorsUserDefaultsKey)
    }
}
