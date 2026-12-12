//
//  ProactiveSuggestionsLogic.swift
//  leanring-buddy
//
//  Pure (Foundation-only) parts of proactive suggestions: the suggestion
//  model, the once-a-day slot rule (first chance after 07:00 local, one
//  sweep per calendar day), the research-only sweep prompt, and a tolerant
//  parser for the `suggestions.json` the sweep job writes (models wrap JSON
//  in code fences, add prose, rename keys or nest the array).
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

nonisolated struct ProactiveSuggestion: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    /// The task to run as a job when the user accepts.
    let prompt: String
}

// MARK: - Daily slot

nonisolated enum ProactiveDailySlot {
    static let earliestSweepHour = 7

    /// `yyyy-MM-dd` of `date` in the calendar's time zone.
    static func dayKey(for date: Date, calendar: Calendar) -> String {
        let dayComponents = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", dayComponents.year ?? 0, dayComponents.month ?? 0, dayComponents.day ?? 0)
    }

    /// True when today's sweep hasn't run yet and it's 07:00 or later. The
    /// caller asks on every wake and on a timer, so "first wake after 7"
    /// and "awake at 7" both land in the slot.
    static func shouldStartSweep(now: Date, lastSweepDayKey: String?, calendar: Calendar) -> Bool {
        guard calendar.component(.hour, from: now) >= earliestSweepHour else { return false }
        return dayKey(for: now, calendar: calendar) != lastSweepDayKey
    }
}

// MARK: - Sweep prompt

nonisolated enum ProactiveSweepPrompt {
    static let suggestionsFileName = "suggestions.json"
    static let maximumSuggestionCount = 3

    /// The research-only job prompt. `userContext` is what Deskbuddy knows
    /// about the user (the memory prompt section, recent jobs); `todayText`
    /// is the date in words.
    static func makePrompt(userContext: String, todayText: String) -> String {
        let trimmedUserContext = userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        Suggest up to \(maximumSuggestionCount) tasks Deskbuddy's background agent could do for the user today (\(todayText)). This is a research-only job: read and look things up, but do not send, post, book, buy, delete or change anything.

        Base the suggestions on what you know about the user below, on their recent jobs (find_jobs and read_job), and on anything you can read through their connected apps. Each suggestion must be a concrete task the agent could finish on its own in about 20 minutes and that this user would plausibly want today. Skip generic ideas; fewer good suggestions beat three weak ones.

        Write the result to output/\(suggestionsFileName) as a JSON array and nothing else:
        [{"title": "<at most 6 words>", "prompt": "<the full task, written as instructions for the agent>"}]
        Write [] if there is nothing worth suggesting. Keep report.md to one line.

        What Deskbuddy knows about the user:
        \(trimmedUserContext.isEmpty ? "(nothing yet)" : trimmedUserContext)
        """
    }
}

// MARK: - suggestions.json parsing

nonisolated enum ProactiveSuggestionsParser {
    static let maximumTitleLength = 80
    static let maximumPromptLength = 4000

    /// Up to three suggestions from whatever the job wrote; junk yields [].
    /// `makeSuggestionID` is injectable so tests get stable ids.
    static func parse(_ fileText: String, makeSuggestionID: () -> String = { UUID().uuidString }) -> [ProactiveSuggestion] {
        guard let rootValue = jsonRootValue(from: fileText) else { return [] }

        var suggestions: [ProactiveSuggestion] = []
        var seenNormalizedTitles: Set<String> = []
        var seenNormalizedPrompts: Set<String> = []
        for candidateItem in suggestionItems(in: rootValue) {
            guard suggestions.count < ProactiveSweepPrompt.maximumSuggestionCount else { break }
            guard let parsedSuggestionText = titleAndPrompt(from: candidateItem) else { continue }
            let title = parsedSuggestionText.title
            let prompt = parsedSuggestionText.prompt

            let normalizedTitle = title.lowercased()
            let normalizedPrompt = prompt.lowercased()
            guard !seenNormalizedTitles.contains(normalizedTitle), !seenNormalizedPrompts.contains(normalizedPrompt) else { continue }
            seenNormalizedTitles.insert(normalizedTitle)
            seenNormalizedPrompts.insert(normalizedPrompt)

            suggestions.append(ProactiveSuggestion(id: makeSuggestionID(), title: title, prompt: prompt))
        }
        return suggestions
    }

    /// The whole text as JSON, else the outermost `[…]`, else `{…}` (strips
    /// code fences and surrounding prose).
    private static func jsonRootValue(from fileText: String) -> Any? {
        let trimmedText = fileText.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        var candidateTexts = [trimmedText]
        for (openingCharacter, closingCharacter) in [("[", "]"), ("{", "}")] as [(Character, Character)] {
            if let openingIndex = trimmedText.firstIndex(of: openingCharacter),
               let closingIndex = trimmedText.lastIndex(of: closingCharacter),
               openingIndex < closingIndex {
                candidateTexts.append(String(trimmedText[openingIndex...closingIndex]))
            }
        }
        for candidateText in candidateTexts {
            if let parsedValue = try? JSONSerialization.jsonObject(with: Data(candidateText.utf8), options: [.fragmentsAllowed]) {
                return parsedValue
            }
        }
        return nil
    }

    /// An array as is; an object's `suggestions` / `tasks` / `items` array;
    /// a lone suggestion object as a one-item list.
    private static func suggestionItems(in rootValue: Any) -> [Any] {
        if let rootArray = rootValue as? [Any] {
            return rootArray
        }
        if let rootObject = rootValue as? [String: Any] {
            for wrapperKey in ["suggestions", "tasks", "items"] {
                if let wrappedArray = rootObject[wrapperKey] as? [Any] {
                    return wrappedArray
                }
            }
            return [rootObject]
        }
        return []
    }

    /// Title and prompt from an object (`title`/`name`, `prompt`/`task`/
    /// `description`) or a bare string (the prompt). A missing title is
    /// made from the prompt's first words.
    private static func titleAndPrompt(from candidateItem: Any) -> (title: String, prompt: String)? {
        var rawTitle: String?
        var rawPrompt: String?
        if let promptOnlyText = candidateItem as? String {
            rawPrompt = promptOnlyText
        } else if let itemObject = candidateItem as? [String: Any] {
            rawTitle = (itemObject["title"] as? String) ?? (itemObject["name"] as? String)
            rawPrompt = (itemObject["prompt"] as? String) ?? (itemObject["task"] as? String) ?? (itemObject["description"] as? String)
        } else {
            return nil
        }

        let prompt = (rawPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }

        let singleLineTitle = (rawTitle ?? "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let title = singleLineTitle.isEmpty ? AgentJobNaming.title(fromPrompt: prompt) : singleLineTitle

        return (title: String(title.prefix(maximumTitleLength)), prompt: String(prompt.prefix(maximumPromptLength)))
    }
}
