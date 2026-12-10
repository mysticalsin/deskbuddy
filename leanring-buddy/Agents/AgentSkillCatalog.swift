//
//  AgentSkillCatalog.swift
//  leanring-buddy
//
//  Finds the skills the background agent may use. Bundled skills are copied to
//  `~/Library/Application Support/Deskbuddy/skills/` by
//  `scripts/build-harness.sh --install`; the user's own skills live next to
//  them in `user-skills/`. Each skill is a folder holding a SKILL.md whose YAML
//  frontmatter carries `name` and `description`. The harness lists them in the
//  agent's system prompt and the agent reads a SKILL.md when it needs it.
//

import Foundation

nonisolated enum AgentSkillCatalog {
    /// Same limits the harness enforces on `/turn`; skills outside them would
    /// make the whole turn fail, so they are skipped here instead.
    static let maximumSkillCount = 200
    static let maximumDescriptionLength = 400

    static func defaultSkillsDirectoryURLs(applicationSupportURL: URL) -> (bundled: URL, user: URL) {
        (
            bundled: applicationSupportURL.appendingPathComponent("skills", isDirectory: true),
            user: applicationSupportURL.appendingPathComponent("user-skills", isDirectory: true)
        )
    }

    /// Reads every `<folder>/SKILL.md` under the bundled and user folders. A
    /// user skill with the same name as a bundled one replaces it, so users can
    /// override a bundled skill. Sorted by name for a stable prompt (which keeps
    /// the harness's prompt cache warm across jobs).
    static func discoverSkills(
        bundledSkillsDirectoryURL: URL,
        userSkillsDirectoryURL: URL,
        fileManager: FileManager = .default
    ) -> [AgentHarnessSkillReference] {
        var skillsByName: [String: AgentHarnessSkillReference] = [:]
        for skillsDirectoryURL in [bundledSkillsDirectoryURL, userSkillsDirectoryURL] {
            for skillReference in skillsInDirectory(skillsDirectoryURL, fileManager: fileManager) {
                skillsByName[skillReference.name] = skillReference
            }
        }
        let sortedSkills = skillsByName.values.sorted { $0.name < $1.name }
        return Array(sortedSkills.prefix(maximumSkillCount))
    }

    private static func skillsInDirectory(_ skillsDirectoryURL: URL, fileManager: FileManager) -> [AgentHarnessSkillReference] {
        guard let skillFolderURLs = try? fileManager.contentsOfDirectory(
            at: skillsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var discoveredSkills: [AgentHarnessSkillReference] = []
        for skillFolderURL in skillFolderURLs {
            let skillFileURL = skillFolderURL.appendingPathComponent("SKILL.md")
            guard let skillFileContents = try? String(contentsOf: skillFileURL, encoding: .utf8),
                  let frontmatter = parseFrontmatter(skillFileContents),
                  let skillName = frontmatter["name"],
                  isValidSkillName(skillName),
                  let skillDescription = frontmatter["description"],
                  !skillDescription.isEmpty,
                  skillDescription.count <= maximumDescriptionLength
            else { continue }
            discoveredSkills.append(AgentHarnessSkillReference(
                name: skillName,
                description: skillDescription,
                path: skillFileURL.standardizedFileURL.path
            ))
        }
        return discoveredSkills
    }

    /// `^[a-z0-9][a-z0-9-]{0,63}$`, matching the harness's validation.
    static func isValidSkillName(_ candidateSkillName: String) -> Bool {
        guard (1...64).contains(candidateSkillName.count) else { return false }
        let allowedCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        guard candidateSkillName.allSatisfy({ allowedCharacters.contains($0) }) else { return false }
        return candidateSkillName.first != "-"
    }

    /// Minimal frontmatter reader for `key: value` lines between the opening
    /// and closing `---`. Values may be wrapped in single or double quotes.
    /// Skill frontmatter only needs flat string keys, so no YAML library.
    static func parseFrontmatter(_ skillFileContents: String) -> [String: String]? {
        let contentLines = skillFileContents.components(separatedBy: .newlines)
        guard contentLines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }

        var frontmatterValues: [String: String] = [:]
        for contentLine in contentLines.dropFirst() {
            let trimmedLine = contentLine.trimmingCharacters(in: .whitespaces)
            if trimmedLine == "---" { return frontmatterValues }
            guard let separatorIndex = trimmedLine.firstIndex(of: ":") else { continue }
            let key = trimmedLine[..<separatorIndex].trimmingCharacters(in: .whitespaces)
            var value = trimmedLine[trimmedLine.index(after: separatorIndex)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2,
               let firstCharacter = value.first, let lastCharacter = value.last,
               (firstCharacter == "\"" && lastCharacter == "\"") || (firstCharacter == "'" && lastCharacter == "'") {
                value = String(value.dropFirst().dropLast())
            }
            guard !key.isEmpty else { continue }
            frontmatterValues[key] = value
        }
        // No closing `---`: not valid frontmatter.
        return nil
    }
}
