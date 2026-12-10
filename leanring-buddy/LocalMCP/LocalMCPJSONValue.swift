//
//  LocalMCPJSONValue.swift
//  leanring-buddy
//
//  Pure (Foundation-only) JSON tree for the local MCP server. JSON-RPC ids,
//  tool arguments and browser results are arbitrary JSON, and the bridge has
//  to pass them through without losing anything, so they travel as this
//  Sendable enum instead of `Any`.
//
//  Whole numbers encode without a fraction (`812`, not `812.0`) so tab ids and
//  JSON-RPC ids round-trip exactly. Objects encode with sorted keys so the
//  output is deterministic.
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

nonisolated enum LocalMCPJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([LocalMCPJSONValue])
    case object([String: LocalMCPJSONValue])

    init(from decoder: Decoder) throws {
        let singleValueContainer = try decoder.singleValueContainer()
        if singleValueContainer.decodeNil() {
            self = .null
        } else if let boolValue = try? singleValueContainer.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let numberValue = try? singleValueContainer.decode(Double.self) {
            self = .number(numberValue)
        } else if let stringValue = try? singleValueContainer.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? singleValueContainer.decode([LocalMCPJSONValue].self) {
            self = .array(arrayValue)
        } else if let objectValue = try? singleValueContainer.decode([String: LocalMCPJSONValue].self) {
            self = .object(objectValue)
        } else {
            throw DecodingError.dataCorruptedError(in: singleValueContainer, debugDescription: "Not a JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var singleValueContainer = encoder.singleValueContainer()
        switch self {
        case .null:
            try singleValueContainer.encodeNil()
        case .bool(let boolValue):
            try singleValueContainer.encode(boolValue)
        case .number(let numberValue):
            // Integers within the exactly-representable range encode as
            // integers so ids and tab ids keep their JSON shape.
            if numberValue.rounded() == numberValue && abs(numberValue) < 9_007_199_254_740_992 {
                try singleValueContainer.encode(Int64(numberValue))
            } else {
                try singleValueContainer.encode(numberValue)
            }
        case .string(let stringValue):
            try singleValueContainer.encode(stringValue)
        case .array(let arrayValue):
            try singleValueContainer.encode(arrayValue)
        case .object(let objectValue):
            try singleValueContainer.encode(objectValue)
        }
    }

    // MARK: - Parsing and serialising

    static func parse(_ jsonData: Data) throws -> LocalMCPJSONValue {
        try JSONDecoder().decode(LocalMCPJSONValue.self, from: jsonData)
    }

    func serializedData() -> Data {
        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding a JSON tree cannot fail: every case maps to a JSON value
        // (non-finite numbers never come out of the decoder).
        return (try? jsonEncoder.encode(self)) ?? Data("null".utf8)
    }

    func serializedString() -> String {
        String(decoding: serializedData(), as: UTF8.self)
    }

    // MARK: - Convenience accessors

    subscript(key: String) -> LocalMCPJSONValue? {
        if case .object(let objectValue) = self { return objectValue[key] }
        return nil
    }

    var objectValue: [String: LocalMCPJSONValue]? {
        if case .object(let objectValue) = self { return objectValue }
        return nil
    }

    var arrayValue: [LocalMCPJSONValue]? {
        if case .array(let arrayValue) = self { return arrayValue }
        return nil
    }

    var stringValue: String? {
        if case .string(let stringValue) = self { return stringValue }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let boolValue) = self { return boolValue }
        return nil
    }

    var numberValue: Double? {
        if case .number(let numberValue) = self { return numberValue }
        return nil
    }

    /// The number as an Int when it is a whole number.
    var integerValue: Int? {
        guard case .number(let numberValue) = self,
              numberValue.rounded() == numberValue,
              abs(numberValue) < 9_007_199_254_740_992 else { return nil }
        return Int(numberValue)
    }

    static func integer(_ integerValue: Int) -> LocalMCPJSONValue {
        .number(Double(integerValue))
    }
}
