//
//  UserMemoryStore.swift
//  leanring-buddy
//
//  Integrator API for memory (contract §4). Keeps the facts Deskbuddy
//  remembers about the user in
//  `~/Library/Application Support/Deskbuddy/memory.md` (≤ 8 000 characters,
//  deduplicated; rules in `UserMemoryDocument`), and builds the prompt
//  section that tells the companion and jobs what it knows.
//
//  Switch: UserDefaults `deskbuddy.memoryEnabled` (default on). Off means
//  nothing new is saved and nothing is added to prompts; existing facts stay
//  on disk until the user clears them.
//
//  Foundation + Combine only, so the logic tests can drive it with a
//  temporary file.
//

import Combine
import Foundation

@MainActor
final class UserMemoryStore: ObservableObject {
    static let shared = UserMemoryStore()

    static let memoryEnabledDefaultsKey = "deskbuddy.memoryEnabled"

    static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Deskbuddy", isDirectory: true)
            .appendingPathComponent("memory.md", isDirectory: false)
    }

    /// Oldest first.
    @Published private(set) var facts: [String] = []
    @Published var isMemoryEnabled: Bool {
        didSet { userDefaults.set(isMemoryEnabled, forKey: Self.memoryEnabledDefaultsKey) }
    }

    let fileURL: URL
    private let userDefaults: UserDefaults
    private var memoryDocument = UserMemoryDocument()

    init(fileURL: URL? = nil, userDefaults: UserDefaults = .standard) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        self.userDefaults = userDefaults
        self.isMemoryEnabled = (userDefaults.object(forKey: Self.memoryEnabledDefaultsKey) as? Bool) ?? true
        reload()
    }

    /// Size of `memory.md` as it would be written, for the settings page.
    var fileCharacterCount: Int {
        memoryDocument.renderedMarkdown.count
    }

    // MARK: - Editing

    /// Saves a fact (from a `[REMEMBER:]` tag or the user). Rereads the file
    /// first so hand edits made while the app was running aren't lost.
    @discardableResult
    func add(_ fact: String) -> UserMemoryAddOutcome {
        guard isMemoryEnabled else { return .memoryDisabled }
        reload()
        let addOutcome = memoryDocument.add(fact: fact)
        if case .added = addOutcome {
            save()
        }
        return addOutcome
    }

    func remove(_ fact: String) {
        reload()
        if memoryDocument.remove(fact: fact) {
            save()
        }
    }

    func clear() {
        memoryDocument.clear()
        save()
    }

    /// Reads `memory.md` again (a missing file means no facts).
    func reload() {
        let fileText = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        memoryDocument = UserMemoryDocument.parse(markdown: fileText)
        facts = memoryDocument.facts
    }

    // MARK: - Prompt

    /// The facts as a prompt section for the companion's and the jobs'
    /// instructions, or "" when memory is off or empty.
    func promptSection() -> String {
        guard isMemoryEnabled, !memoryDocument.facts.isEmpty else { return "" }
        let factLines = memoryDocument.facts.map { "- \($0)" }.joined(separator: "\n")
        return """
        what you remember about the user (saved from earlier conversations; use it when it helps, don't recite it unprompted, and if the user says something different now, trust them):
        \(factLines)
        """
    }

    // MARK: - File

    private func save() {
        facts = memoryDocument.facts
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(memoryDocument.renderedMarkdown.utf8).write(to: fileURL, options: .atomic)
            // Personal facts: readable by the user only.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            print("🧠 Couldn't save memory.md: \(error.localizedDescription)")
        }
    }
}
