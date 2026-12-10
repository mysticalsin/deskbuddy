//
//  DictationCorrectionLearner.swift
//  leanring-buddy
//
//  The user's personal dictation dictionary: names, jargon and phrases the
//  transcriber tends to get wrong. Entries are sent as keyterms to the
//  transcription provider and as preferred spellings to the cleanup step.
//
//  `DictationPersonalDictionary` is pure (Foundation only) so it can be
//  compiled into tools/logic-tests/dictation. `DictationCorrectionLearner`
//  wraps it with UserDefaults persistence for the app.
//

import Combine
import Foundation

nonisolated struct DictationPersonalDictionary: Codable, Equatable {
    static let maximumEntryCount = 50
    static let maximumEntryCharacterCount = 50

    enum AddEntryOutcome: Equatable {
        case added
        /// Same word already present (case-insensitive); its spelling was
        /// replaced with the newly typed one, because the dictionary records
        /// the user's preferred spelling.
        case updatedExistingSpelling
        case alreadyPresent
        case rejectedEmpty
        case rejectedTooLong
        case rejectedDictionaryFull
    }

    private(set) var entries: [String]

    init(entries: [String] = []) {
        self.entries = []
        for entry in entries {
            _ = addEntry(entry)
        }
    }

    /// Trims, and collapses internal runs of whitespace to one space, so
    /// "  Open   AI " and "Open AI" are the same entry.
    static func normalizedEntry(_ rawEntry: String) -> String {
        rawEntry
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func comparisonKey(for normalizedEntry: String) -> String {
        normalizedEntry.lowercased()
    }

    func containsEntry(_ rawEntry: String) -> Bool {
        let comparisonKeyToFind = Self.comparisonKey(for: Self.normalizedEntry(rawEntry))
        return entries.contains { Self.comparisonKey(for: $0) == comparisonKeyToFind }
    }

    @discardableResult
    mutating func addEntry(_ rawEntry: String) -> AddEntryOutcome {
        let normalizedNewEntry = Self.normalizedEntry(rawEntry)
        guard !normalizedNewEntry.isEmpty else { return .rejectedEmpty }
        guard normalizedNewEntry.count <= Self.maximumEntryCharacterCount else { return .rejectedTooLong }

        let newEntryComparisonKey = Self.comparisonKey(for: normalizedNewEntry)
        if let existingEntryIndex = entries.firstIndex(where: { Self.comparisonKey(for: $0) == newEntryComparisonKey }) {
            if entries[existingEntryIndex] == normalizedNewEntry {
                return .alreadyPresent
            }
            entries[existingEntryIndex] = normalizedNewEntry
            return .updatedExistingSpelling
        }

        guard entries.count < Self.maximumEntryCount else { return .rejectedDictionaryFull }

        entries.append(normalizedNewEntry)
        return .added
    }

    /// Removes the entry case-insensitively. Returns false if it wasn't there.
    @discardableResult
    mutating func removeEntry(_ rawEntry: String) -> Bool {
        let comparisonKeyToRemove = Self.comparisonKey(for: Self.normalizedEntry(rawEntry))
        let entryCountBeforeRemoval = entries.count
        entries.removeAll { Self.comparisonKey(for: $0) == comparisonKeyToRemove }
        return entries.count != entryCountBeforeRemoval
    }

    /// Keyterms for the transcription provider: base terms first, then the
    /// user's entries, deduped case-insensitively (first spelling wins) and
    /// capped so the provider request stays small.
    func transcriptionKeyterms(baseKeyterms: [String] = [], maximumKeytermCount: Int = 100) -> [String] {
        var seenComparisonKeys = Set<String>()
        var orderedKeyterms: [String] = []

        for candidateKeyterm in baseKeyterms + entries {
            let normalizedKeyterm = Self.normalizedEntry(candidateKeyterm)
            guard !normalizedKeyterm.isEmpty else { continue }

            let keytermComparisonKey = Self.comparisonKey(for: normalizedKeyterm)
            guard !seenComparisonKeys.contains(keytermComparisonKey) else { continue }

            seenComparisonKeys.insert(keytermComparisonKey)
            orderedKeyterms.append(normalizedKeyterm)

            if orderedKeyterms.count >= maximumKeytermCount {
                break
            }
        }

        return orderedKeyterms
    }

    /// Preferred spellings for the cleanup prompt (the worker formats them).
    var cleanupPreferredSpellings: [String] {
        entries
    }
}

@MainActor
final class DictationCorrectionLearner: ObservableObject {
    static let userDefaultsKey = "dictationPersonalDictionary"

    @Published private(set) var personalDictionary: DictationPersonalDictionary

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        self.personalDictionary = Self.loadPersonalDictionary(from: userDefaults)
    }

    var entries: [String] {
        personalDictionary.entries
    }

    @discardableResult
    func addEntry(_ rawEntry: String) -> DictationPersonalDictionary.AddEntryOutcome {
        var updatedPersonalDictionary = personalDictionary
        let addEntryOutcome = updatedPersonalDictionary.addEntry(rawEntry)
        if addEntryOutcome == .added || addEntryOutcome == .updatedExistingSpelling {
            personalDictionary = updatedPersonalDictionary
            savePersonalDictionary()
        }
        return addEntryOutcome
    }

    @discardableResult
    func removeEntry(_ rawEntry: String) -> Bool {
        var updatedPersonalDictionary = personalDictionary
        let didRemoveEntry = updatedPersonalDictionary.removeEntry(rawEntry)
        if didRemoveEntry {
            personalDictionary = updatedPersonalDictionary
            savePersonalDictionary()
        }
        return didRemoveEntry
    }

    func transcriptionKeyterms(baseKeyterms: [String] = []) -> [String] {
        personalDictionary.transcriptionKeyterms(baseKeyterms: baseKeyterms)
    }

    var cleanupPreferredSpellings: [String] {
        personalDictionary.cleanupPreferredSpellings
    }

    /// Stored as a plain JSON array of strings so it is readable with
    /// `defaults read`.
    private static func loadPersonalDictionary(from userDefaults: UserDefaults) -> DictationPersonalDictionary {
        guard let savedJSONData = userDefaults.data(forKey: userDefaultsKey),
              let savedEntries = try? JSONDecoder().decode([String].self, from: savedJSONData) else {
            return DictationPersonalDictionary()
        }
        return DictationPersonalDictionary(entries: savedEntries)
    }

    private func savePersonalDictionary() {
        guard let encodedJSONData = try? JSONEncoder().encode(personalDictionary.entries) else { return }
        userDefaults.set(encodedJSONData, forKey: Self.userDefaultsKey)
    }
}
