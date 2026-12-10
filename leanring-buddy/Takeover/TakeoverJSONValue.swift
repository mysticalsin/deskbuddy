//
//  TakeoverJSONValue.swift
//  leanring-buddy
//
//  A small lossless JSON tree. The takeover loop must send the model's
//  assistant content back exactly as it arrived (thinking blocks included,
//  or the API drops them), so responses are kept as this tree instead of
//  being decoded into lossy structs. Pure Foundation for the logic tests.
//

import Foundation

nonisolated enum TakeoverJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([TakeoverJSONValue])
    case object([String: TakeoverJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let numberValue = try? container.decode(Double.self) {
            self = .number(numberValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? container.decode([TakeoverJSONValue].self) {
            self = .array(arrayValue)
        } else {
            self = .object(try container.decode([String: TakeoverJSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let boolValue): try container.encode(boolValue)
        case .number(let numberValue):
            // Whole numbers go out as integers so ids and counts stay ints.
            if numberValue.rounded() == numberValue, abs(numberValue) < 9_007_199_254_740_992 {
                try container.encode(Int64(numberValue))
            } else {
                try container.encode(numberValue)
            }
        case .string(let stringValue): try container.encode(stringValue)
        case .array(let arrayValue): try container.encode(arrayValue)
        case .object(let objectValue): try container.encode(objectValue)
        }
    }

    subscript(key: String) -> TakeoverJSONValue? {
        if case .object(let objectValue) = self { return objectValue[key] }
        return nil
    }

    var stringValue: String? {
        if case .string(let stringValue) = self { return stringValue }
        return nil
    }

    var numberValue: Double? {
        if case .number(let numberValue) = self { return numberValue }
        return nil
    }

    var arrayValue: [TakeoverJSONValue]? {
        if case .array(let arrayValue) = self { return arrayValue }
        return nil
    }

    /// Encodes with sorted keys and unescaped slashes (base64 stays compact).
    func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
