// Standalone logic tests for user memory: the document (8 000-char cap,
// oldest dropped first, per-fact cap, dedupe by case/accents/spacing/
// punctuation, add/remove/clear, markdown round trip), the file-backed
// store (temp directory only, throwaway UserDefaults suite, prompt section,
// enable switch), and the [REMEMBER:<fact>] tag parser (complete, multiple,
// malformed, unclosed, streaming safety at every split point).
// Compiled with the app sources in sources.txt (see ../run.sh).

import Foundation

var passedCheckCount = 0
var failedCheckNames: [String] = []

func check(_ condition: Bool, _ checkName: String) {
    if condition {
        passedCheckCount += 1
        print("  PASS  \(checkName)")
    } else {
        failedCheckNames.append(checkName)
        print("  FAIL  \(checkName)")
    }
}

func isAdded(_ outcome: UserMemoryAddOutcome) -> Bool {
    if case .added = outcome { return true }
    return false
}

// MARK: - Document: add, dedupe, remove, clear

var document = UserMemoryDocument()
check(document.facts.isEmpty, "new document has no facts")
check(document.add(fact: "Prefers metric units") == .added(droppedOldestFactCount: 0), "add returns .added with 0 dropped")
check(document.facts == ["Prefers metric units"], "added fact is stored")
check(document.add(fact: "prefers METRIC units") == .duplicate, "dedupe ignores case")
check(document.add(fact: "  Prefers   metric \n units  ") == .duplicate, "dedupe ignores spacing and newlines")
check(document.add(fact: "Prefers metric units.") == .duplicate, "dedupe ignores trailing punctuation")
check(document.add(fact: "Prefers métric units") == .duplicate, "dedupe ignores accents")
check(document.facts.count == 1, "duplicates are not stored")
check(document.add(fact: "   \n ") == .empty, "blank fact is .empty")
check(document.add(fact: String(repeating: "x", count: 501)) == .tooLong, "501-char fact is .tooLong")
check(isAdded(document.add(fact: String(repeating: "y", count: 500))), "500-char fact is accepted")
check(document.facts.count == 2, "rejected facts are not stored")
check(document.add(fact: "- Works in Montreal") == .added(droppedOldestFactCount: 0) && document.facts.last == "Works in Montreal", "leading bullet is stripped")
check(document.add(fact: "Likes\ntea") == .added(droppedOldestFactCount: 0) && document.facts.last == "Likes tea", "multi-line fact is collapsed to one line")

check(document.remove(fact: "WORKS in montreal!") == true, "remove matches ignoring case and punctuation")
check(!document.facts.contains("Works in Montreal"), "removed fact is gone")
check(document.remove(fact: "never saved") == false, "remove of unknown fact returns false")
let countBeforeClear = document.facts.count
check(countBeforeClear == 3, "three facts before clear")
document.clear()
check(document.facts.isEmpty, "clear empties the document")
check(document.renderedMarkdown == UserMemoryDocument.fileHeader, "empty document renders only the header")

// MARK: - Document: 8 000-char cap

var capDocument = UserMemoryDocument()
var capDroppedTotal = 0
var capAddedCount = 0
for factNumber in 0..<60 {
    // 200 chars each, unique prefix so none are duplicates.
    let factText = String(format: "F%03d ", factNumber) + String(repeating: "a", count: 195)
    if case .added(let droppedCount) = capDocument.add(fact: factText) {
        capAddedCount += 1
        capDroppedTotal += droppedCount
    }
    if capDocument.renderedMarkdown.count > UserMemoryDocument.maximumFileCharacterCount {
        check(false, "file never exceeds 8 000 characters (broke at fact \(factNumber))")
    }
}
check(UserMemoryDocument.maximumFileCharacterCount == 8000, "cap constant is 8 000")
check(capAddedCount == 60, "all 60 distinct facts were accepted")
check(capDocument.renderedMarkdown.count <= 8000, "rendered file is within 8 000 characters after overflow")
check(capDroppedTotal > 0, "overflow dropped older facts")
check(capDocument.facts.count + capDroppedTotal == 60, "kept + dropped equals added")
check(capDocument.facts.last?.hasPrefix("F059") == true, "newest fact is kept")
check(capDocument.facts.first?.hasPrefix("F000") == false, "oldest fact was dropped first")
let capKeptNumbers = capDocument.facts.compactMap { Int($0.prefix(4).dropFirst()) }
check(capKeptNumbers == Array(capKeptNumbers.first!...59), "kept facts are the contiguous newest run, in order")
// One more fact must fit: adding it drops just enough, and a fit never drops extra.
let preAddCount = capDocument.facts.count
if case .added(let extraDropped) = capDocument.add(fact: "F999 " + String(repeating: "b", count: 195)) {
    check(extraDropped == 1 && capDocument.facts.count == preAddCount, "a full file drops exactly one oldest fact for one same-size fact")
} else {
    check(false, "extra fact added to a full file")
}
// Exactly-at-limit is allowed: header + facts == 8000 keeps everything.
var exactDocument = UserMemoryDocument()
let headerCount = UserMemoryDocument.fileHeader.count
let exactBodyBudget = UserMemoryDocument.maximumFileCharacterCount - headerCount
// Each 500-char fact costs 503 (bullet + newline).
var exactRemaining = exactBodyBudget
var exactIndex = 0
while exactRemaining >= 503 {
    let factText = String(format: "E%03d", exactIndex) + String(repeating: "c", count: 495)
    _ = exactDocument.add(fact: factText)
    exactRemaining -= 503
    exactIndex += 1
}
check(exactDocument.facts.count == exactIndex && exactDocument.renderedMarkdown.count <= 8000, "facts that fit are all kept")
// Initialiser also enforces the cap and drops oldest.
let bigInit = UserMemoryDocument(facts: (0..<80).map { String(format: "G%03d ", $0) + String(repeating: "d", count: 195) })
check(bigInit.renderedMarkdown.count <= 8000 && bigInit.facts.last?.hasPrefix("G079") == true, "init(facts:) trims oldest to fit")

// MARK: - Document: markdown parse / render

let handEdited = """
# Deskbuddy memory

some note the user typed
- Likes tea
* Works in Montreal
  - Indented fact
- likes TEA.
-not a bullet
-
- Likes coffee
"""
let parsedDocument = UserMemoryDocument.parse(markdown: handEdited)
check(parsedDocument.facts == ["Likes tea", "Works in Montreal", "Indented fact", "Likes coffee"], "parse keeps bullets, ignores prose, dedupes, drops empty bullets")
let roundTrip = UserMemoryDocument.parse(markdown: parsedDocument.renderedMarkdown)
check(roundTrip == parsedDocument, "render then parse round-trips")
check(parsedDocument.renderedMarkdown.hasPrefix(UserMemoryDocument.fileHeader), "rendered markdown starts with the header")
check(UserMemoryDocument.parse(markdown: "").facts.isEmpty, "parsing empty text gives no facts")

// MARK: - Store (temp directory, throwaway defaults)

let temporaryDirectory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory(), isDirectory: true)
    .appendingPathComponent("deskbuddy-memory-tests-\(UUID().uuidString)", isDirectory: true)
let testFileURL = temporaryDirectory.appendingPathComponent("nested/memory.md")
let testDefaultsSuiteName = "deskbuddy.memory-tests.\(UUID().uuidString)"
let testUserDefaults = UserDefaults(suiteName: testDefaultsSuiteName)!
defer {
    try? FileManager.default.removeItem(at: temporaryDirectory)
    testUserDefaults.removePersistentDomain(forName: testDefaultsSuiteName)
}

@MainActor func runStoreChecks() {
    let store = UserMemoryStore(fileURL: testFileURL, userDefaults: testUserDefaults)
    check(store.isMemoryEnabled, "memory is enabled by default")
    check(store.facts.isEmpty, "missing file means no facts")
    check(store.promptSection() == "", "empty memory gives an empty prompt section")
    check(!FileManager.default.fileExists(atPath: testFileURL.path), "nothing is written until a fact is added")

    check(isAdded(store.add("Prefers metric units")), "store add succeeds")
    check(FileManager.default.fileExists(atPath: testFileURL.path), "add creates the file and its directories")
    check(store.add("prefers METRIC units.") == .duplicate, "store dedupes case and punctuation")
    check(store.add("") == .empty, "store rejects empty fact")
    check(isAdded(store.add("Works in Montreal")), "second fact added")
    check(store.facts == ["Prefers metric units", "Works in Montreal"], "store facts are oldest first")

    let savedText = (try? String(contentsOf: testFileURL, encoding: .utf8)) ?? ""
    check(savedText == UserMemoryDocument.fileHeader + "- Prefers metric units\n- Works in Montreal\n", "file content is header plus bullets")
    let permissions = (try? FileManager.default.attributesOfItem(atPath: testFileURL.path)[.posixPermissions] as? Int) ?? 0
    check(permissions == 0o600, "memory file is user-readable only (0600)")
    check(store.fileCharacterCount == savedText.count, "fileCharacterCount matches the file")

    let section = store.promptSection()
    check(section.contains("what you remember about the user"), "prompt section has its lead-in")
    check(section.contains("- Prefers metric units\n- Works in Montreal"), "prompt section lists every fact as a bullet")
    check(!section.isEmpty && section.hasSuffix("- Works in Montreal"), "prompt section ends with the last fact")

    // A second store on the same file sees the facts (persistence).
    let secondStore = UserMemoryStore(fileURL: testFileURL, userDefaults: testUserDefaults)
    check(secondStore.facts == store.facts, "a new store loads the saved facts")

    // Hand edit while running: add rereads the file first.
    let handEditedText = savedText + "- Hand written fact\n"
    try? Data(handEditedText.utf8).write(to: testFileURL, options: .atomic)
    check(isAdded(store.add("Another fact")), "add after a hand edit succeeds")
    check(store.facts.contains("Hand written fact") && store.facts.last == "Another fact", "hand edit is kept, not overwritten, by add")

    store.remove("works in montreal")
    check(!store.facts.contains("Works in Montreal"), "store remove deletes the matching fact")
    check(!((try? String(contentsOf: testFileURL, encoding: .utf8)) ?? "").contains("Montreal"), "remove is saved to disk")
    store.remove("unknown fact")
    check(store.facts.count == 3, "removing an unknown fact changes nothing")

    // Disabled switch.
    store.isMemoryEnabled = false
    check(testUserDefaults.object(forKey: UserMemoryStore.memoryEnabledDefaultsKey) as? Bool == false, "switch is persisted to UserDefaults")
    check(store.add("Should not save") == .memoryDisabled, "add is refused while memory is off")
    check(!store.facts.contains("Should not save"), "refused fact is not stored")
    check(store.promptSection() == "", "prompt section is empty while memory is off, even with facts")
    check(!store.facts.isEmpty, "facts stay on disk while memory is off")
    let offStore = UserMemoryStore(fileURL: testFileURL, userDefaults: testUserDefaults)
    check(!offStore.isMemoryEnabled, "a new store reads the persisted off switch")
    store.isMemoryEnabled = true
    check(!store.promptSection().isEmpty, "prompt section returns when memory is turned back on")

    store.clear()
    check(store.facts.isEmpty && store.promptSection() == "", "clear empties facts and prompt section")
    let clearedText = (try? String(contentsOf: testFileURL, encoding: .utf8)) ?? "missing"
    check(clearedText == UserMemoryDocument.fileHeader, "clear leaves only the header on disk")

    // Store applies the 8 000 cap too.
    for factNumber in 0..<60 {
        _ = store.add(String(format: "S%03d ", factNumber) + String(repeating: "z", count: 195))
    }
    check(store.fileCharacterCount <= 8000, "store keeps memory.md within 8 000 characters")
    check(store.facts.last?.hasPrefix("S059") == true && store.facts.first?.hasPrefix("S000") == false, "store drops oldest facts on overflow")
    check(((try? String(contentsOf: testFileURL, encoding: .utf8)) ?? "").count <= 8000, "file on disk is within 8 000 characters")
}
MainActor.assumeIsolated { runStoreChecks() }

// MARK: - Tag parser: complete tags

let parserSimple = UserMemoryTagParser.parse("Got it. [REMEMBER:prefers metric units]")
check(parserSimple.factsToRemember == ["prefers metric units"], "one tag yields one fact")
check(parserSimple.spokenText == "Got it.", "tag is removed from spoken text")

let parserMiddle = UserMemoryTagParser.parse("Sure [REMEMBER:name is Ana] and more text.")
check(parserMiddle.factsToRemember == ["name is Ana"], "tag in the middle yields its fact")
check(parserMiddle.spokenText == "Sure and more text.", "removing a middle tag leaves single spaces")

let parserMultiple = UserMemoryTagParser.parse("Noted.\n[REMEMBER:works at Mantu]\n[REMEMBER:likes short answers] [remember:lives in Montreal]")
check(parserMultiple.factsToRemember == ["works at Mantu", "likes short answers", "lives in Montreal"], "multiple tags in order, tag name is case-insensitive")
check(parserMultiple.spokenText == "Noted.", "all tags removed")

check(UserMemoryTagParser.parse("[REMEMBER:  padded fact \n]").factsToRemember == ["padded fact"], "fact is trimmed")
check(UserMemoryTagParser.parse("Hi [REMEMBER:]").factsToRemember.isEmpty, "empty tag yields no fact")
check(UserMemoryTagParser.parse("Hi [REMEMBER:   ]").spokenText == "Hi", "empty tag is still removed")
check(UserMemoryTagParser.parse("No tags here.").factsToRemember.isEmpty, "no tags means no facts")
check(UserMemoryTagParser.parse("No tags here.").spokenText == "No tags here.", "text without tags is unchanged")
check(UserMemoryTagParser.parse("").spokenText == "" && UserMemoryTagParser.parse("").factsToRemember.isEmpty, "empty reply is fine")
check(UserMemoryTagParser.parse("Line one\nLine two [REMEMBER:x]").spokenText == "Line one\nLine two", "line breaks are preserved")
check(UserMemoryTagParser.parse("See [1] and [REMEMBER:fact one] ok").spokenText == "See [1] and ok", "unrelated brackets stay")
check(UserMemoryTagParser.parse("[REMEMBER:a [b] c]").factsToRemember == ["a [b"], "fact ends at the first closing bracket")

// MARK: - Tag parser: malformed / unclosed

let unclosed = UserMemoryTagParser.parse("Okay [REMEMBER:prefers met")
check(unclosed.factsToRemember.isEmpty, "unclosed tag yields no fact")
check(unclosed.spokenText == "Okay [REMEMBER:prefers met", "parse leaves an unclosed tag in the text")
let closedThenUnclosed = UserMemoryTagParser.parse("A [REMEMBER:one] B [REMEMBER:two")
check(closedThenUnclosed.factsToRemember == ["one"], "closed tag before an unclosed one still counts")
check(closedThenUnclosed.spokenText == "A B [REMEMBER:two", "only the unclosed tail remains")
check(UserMemoryTagParser.parse("[REMEMBER fact]").factsToRemember.isEmpty, "missing colon is not a tag")
check(UserMemoryTagParser.parse("[REMEMBER fact]").spokenText == "[REMEMBER fact]", "missing colon text is kept")
check(UserMemoryTagParser.parse("[REMEMBERS:x]").factsToRemember.isEmpty, "wrong tag name is not a tag")
check(UserMemoryTagParser.parse("REMEMBER:x]").factsToRemember.isEmpty, "no opening bracket is not a tag")
check(UserMemoryTagParser.parse("[JOB:do a thing] hi").factsToRemember.isEmpty, "a job tag is not a memory tag")
check(UserMemoryTagParser.parse("[JOB:do a thing] hi").spokenText == "[JOB:do a thing] hi", "memory parser leaves job tags alone")

// MARK: - Tag parser: streaming

let streamedReplies = [
    "Got it. [REMEMBER:prefers metric units]",
    "Sure [REMEMBER:name is Ana] and more text.",
    "Noted.\n[REMEMBER:works at Mantu]\n[REMEMBER:likes short answers] Anything else?",
    "[REMEMBER:starts with a tag] then text",
    "Plain reply with a [1] bracket and no tags.",
    "Mixed [REMEMBER:é accent fact ✓] done 👍",
]
let leakFragments = ["[REMEMBER", "[REMEMBE", "[REMEMB", "[REMEM", "[REME", "[REM", "[RE", "REMEMBER:"]

var streamLeakFailures: [String] = []
var streamOnceFailures: [String] = []
var streamMonotoneFailures: [String] = []
var streamFinalFailures: [String] = []
var prefixCount = 0
for reply in streamedReplies {
    let finalResult = UserMemoryTagParser.parse(reply)
    let replyCharacters = Array(reply)
    var previousLiveText = ""
    for splitIndex in 0...replyCharacters.count {
        prefixCount += 1
        let prefix = String(replyCharacters[0..<splitIndex])
        let live = UserMemoryTagParser.liveSpokenText(fromStreamingResponse: prefix)
        let legitimateBracket = reply.contains("[1]")
        let leaked = leakFragments.contains { live.contains($0) }
        let trailingBracketLeak = !legitimateBracket && live.contains("[") 
        if leaked || trailingBracketLeak { streamLeakFailures.append("\(reply.debugDescription) @\(splitIndex): \(live.debugDescription)") }
        // Visible text only grows (ignoring whitespace tidying at the tail).
        let trimmedPrevious = previousLiveText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !live.hasPrefix(trimmedPrevious) { streamMonotoneFailures.append("\(reply.debugDescription) @\(splitIndex)") }
        previousLiveText = live
    }
    // The last live text equals the final spoken text.
    if UserMemoryTagParser.liveSpokenText(fromStreamingResponse: reply) != finalResult.spokenText {
        streamFinalFailures.append(reply.debugDescription)
    }

    // Facts emitted exactly once while streaming in chunks of every size.
    for chunkSize in 1...max(1, replyCharacters.count) {
        var accumulated = ""
        var emittedFacts: [String] = []
        var index = 0
        while index < replyCharacters.count {
            accumulated += String(replyCharacters[index..<min(index + chunkSize, replyCharacters.count)])
            index += chunkSize
            let factsSoFar = UserMemoryTagParser.parse(accumulated).factsToRemember
            if factsSoFar.count > emittedFacts.count {
                emittedFacts += factsSoFar[emittedFacts.count...]
            }
            // A fact already emitted never changes later.
            if Array(factsSoFar.prefix(emittedFacts.count)) != emittedFacts {
                streamOnceFailures.append("\(reply.debugDescription) chunk \(chunkSize) changed an emitted fact")
            }
        }
        if emittedFacts != finalResult.factsToRemember {
            streamOnceFailures.append("\(reply.debugDescription) chunk \(chunkSize): \(emittedFacts)")
        }
    }
}
check(prefixCount > 100, "streaming test covered every prefix split (\(prefixCount) prefixes)")
check(streamLeakFailures.isEmpty, "visible text never contains partial or complete tag markup at any split" + (streamLeakFailures.first.map { " (first: \($0))" } ?? ""))
check(streamMonotoneFailures.isEmpty, "visible text only grows as the reply streams" + (streamMonotoneFailures.first.map { " (first: \($0))" } ?? ""))
check(streamFinalFailures.isEmpty, "live text of the full reply equals the final spoken text")
check(streamOnceFailures.isEmpty, "every fact is emitted exactly once for every chunk size" + (streamOnceFailures.first.map { " (first: \($0))" } ?? ""))

check(UserMemoryTagParser.liveSpokenText(fromStreamingResponse: "Hello [REM") == "Hello", "partial opening is held back")
check(UserMemoryTagParser.liveSpokenText(fromStreamingResponse: "Hello [REMEMBER:pref") == "Hello", "partial fact is held back")
check(UserMemoryTagParser.liveSpokenText(fromStreamingResponse: "Hello [") == "Hello", "lone bracket is held back")
check(UserMemoryTagParser.liveSpokenText(fromStreamingResponse: "Hello [rem") == "Hello", "partial lowercase opening is held back")
check(UserMemoryTagParser.liveSpokenText(fromStreamingResponse: "Hello [X") == "Hello [X", "a bracket that cannot be a tag is shown")
check(UserMemoryTagParser.liveSpokenText(fromStreamingResponse: "Hello [REMEMBER:a] bye [REM") == "Hello bye", "complete tag removed and trailing partial held back")

// Chained with the job tag parser, in either order.
let chained = "Okay [JOB:summarise the doc] and [REMEMBER:likes short answers] done."
let memoryFirst = AgentJobTagParser.parse(UserMemoryTagParser.parse(chained).spokenText)
let jobFirst = UserMemoryTagParser.parse(AgentJobTagParser.parse(chained).spokenText)
check(UserMemoryTagParser.parse(chained).factsToRemember == ["likes short answers"], "memory tag found next to a job tag")
check(memoryFirst.spokenText == "Okay and done." && jobFirst.spokenText == "Okay and done.", "both parsers compose in either order")

// MARK: - Instructions

let instructions = UserMemoryTagParser.modelMemoryInstructions
check(!instructions.isEmpty, "modelMemoryInstructions is not empty")
check(instructions.contains("[REMEMBER:"), "instructions teach the tag format")
check(instructions.lowercased().contains("password"), "instructions forbid saving secrets")

// MARK: - Summary

print("")
if failedCheckNames.isEmpty {
    print("memory: all \(passedCheckCount) checks passed")
    exit(0)
} else {
    print("memory: \(failedCheckNames.count) FAILED of \(passedCheckCount + failedCheckNames.count)")
    for failedCheckName in failedCheckNames {
        print("  - \(failedCheckName)")
    }
    exit(1)
}
