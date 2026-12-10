//
//  CustomMCPConnector.swift
//  leanring-buddy
//
//  Pure (Foundation-only) model for a user-added MCP server ("custom
//  connector"): either Streamable HTTP (URL + optional auth header name) or a
//  stdio command (argv + env variable names). Secret values (the header value,
//  the env values) are not part of this model; they live in the Keychain as
//  `CustomMCPConnectorSecrets` (see CustomMCPConnectorStore). Also holds the
//  validation rules and the form-input parsing (command line, KEY=value lines).
//

import Foundation

nonisolated struct CustomMCPConnector: Codable, Equatable, Identifiable, Sendable {
    nonisolated enum Kind: Codable, Equatable, Sendable {
        /// Streamable HTTP endpoint. `headerName` (e.g. `Authorization`) is
        /// sent with the secret header value from the Keychain.
        case http(url: String, headerName: String?)
        /// Local process speaking MCP over stdio. Only the env variable names
        /// are stored here; their values are secrets.
        case stdio(command: [String], environmentVariableNames: [String])
    }

    let id: String
    var name: String
    var kind: Kind
    var isEnabled: Bool
}

/// Secret values of one connector, stored as JSON in the Keychain account
/// `mcp.connector.<id>`.
nonisolated struct CustomMCPConnectorSecrets: Codable, Equatable, Sendable {
    var headerValue: String?
    var environmentValues: [String: String]

    init(headerValue: String? = nil, environmentValues: [String: String] = [:]) {
        self.headerValue = headerValue
        self.environmentValues = environmentValues
    }

    var isEmpty: Bool {
        (headerValue ?? "").isEmpty && environmentValues.isEmpty
    }
}

nonisolated enum CustomMCPConnectorValidationError: LocalizedError, Equatable {
    case invalidName
    case reservedName
    case duplicateName
    case invalidURL
    case invalidHeaderName
    case missingHeaderValue
    case emptyCommand
    case unbalancedQuotesInCommand
    case invalidEnvironmentLine(lineNumber: Int)
    case invalidEnvironmentVariableName
    case environmentValueWithoutName

    var errorDescription: String? {
        switch self {
        case .invalidName:
            return "Names start with a lowercase letter and use only a–z, 0–9 and _ (up to 32 characters)."
        case .reservedName:
            return "“deskbuddy” and “composio” are reserved names."
        case .duplicateName:
            return "Another connector already uses this name."
        case .invalidURL:
            return "Enter a full http:// or https:// URL."
        case .invalidHeaderName:
            return "Header names use only letters, digits and -."
        case .missingHeaderValue:
            return "Enter the header value (it is stored in the Keychain)."
        case .emptyCommand:
            return "Enter the command to run."
        case .unbalancedQuotesInCommand:
            return "The command has an unclosed quote."
        case .invalidEnvironmentLine(let lineNumber):
            return "Line \(lineNumber) of the environment must look like NAME=value."
        case .invalidEnvironmentVariableName:
            return "Environment variable names use letters, digits and _, and don't start with a digit."
        case .environmentValueWithoutName:
            return "Every environment value needs a variable name."
        }
    }
}

nonisolated enum CustomMCPConnectorValidation {
    static let reservedNames: Set<String> = [
        IntegrationsMCPServerAssembly.localDeskbuddyServerName,
        IntegrationsMCPServerAssembly.composioServerName,
    ]

    /// `^[a-z][a-z0-9_]{0,31}$` (contract §5.2), checked by hand to keep it obvious.
    static func isWellFormedName(_ candidateName: String) -> Bool {
        let nameScalars = Array(candidateName.unicodeScalars)
        guard let firstScalar = nameScalars.first, nameScalars.count <= 32 else { return false }
        guard ("a"..."z").contains(firstScalar) else { return false }
        return nameScalars.dropFirst().allSatisfy { nameScalar in
            ("a"..."z").contains(nameScalar) || ("0"..."9").contains(nameScalar) || nameScalar == "_"
        }
    }

    static func validateName(_ candidateName: String, existingConnectorNames: [String]) throws {
        guard isWellFormedName(candidateName) else { throw CustomMCPConnectorValidationError.invalidName }
        guard !reservedNames.contains(candidateName) else { throw CustomMCPConnectorValidationError.reservedName }
        guard !existingConnectorNames.contains(candidateName) else { throw CustomMCPConnectorValidationError.duplicateName }
    }

    static func isValidHeaderName(_ candidateHeaderName: String) -> Bool {
        !candidateHeaderName.isEmpty && candidateHeaderName.unicodeScalars.allSatisfy { headerScalar in
            ("a"..."z").contains(headerScalar) || ("A"..."Z").contains(headerScalar) || ("0"..."9").contains(headerScalar) || headerScalar == "-"
        }
    }

    static func isValidEnvironmentVariableName(_ candidateVariableName: String) -> Bool {
        let variableScalars = Array(candidateVariableName.unicodeScalars)
        guard let firstScalar = variableScalars.first else { return false }
        let isLetterOrUnderscore: (Unicode.Scalar) -> Bool = { variableScalar in
            ("a"..."z").contains(variableScalar) || ("A"..."Z").contains(variableScalar) || variableScalar == "_"
        }
        guard isLetterOrUnderscore(firstScalar) else { return false }
        return variableScalars.dropFirst().allSatisfy { isLetterOrUnderscore($0) || ("0"..."9").contains($0) }
    }

    static func isValidHTTPURL(_ candidateURLText: String) -> Bool {
        guard let candidateURL = URL(string: candidateURLText),
              let urlScheme = candidateURL.scheme?.lowercased(),
              urlScheme == "http" || urlScheme == "https",
              let urlHost = candidateURL.host, !urlHost.isEmpty else {
            return false
        }
        return true
    }

    /// Full check of a connector about to be saved.
    static func validate(
        name: String,
        kind: CustomMCPConnector.Kind,
        secrets: CustomMCPConnectorSecrets,
        existingConnectorNames: [String]
    ) throws {
        try validateName(name, existingConnectorNames: existingConnectorNames)
        switch kind {
        case .http(let url, let headerName):
            guard isValidHTTPURL(url) else { throw CustomMCPConnectorValidationError.invalidURL }
            if let headerName {
                guard isValidHeaderName(headerName) else { throw CustomMCPConnectorValidationError.invalidHeaderName }
                guard let headerValue = secrets.headerValue, !headerValue.isEmpty else {
                    throw CustomMCPConnectorValidationError.missingHeaderValue
                }
            }
        case .stdio(let command, let environmentVariableNames):
            guard let executable = command.first, !executable.isEmpty else { throw CustomMCPConnectorValidationError.emptyCommand }
            guard environmentVariableNames.allSatisfy(isValidEnvironmentVariableName) else {
                throw CustomMCPConnectorValidationError.invalidEnvironmentVariableName
            }
            guard Set(secrets.environmentValues.keys).isSubset(of: Set(environmentVariableNames)) else {
                throw CustomMCPConnectorValidationError.environmentValueWithoutName
            }
        }
    }
}

// MARK: - Form input parsing

nonisolated enum CustomMCPConnectorInputParsing {
    /// Splits a command line into argv: whitespace separates arguments,
    /// single or double quotes group them, a backslash outside single quotes
    /// escapes the next character. Nil when a quote is left open.
    static func splitCommandLine(_ commandLineText: String) -> [String]? {
        var parsedArguments: [String] = []
        var currentArgument = ""
        var isInsideArgument = false
        var openQuoteCharacter: Character?
        var isEscapingNextCharacter = false

        for character in commandLineText {
            if isEscapingNextCharacter {
                currentArgument.append(character)
                isEscapingNextCharacter = false
                isInsideArgument = true
                continue
            }
            if let activeQuoteCharacter = openQuoteCharacter {
                if character == activeQuoteCharacter {
                    openQuoteCharacter = nil
                } else if character == "\\" && activeQuoteCharacter == "\"" {
                    isEscapingNextCharacter = true
                } else {
                    currentArgument.append(character)
                }
                continue
            }
            if character == "\"" || character == "'" {
                openQuoteCharacter = character
                isInsideArgument = true
            } else if character == "\\" {
                isEscapingNextCharacter = true
            } else if character.isWhitespace {
                if isInsideArgument {
                    parsedArguments.append(currentArgument)
                    currentArgument = ""
                    isInsideArgument = false
                }
            } else {
                currentArgument.append(character)
                isInsideArgument = true
            }
        }

        if openQuoteCharacter != nil || isEscapingNextCharacter { return nil }
        if isInsideArgument { parsedArguments.append(currentArgument) }
        return parsedArguments
    }

    /// Parses `NAME=value` lines (blank lines and `#` comments skipped; the
    /// value is everything after the first `=`, trimmed of surrounding
    /// spaces). A later line for the same name wins.
    static func parseEnvironmentAssignments(_ environmentText: String) throws -> [String: String] {
        var parsedEnvironment: [String: String] = [:]
        let environmentLines = environmentText.components(separatedBy: .newlines)
        for (lineIndex, environmentLine) in environmentLines.enumerated() {
            let trimmedLine = environmentLine.trimmingCharacters(in: .whitespaces)
            if trimmedLine.isEmpty || trimmedLine.hasPrefix("#") { continue }
            guard let equalsSignIndex = trimmedLine.firstIndex(of: "=") else {
                throw CustomMCPConnectorValidationError.invalidEnvironmentLine(lineNumber: lineIndex + 1)
            }
            let variableName = trimmedLine[..<equalsSignIndex].trimmingCharacters(in: .whitespaces)
            guard CustomMCPConnectorValidation.isValidEnvironmentVariableName(variableName) else {
                throw CustomMCPConnectorValidationError.invalidEnvironmentLine(lineNumber: lineIndex + 1)
            }
            parsedEnvironment[variableName] = trimmedLine[trimmedLine.index(after: equalsSignIndex)...].trimmingCharacters(in: .whitespaces)
        }
        return parsedEnvironment
    }

    /// One line for a connector row: the URL, or the command line.
    static func summary(of connectorKind: CustomMCPConnector.Kind) -> String {
        switch connectorKind {
        case .http(let url, _):
            return url
        case .stdio(let command, _):
            return command.map { argument in
                argument.contains(where: { $0.isWhitespace }) || argument.isEmpty ? "\"\(argument)\"" : argument
            }.joined(separator: " ")
        }
    }
}
