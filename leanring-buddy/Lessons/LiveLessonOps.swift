//
//  LiveLessonOps.swift
//  leanring-buddy
//
//  Pure (Foundation-only). The locked op set of a live lesson (L2) and the
//  validator that enforces it. The model streams "beats", one JSON object per
//  line: {"say": "...", "ops": [ ... ]}. `say` is what Deskbuddy speaks; `ops`
//  build and move the hologram while it is spoken. The ops are:
//
//    part{id, shape, size, position, rotation, color, parent?}  add a 3D part
//    label{partId, text}                                         name a part
//    flow{from, to}                                              animated arrow
//    highlight{partId}                                           pulse a part
//    camera{position, target}                                    move the view
//    photo{query}                                                a real picture
//
//  Anything outside this set, or outside the limits below, is skipped with a
//  reason (never a failure): a lesson with one bad op still plays.
//
//  `nonisolated` because the app target defaults to MainActor isolation.
//

import Foundation

nonisolated enum LiveLessonShape: String, Equatable, Sendable {
    case box, cylinder, sphere, cone, torus, tube

    /// How many numbers `size` needs: box [width, height, depth]; cylinder,
    /// cone and tube [radius, height]; sphere [radius]; torus [radius, tube radius].
    var requiredSizeValueCount: Int {
        switch self {
        case .box: return 3
        case .cylinder, .cone, .tube, .torus: return 2
        case .sphere: return 1
        }
    }
}

nonisolated struct LiveLessonPart: Equatable, Sendable {
    let id: String
    let shape: LiveLessonShape
    let size: [Double]
    let position: [Double]
    /// Euler angles in radians.
    let rotation: [Double]
    /// "#rgb" or "#rrggbb".
    let color: String
    let parentID: String?
}

nonisolated enum LiveLessonOp: Equatable, Sendable {
    case part(LiveLessonPart)
    case label(partID: String, text: String)
    case flow(fromID: String, toID: String)
    case highlight(partID: String)
    case camera(position: [Double], target: [Double])
    case photo(query: String)
}

nonisolated struct LiveLessonBeat: Equatable, Sendable {
    let say: String
    let ops: [LiveLessonOp]

    /// The part labels of this beat as callouts, so `LessonLabelTiming` can
    /// reveal each one when the voice says the part.
    var callouts: [LessonCallout] {
        ops.compactMap { operation in
            if case .label(let partID, let text) = operation { return LessonCallout(target: partID, label: text) }
            return nil
        }
    }

    /// The first `photo` query of the beat, if any.
    var photoQuery: String? {
        for operation in ops {
            if case .photo(let query) = operation { return query }
        }
        return nil
    }

    /// The beat as the page's `__live.addBeat` takes it (see lesson-live.js).
    var pageJSONObject: [String: Any] {
        let pageOps: [[String: Any]] = ops.map { operation in
            switch operation {
            case .part(let part):
                var partFields: [String: Any] = [
                    "op": "part", "id": part.id, "shape": part.shape.rawValue, "size": part.size,
                    "position": part.position, "rotation": part.rotation, "color": part.color,
                ]
                if let parentID = part.parentID { partFields["parent"] = parentID }
                return partFields
            case .label(let partID, let text):
                return ["op": "label", "partId": partID, "text": text]
            case .flow(let fromID, let toID):
                return ["op": "flow", "from": fromID, "to": toID]
            case .highlight(let partID):
                return ["op": "highlight", "partId": partID]
            case .camera(let position, let target):
                return ["op": "camera", "position": position, "target": target]
            case .photo(let query):
                return ["op": "photo", "query": query]
            }
        }
        return ["say": say, "ops": pageOps]
    }
}

nonisolated struct LessonBeatValidationResult: Sendable {
    /// nil when the beat itself is unusable (no `say` text).
    let beat: LiveLessonBeat?
    /// One human-readable reason per skipped op (or the dropped beat), for the log.
    let skippedReasons: [String]
}

/// Validates beats one at a time and remembers which part ids exist, so later
/// beats may refer to earlier parts and the lesson-wide part limit holds.
nonisolated struct LessonBeatValidator {
    static let maximumPartCount = 60
    static let maximumOpsPerBeat = 40
    static let maximumSayLength = 600
    static let maximumLabelLength = 40
    static let maximumPhotoQueryLength = 100
    static let maximumPartIDLength = 40
    /// Positions and sizes beyond this are a mistake (the stage is a few units wide).
    static let maximumAbsoluteValue = 1000.0
    static let defaultPartColor = "#9fd8ff"

    private var knownPartIDs: Set<String> = []

    mutating func validate(beatObject: [String: Any]) -> LessonBeatValidationResult {
        guard let rawSay = beatObject["say"] as? String,
              !rawSay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return LessonBeatValidationResult(beat: nil, skippedReasons: ["beat dropped: it has no say text"])
        }
        let say = String(rawSay.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumSayLength))

        var acceptedOps: [LiveLessonOp] = []
        var skippedReasons: [String] = []
        let rawOps = (beatObject["ops"] as? [Any]) ?? []
        for (opPosition, rawOp) in rawOps.enumerated() {
            if opPosition >= Self.maximumOpsPerBeat {
                skippedReasons.append("ops beyond \(Self.maximumOpsPerBeat) in one beat were ignored")
                break
            }
            switch validateOp(rawOp) {
            case .success(let acceptedOp): acceptedOps.append(acceptedOp)
            case .failure(let reason): skippedReasons.append(reason.text)
            }
        }
        return LessonBeatValidationResult(beat: LiveLessonBeat(say: say, ops: acceptedOps), skippedReasons: skippedReasons)
    }

    private struct SkipReason: Error { let text: String }

    private mutating func validateOp(_ rawOp: Any) -> Result<LiveLessonOp, SkipReason> {
        guard let opFields = rawOp as? [String: Any] else { return .failure(SkipReason(text: "op skipped: not a JSON object")) }
        guard let opName = opFields["op"] as? String else { return .failure(SkipReason(text: "op skipped: missing op name")) }
        switch opName {
        case "part": return validatePart(opFields)
        case "label":
            guard let partID = knownPart(opFields["partId"], opName: "label") else { return unknownPartFailure(opFields["partId"], opName: "label") }
            let text = (opFields["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return .failure(SkipReason(text: "label skipped: empty text")) }
            return .success(.label(partID: partID, text: String(text.prefix(Self.maximumLabelLength))))
        case "flow":
            guard let fromID = knownPart(opFields["from"], opName: "flow") else { return unknownPartFailure(opFields["from"], opName: "flow") }
            guard let toID = knownPart(opFields["to"], opName: "flow") else { return unknownPartFailure(opFields["to"], opName: "flow") }
            return .success(.flow(fromID: fromID, toID: toID))
        case "highlight":
            guard let partID = knownPart(opFields["partId"], opName: "highlight") else { return unknownPartFailure(opFields["partId"], opName: "highlight") }
            return .success(.highlight(partID: partID))
        case "camera":
            guard let position = Self.finiteNumbers(opFields["position"], count: 3) else {
                return .failure(SkipReason(text: "camera skipped: position must be 3 finite numbers within ±\(Int(Self.maximumAbsoluteValue))"))
            }
            guard let target = Self.finiteNumbers(opFields["target"], count: 3) else {
                return .failure(SkipReason(text: "camera skipped: target must be 3 finite numbers within ±\(Int(Self.maximumAbsoluteValue))"))
            }
            return .success(.camera(position: position, target: target))
        case "photo":
            let query = (opFields["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !query.isEmpty else { return .failure(SkipReason(text: "photo skipped: empty query")) }
            return .success(.photo(query: String(query.prefix(Self.maximumPhotoQueryLength))))
        default:
            return .failure(SkipReason(text: "unknown op '\(opName.prefix(30))' skipped"))
        }
    }

    private mutating func validatePart(_ opFields: [String: Any]) -> Result<LiveLessonOp, SkipReason> {
        guard let id = opFields["id"] as? String, Self.isValidPartID(id) else {
            return .failure(SkipReason(text: "part skipped: invalid id (use 1 to \(Self.maximumPartIDLength) letters, digits, _ or -)"))
        }
        guard !knownPartIDs.contains(id) else { return .failure(SkipReason(text: "part '\(id)' skipped: duplicate id")) }
        guard knownPartIDs.count < Self.maximumPartCount else {
            return .failure(SkipReason(text: "part '\(id)' skipped: part limit (\(Self.maximumPartCount)) reached"))
        }
        guard let shapeName = opFields["shape"] as? String, let shape = LiveLessonShape(rawValue: shapeName) else {
            return .failure(SkipReason(text: "part '\(id)' skipped: unknown shape '\(String((opFields["shape"] as? String) ?? "none").prefix(20))'"))
        }
        guard let size = Self.finiteNumbers(opFields["size"], count: shape.requiredSizeValueCount), size.allSatisfy({ $0 > 0 }) else {
            return .failure(SkipReason(text: "part '\(id)' skipped: size for \(shape.rawValue) must be \(shape.requiredSizeValueCount) positive finite numbers"))
        }
        var position = [0.0, 0.0, 0.0]
        if let rawPosition = opFields["position"] {
            guard let validPosition = Self.finiteNumbers(rawPosition, count: 3) else {
                return .failure(SkipReason(text: "part '\(id)' skipped: position must be 3 finite numbers within ±\(Int(Self.maximumAbsoluteValue))"))
            }
            position = validPosition
        }
        var rotation = [0.0, 0.0, 0.0]
        if let rawRotation = opFields["rotation"] {
            guard let validRotation = Self.finiteNumbers(rawRotation, count: 3) else {
                return .failure(SkipReason(text: "part '\(id)' skipped: rotation must be 3 finite numbers (radians)"))
            }
            rotation = validRotation
        }
        var color = Self.defaultPartColor
        if let rawColor = opFields["color"] {
            guard let colorText = rawColor as? String, Self.isValidHexColor(colorText) else {
                return .failure(SkipReason(text: "part '\(id)' skipped: invalid color (use #rgb or #rrggbb)"))
            }
            color = colorText
        }
        var parentID: String?
        if let rawParent = opFields["parent"] {
            guard let parentText = rawParent as? String, knownPartIDs.contains(parentText) else {
                return .failure(SkipReason(text: "part '\(id)' skipped: unknown part '\(String(describing: rawParent).prefix(30))' as parent"))
            }
            parentID = parentText
        }
        knownPartIDs.insert(id)
        return .success(.part(LiveLessonPart(id: id, shape: shape, size: size, position: position, rotation: rotation, color: color, parentID: parentID)))
    }

    private func knownPart(_ rawID: Any?, opName: String) -> String? {
        guard let partID = rawID as? String, knownPartIDs.contains(partID) else { return nil }
        return partID
    }

    private func unknownPartFailure(_ rawID: Any?, opName: String) -> Result<LiveLessonOp, SkipReason> {
        .failure(SkipReason(text: "\(opName) skipped: unknown part '\(String(describing: rawID ?? "none").prefix(30))'"))
    }

    /// `rawValue` as exactly `count` finite numbers within the allowed range, else nil.
    private static func finiteNumbers(_ rawValue: Any?, count: Int) -> [Double]? {
        guard let rawNumbers = rawValue as? [Any], rawNumbers.count == count else { return nil }
        var numbers: [Double] = []
        for rawNumber in rawNumbers {
            guard let number = (rawNumber as? NSNumber), CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let value = number.doubleValue
            guard value.isFinite, abs(value) <= maximumAbsoluteValue else { return nil }
            numbers.append(value)
        }
        return numbers
    }

    private static func isValidPartID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= maximumPartIDLength else { return false }
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    private static func isValidHexColor(_ text: String) -> Bool {
        guard text.hasPrefix("#"), text.count == 4 || text.count == 7 else { return false }
        return text.dropFirst().allSatisfy { $0.isHexDigit }
    }
}
