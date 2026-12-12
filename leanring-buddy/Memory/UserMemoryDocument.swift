//
//  UserMemoryDocument.swift
//  leanring-buddy
//
//  Pure (Foundation-only). The facts Deskbuddy remembers about the user, as
//  they are kept in `memory.md`: a short header, then one fact per bullet
//  line. The user may edit the file by hand, so parsing only trusts bullet
//  lines and ignores everything else.
//
//  Limits: the whole file stays within 8 000 characters (the oldest facts
//  are dropped first to make room), one fact is at most 500 characters,
//  and facts that differ only in case, accents, spacing or trailing
//  punctuation count as duplicates.
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

nonisolated enum UserMemoryAddOutcome: Equatable, Sendable {
    /// Added; `droppedOldestFactCount` older facts were removed to stay
    /// under the size limit.
    case added(droppedOldestFactCount: Int)
    case duplicate
    case empty
    case tooLong
    /// Memory is switched off in Settings.
    case memoryDisabled
}

nonisolated struct UserMemoryDocument: Equatable, Sendable {
    static let maximumFileCharacterCount = 8000
    static let maximumFactCharacterCount = 500

    static let fileHeader = """
    # Deskbuddy memory

    Things Deskbuddy remembers about you. One fact per line starting with "- ". Edit or delete lines freely.


    """

    /// Oldest first.
    private(set) var facts: [String]

    init(facts: [String] = []) {
        self.facts = []
        for fact in facts {
            _ = Self.adding(fact: fact, into: &self.facts)
        }
        trimOldestFactsToFitLimit()
    }

    // MARK: Parsing and rendering

    /// Reads bullet lines ("- " or "* "); other lines (the header, notes the
    /// user typed) are ignored. Duplicates are dropped and the result is
    /// trimmed to the size limit, newest facts kept.
    static func parse(markdown: String) -> UserMemoryDocument {
        var parsedFacts: [String] = []
        for line in markdown.components(separatedBy: .newlines) {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            guard trimmedLine.hasPrefix("- ") || trimmedLine.hasPrefix("* ") else { continue }
            parsedFacts.append(String(trimmedLine.dropFirst(2)))
        }
        return UserMemoryDocument(facts: parsedFacts)
    }

    var renderedMarkdown: String {
        Self.render(facts: facts)
    }

    private static func render(facts: [String]) -> String {
        fileHeader + facts.map { "- \($0)\n" }.joined()
    }

    // MARK: Editing

    mutating func add(fact: String) -> UserMemoryAddOutcome {
        let outcome = Self.adding(fact: fact, into: &facts)
        guard case .added = outcome else { return outcome }
        let droppedOldestFactCount = trimOldestFactsToFitLimit()
        return .added(droppedOldestFactCount: droppedOldestFactCount)
    }

    /// Removes the fact that matches (ignoring case, accents, spacing and
    /// trailing punctuation). Returns whether one was removed.
    @discardableResult
    mutating func remove(fact: String) -> Bool {
        let normalizedFactToRemove = Self.normalizedForComparison(fact)
        guard let factIndex = facts.firstIndex(where: { Self.normalizedForComparison($0) == normalizedFactToRemove }) else {
            return false
        }
        facts.remove(at: factIndex)
        return true
    }

    mutating func clear() {
        facts.removeAll()
    }

    // MARK: Helpers

    private static func adding(fact: String, into factList: inout [String]) -> UserMemoryAddOutcome {
        let cleanedFact = Self.cleanedFact(fact)
        guard !cleanedFact.isEmpty else { return .empty }
        guard cleanedFact.count <= Self.maximumFactCharacterCount else { return .tooLong }
        let normalizedNewFact = Self.normalizedForComparison(cleanedFact)
        guard !factList.contains(where: { Self.normalizedForComparison($0) == normalizedNewFact }) else {
            return .duplicate
        }
        factList.append(cleanedFact)
        return .added(droppedOldestFactCount: 0)
    }

    /// Drops the oldest facts until the rendered file fits. Returns how
    /// many were dropped.
    @discardableResult
    private mutating func trimOldestFactsToFitLimit() -> Int {
        var droppedFactCount = 0
        while !facts.isEmpty && Self.render(facts: facts).count > Self.maximumFileCharacterCount {
            facts.removeFirst()
            droppedFactCount += 1
        }
        return droppedFactCount
    }

    /// One line, single spaces, no leading bullet the model may have added.
    static func cleanedFact(_ fact: String) -> String {
        var singleLineFact = fact
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        while singleLineFact.hasPrefix("- ") || singleLineFact.hasPrefix("* ") {
            singleLineFact = String(singleLineFact.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return singleLineFact
    }

    /// Lowercased, accents folded, single-spaced, without trailing
    /// punctuation: "Prefers  metric units." == "prefers metric units".
    static func normalizedForComparison(_ fact: String) -> String {
        var normalizedFact = cleanedFact(fact)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        while let lastCharacter = normalizedFact.last, lastCharacter.isPunctuation || lastCharacter.isWhitespace {
            normalizedFact.removeLast()
        }
        return normalizedFact
    }
}
