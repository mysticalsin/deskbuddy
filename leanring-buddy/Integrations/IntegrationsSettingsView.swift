//
//  IntegrationsSettingsView.swift
//  leanring-buddy
//
//  Content of the "Integrations" window: connected apps (Composio, via the
//  worker) with Connect / Disconnect and refresh, and custom MCP connectors
//  with an add form (HTTP URL + optional secret header, or a stdio command +
//  env), an enable switch and remove. Dark `DS` look like the companion panel.
//

import SwiftUI

struct IntegrationsSettingsView: View {
    @ObservedObject var integrationsController: IntegrationsController
    /// Optional section shown above the connected apps (the browser
    /// connection), so the window has one scroll view for everything.
    var leadingSection: AnyView? = nil

    @State private var isAddConnectorFormVisible = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.xxl) {
                if let leadingSection {
                    leadingSection
                }
                connectedAppsSection
                customConnectorsSection
            }
            .padding(DS.Spacing.xxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.Colors.background)
        .preferredColorScheme(.dark)
    }

    // MARK: - Connected apps

    private var connectedAppsSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .center) {
                sectionTitle("Connected apps", subtitle: "Let background jobs use your accounts.")
                Spacer()
                if integrationsController.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                        .frame(width: 20, height: 20)
                }
                Button {
                    Task { await integrationsController.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .dsIconButtonStyle(size: 28, tooltip: "Refresh", tooltipAlignment: .trailing)
                .disabled(integrationsController.isRefreshing)
            }

            if let lastErrorMessage = integrationsController.lastErrorMessage {
                inlineMessage(lastErrorMessage, color: DS.Colors.destructiveText, iconSystemName: "exclamationmark.triangle.fill")
            }

            if integrationsController.isIntegrationsServiceUnavailable {
                inlineMessage(
                    "Connected apps aren't set up on the Deskbuddy worker yet (it needs a Composio key).",
                    color: DS.Colors.textSecondary,
                    iconSystemName: "info.circle"
                )
            } else if integrationsController.integrations.isEmpty && !integrationsController.isRefreshing {
                inlineMessage("No apps loaded yet. Press refresh to try again.", color: DS.Colors.textTertiary, iconSystemName: "tray")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(integrationsController.integrations.enumerated()), id: \.element.id) { integrationIndex, integration in
                        if integrationIndex > 0 {
                            Divider().overlay(DS.Colors.borderSubtle.opacity(0.6))
                        }
                        IntegrationRowView(integration: integration, integrationsController: integrationsController)
                    }
                }
                .background(sectionCardBackground)
            }
        }
    }

    // MARK: - Custom connectors

    private var customConnectorsSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            HStack(alignment: .center) {
                sectionTitle("Custom connectors", subtitle: "Your own MCP servers, available to background jobs.")
                Spacer()
                if !isAddConnectorFormVisible {
                    Button {
                        withAnimation(.easeOut(duration: DS.Animation.fast)) {
                            isAddConnectorFormVisible = true
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .buttonStyle(IntegrationsCompactButtonStyle(emphasis: .accent))
                }
            }

            if isAddConnectorFormVisible {
                CustomConnectorAddFormView(integrationsController: integrationsController) {
                    withAnimation(.easeOut(duration: DS.Animation.fast)) {
                        isAddConnectorFormVisible = false
                    }
                }
            }

            if integrationsController.customConnectors.isEmpty {
                if !isAddConnectorFormVisible {
                    inlineMessage("No custom connectors yet.", color: DS.Colors.textTertiary, iconSystemName: "puzzlepiece.extension")
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(integrationsController.customConnectors.enumerated()), id: \.element.id) { connectorIndex, customConnector in
                        if connectorIndex > 0 {
                            Divider().overlay(DS.Colors.borderSubtle.opacity(0.6))
                        }
                        CustomConnectorRowView(customConnector: customConnector, integrationsController: integrationsController)
                    }
                }
                .background(sectionCardBackground)
            }
        }
    }

    // MARK: - Shared pieces

    private func sectionTitle(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(DS.Colors.textPrimary)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textTertiary)
        }
    }

    private func inlineMessage(_ message: String, color: Color, iconSystemName: String) -> some View {
        HStack(alignment: .top, spacing: DS.Spacing.sm) {
            Image(systemName: iconSystemName)
                .font(.system(size: 12, weight: .medium))
            Text(message)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundColor(color)
        .padding(.vertical, DS.Spacing.xs)
    }

    private var sectionCardBackground: some View {
        RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
            .fill(DS.Colors.surface1)
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
    }
}

// MARK: - Integration row

private struct IntegrationRowView: View {
    let integration: IntegrationSummary
    @ObservedObject var integrationsController: IntegrationsController

    private var isWaitingForThisConnection: Bool {
        integrationsController.connectingToolkit == integration.toolkit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.md) {
                toolkitLogo
                VStack(alignment: .leading, spacing: 2) {
                    Text(integration.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DS.Colors.textPrimary)
                    Text(integration.connected ? "Connected" : "Not connected")
                        .font(.system(size: 11))
                        .foregroundColor(integration.connected ? DS.Colors.success : DS.Colors.textTertiary)
                }
                Spacer()
                connectControl
            }

            ForEach(integration.accounts) { integrationAccount in
                accountRow(integrationAccount)
            }
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
    }

    @ViewBuilder
    private var connectControl: some View {
        if isWaitingForThisConnection {
            HStack(spacing: DS.Spacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                    .frame(width: 16, height: 16)
                Text("Finish in your browser…")
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textSecondary)
                Button("Stop") {
                    integrationsController.cancelPendingConnection()
                }
                .buttonStyle(IntegrationsCompactButtonStyle(emphasis: .neutral))
            }
        } else {
            Button(integration.connected ? "Add account" : "Connect") {
                Task { await integrationsController.connect(toolkit: integration.toolkit) }
            }
            .buttonStyle(IntegrationsCompactButtonStyle(emphasis: integration.connected ? .neutral : .accent))
            .disabled(integrationsController.connectingToolkit != nil)
        }
    }

    private func accountRow(_ integrationAccount: IntegrationAccount) -> some View {
        let isDisconnecting = integrationsController.disconnectingAccountIDs.contains(integrationAccount.id)
        return HStack(spacing: DS.Spacing.sm) {
            Circle()
                .fill(integrationAccount.isActive ? DS.Colors.success : DS.Colors.warning)
                .frame(width: 6, height: 6)
            Text(integrationAccount.label ?? integrationAccount.id)
                .font(.system(size: 12))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if !integrationAccount.isActive {
                Text(integrationAccount.status.lowercased())
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.warningText)
            }
            Spacer()
            Button(isDisconnecting ? "Disconnecting…" : "Disconnect") {
                Task { await integrationsController.disconnect(accountID: integrationAccount.id) }
            }
            .buttonStyle(IntegrationsCompactButtonStyle(emphasis: .destructive))
            .disabled(isDisconnecting)
        }
        .padding(.leading, 40)
    }

    @ViewBuilder
    private var toolkitLogo: some View {
        let logoPlaceholder = RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
            .fill(DS.Colors.surface3)
            .overlay(
                Text(String(integration.name.prefix(1)))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(DS.Colors.textSecondary)
            )
        if let logoUrl = integration.logoUrl, let logoURL = URL(string: logoUrl) {
            AsyncImage(url: logoURL) { logoImage in
                logoImage.resizable().scaledToFit()
            } placeholder: {
                logoPlaceholder
            }
            .frame(width: 28, height: 28)
            .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous))
        } else {
            logoPlaceholder.frame(width: 28, height: 28)
        }
    }
}

// MARK: - Custom connector row

private struct CustomConnectorRowView: View {
    let customConnector: CustomMCPConnector
    @ObservedObject var integrationsController: IntegrationsController

    @State private var isConfirmingRemoval = false

    private var transportLabel: String {
        switch customConnector.kind {
        case .http: return "HTTP"
        case .stdio: return "Command"
        }
    }

    var body: some View {
        HStack(spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Spacing.sm) {
                    Text(customConnector.name)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundColor(customConnector.isEnabled ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                    Text(transportLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(DS.Colors.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(DS.Colors.surface3))
                }
                Text(CustomMCPConnectorInputParsing.summary(of: customConnector.kind))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()

            if isConfirmingRemoval {
                Button("Remove") {
                    integrationsController.removeCustomConnector(id: customConnector.id)
                }
                .buttonStyle(IntegrationsCompactButtonStyle(emphasis: .destructive))
                Button("Cancel") {
                    isConfirmingRemoval = false
                }
                .buttonStyle(IntegrationsCompactButtonStyle(emphasis: .neutral))
            } else {
                Toggle("", isOn: Binding(
                    get: { customConnector.isEnabled },
                    set: { integrationsController.setCustomConnectorEnabled(id: customConnector.id, isEnabled: $0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(DS.Colors.accent)
                .scaleEffect(0.8)
                .pointerCursor()

                Button {
                    isConfirmingRemoval = true
                } label: {
                    Image(systemName: "trash")
                }
                .dsIconButtonStyle(size: 26, isDestructiveOnHover: true, tooltip: "Remove", tooltipAlignment: .trailing)
            }
        }
        .padding(.horizontal, DS.Spacing.lg)
        .padding(.vertical, DS.Spacing.md)
    }
}

// MARK: - Add form

private struct CustomConnectorAddFormView: View {
    enum ConnectorTransport: String, CaseIterable, Identifiable {
        case http = "HTTP URL"
        case stdio = "Command"
        var id: String { rawValue }
    }

    @ObservedObject var integrationsController: IntegrationsController
    let onFinished: () -> Void

    @State private var connectorNameInput = ""
    @State private var selectedTransport: ConnectorTransport = .http
    @State private var httpURLInput = ""
    @State private var headerNameInput = ""
    @State private var headerSecretValueInput = ""
    @State private var commandLineInput = ""
    @State private var environmentAssignmentsInput = ""
    @State private var validationErrorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.md) {
            formField(label: "Name", hint: "lowercase, e.g. my_tracker") {
                formTextField(placeholder: "my_tracker", text: $connectorNameInput, isMonospaced: true)
            }

            Picker("", selection: $selectedTransport) {
                ForEach(ConnectorTransport.allCases) { connectorTransport in
                    Text(connectorTransport.rawValue).tag(connectorTransport)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .pointerCursor()

            switch selectedTransport {
            case .http:
                formField(label: "URL", hint: "Streamable HTTP endpoint") {
                    formTextField(placeholder: "https://example.com/mcp", text: $httpURLInput, isMonospaced: true)
                }
                HStack(alignment: .top, spacing: DS.Spacing.md) {
                    formField(label: "Header name", hint: "optional") {
                        formTextField(placeholder: "Authorization", text: $headerNameInput, isMonospaced: true)
                    }
                    formField(label: "Header value", hint: "kept in the Keychain") {
                        formSecureField(placeholder: "Bearer …", text: $headerSecretValueInput)
                    }
                }
            case .stdio:
                formField(label: "Command", hint: "the program and its arguments") {
                    formTextField(placeholder: "npx -y @acme/mcp-server", text: $commandLineInput, isMonospaced: true)
                }
                formField(label: "Environment", hint: "NAME=value per line; values are kept in the Keychain") {
                    TextEditor(text: $environmentAssignmentsInput)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(DS.Colors.textPrimary)
                        .scrollContentBackground(.hidden)
                        .frame(height: 72)
                        .padding(.horizontal, DS.Spacing.sm)
                        .padding(.vertical, DS.Spacing.xs)
                        .background(formFieldBackground)
                }
            }

            if let validationErrorMessage {
                Text(validationErrorMessage)
                    .font(.system(size: 12))
                    .foregroundColor(DS.Colors.destructiveText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: DS.Spacing.sm) {
                Spacer()
                Button("Cancel", action: onFinished)
                    .buttonStyle(IntegrationsCompactButtonStyle(emphasis: .neutral))
                Button("Save connector", action: saveConnector)
                    .buttonStyle(IntegrationsCompactButtonStyle(emphasis: .accent))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .fill(DS.Colors.surface1)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                        .stroke(DS.Colors.borderStrong, lineWidth: 0.5)
                )
        )
    }

    private func saveConnector() {
        let trimmedConnectorName = connectorNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch selectedTransport {
            case .http:
                let trimmedHeaderName = headerNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                try integrationsController.addCustomConnector(
                    name: trimmedConnectorName,
                    kind: .http(
                        url: httpURLInput.trimmingCharacters(in: .whitespacesAndNewlines),
                        headerName: trimmedHeaderName.isEmpty ? nil : trimmedHeaderName
                    ),
                    secrets: CustomMCPConnectorSecrets(headerValue: trimmedHeaderName.isEmpty ? nil : headerSecretValueInput)
                )
            case .stdio:
                guard let parsedCommand = CustomMCPConnectorInputParsing.splitCommandLine(commandLineInput) else {
                    throw CustomMCPConnectorValidationError.unbalancedQuotesInCommand
                }
                let parsedEnvironment = try CustomMCPConnectorInputParsing.parseEnvironmentAssignments(environmentAssignmentsInput)
                try integrationsController.addCustomConnector(
                    name: trimmedConnectorName,
                    kind: .stdio(command: parsedCommand, environmentVariableNames: parsedEnvironment.keys.sorted()),
                    secrets: CustomMCPConnectorSecrets(environmentValues: parsedEnvironment)
                )
            }
            validationErrorMessage = nil
            onFinished()
        } catch {
            validationErrorMessage = error.localizedDescription
        }
    }

    private func formField<FieldContent: View>(label: String, hint: String, @ViewBuilder content: () -> FieldContent) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(spacing: DS.Spacing.sm) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DS.Colors.textSecondary)
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func formTextField(placeholder: String, text: Binding<String>, isMonospaced: Bool) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13, design: isMonospaced ? .monospaced : .default))
            .foregroundColor(DS.Colors.textPrimary)
            .autocorrectionDisabled()
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(formFieldBackground)
    }

    private func formSecureField(placeholder: String, text: Binding<String>) -> some View {
        SecureField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(DS.Colors.textPrimary)
            .padding(.horizontal, DS.Spacing.md)
            .padding(.vertical, DS.Spacing.sm)
            .background(formFieldBackground)
    }

    private var formFieldBackground: some View {
        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
            .fill(Color.white.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .stroke(DS.Colors.borderSubtle, lineWidth: 0.5)
            )
    }
}

// MARK: - Compact button style

/// Small capsule button for rows and forms: hover brightens the fill, press
/// shrinks it slightly, and the pointer becomes a hand (disabled: dimmed, arrow).
private struct IntegrationsCompactButtonStyle: ButtonStyle {
    enum Emphasis {
        case accent
        case neutral
        case destructive
    }

    let emphasis: Emphasis

    func makeBody(configuration: Configuration) -> some View {
        IntegrationsCompactButton(configuration: configuration, emphasis: emphasis)
    }

    private struct IntegrationsCompactButton: View {
        let configuration: ButtonStyleConfiguration
        let emphasis: Emphasis

        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(foregroundColor)
                .padding(.horizontal, DS.Spacing.md)
                .padding(.vertical, 5)
                .background(Capsule().fill(backgroundColor))
                .overlay(Capsule().stroke(borderColor, lineWidth: 0.5))
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(.easeOut(duration: DS.Animation.fast), value: configuration.isPressed)
                .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
                .contentShape(Capsule())
                .onHover { isHovering in
                    isHovered = isHovering && isEnabled
                }
                .pointerCursor(isEnabled: isEnabled)
        }

        private var isHighlighted: Bool { isHovered || configuration.isPressed }

        private var foregroundColor: Color {
            switch emphasis {
            case .accent: return DS.Colors.textOnAccent
            case .neutral: return isHighlighted ? DS.Colors.textPrimary : DS.Colors.textSecondary
            case .destructive: return isHighlighted ? .white : DS.Colors.destructiveText
            }
        }

        private var backgroundColor: Color {
            switch emphasis {
            case .accent: return isHighlighted ? DS.Colors.accentHover : DS.Colors.accent
            case .neutral: return isHighlighted ? DS.Colors.surface3 : DS.Colors.surface2
            case .destructive: return DS.Colors.destructive.opacity(isHighlighted ? 0.30 : 0.10)
            }
        }

        private var borderColor: Color {
            switch emphasis {
            case .accent: return Color.clear
            case .neutral: return isHighlighted ? DS.Colors.borderStrong : DS.Colors.borderSubtle
            case .destructive: return DS.Colors.destructive.opacity(isHighlighted ? 0.40 : 0.15)
            }
        }
    }
}
