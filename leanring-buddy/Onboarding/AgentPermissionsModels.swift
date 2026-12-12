//
//  AgentPermissionsModels.swift
//  leanring-buddy
//
//  Pure (Foundation-only) part of the "What agents can reach" inspector:
//  the access states a row can show, how raw probe results (Apple Event
//  OSStatus codes, folder-open errno values) map to them, which folders may
//  be probed without risking a privacy prompt, and the Automation targets
//  worth listing. Background jobs run as child processes of Deskbuddy, so
//  macOS attributes their file, data and Apple Event access to Deskbuddy:
//  what this page shows is what the agents inherit.
//

import Foundation

nonisolated enum AgentPermissionAccessState: Equatable {
    case allowed
    /// Contacts/Photos "limited" or Calendar "write only": partial access.
    case partiallyAllowed
    case notAllowed
    /// macOS will ask the first time an agent touches it.
    case notAskedYet
    /// Blocked by a configuration profile or parental controls.
    case restricted
    /// Automation can only be checked while the target app is running.
    case targetAppNotRunning
    /// Folder rows are only checked on request (see `shouldProbeFolderAutomatically`).
    case notChecked
    case checking
    case unknown

    var isAllowed: Bool {
        self == .allowed || self == .partiallyAllowed
    }
}

/// Apple Event Manager result codes returned by
/// `AEDeterminePermissionToAutomateTarget`.
nonisolated enum AppleEventPermissionResultCode {
    static let granted: Int32 = 0                      // noErr
    static let notPermitted: Int32 = -1743             // errAEEventNotPermitted
    static let wouldRequireUserConsent: Int32 = -1744  // errAEEventWouldRequireUserConsent
    static let targetProcessNotFound: Int32 = -600     // procNotFound
}

nonisolated enum AgentPermissionProbeInterpretation {
    /// `nil` means the probe did not answer in time (the target app can be
    /// busy launching or hung).
    static func accessState(forAutomationProbeResultCode automationProbeResultCode: Int32?) -> AgentPermissionAccessState {
        guard let automationProbeResultCode else { return .unknown }
        switch automationProbeResultCode {
        case AppleEventPermissionResultCode.granted:
            return .allowed
        case AppleEventPermissionResultCode.notPermitted:
            return .notAllowed
        case AppleEventPermissionResultCode.wouldRequireUserConsent:
            return .notAskedYet
        case AppleEventPermissionResultCode.targetProcessNotFound:
            return .targetAppNotRunning
        default:
            return .unknown
        }
    }

    /// `nil` means `opendir` succeeded. A TCC refusal surfaces as EPERM; plain
    /// POSIX permission problems as EACCES. A missing folder is unknown.
    static func accessState(forFolderOpenErrorNumber folderOpenErrorNumber: Int32?) -> AgentPermissionAccessState {
        guard let folderOpenErrorNumber else { return .allowed }
        switch folderOpenErrorNumber {
        case EPERM, EACCES:
            return .notAllowed
        default:
            return .unknown
        }
    }

    /// There is no public API that reads the Files & Folders status without
    /// side effects: listing a protected folder whose status is still "not
    /// asked" makes macOS show its prompt. Once a folder has been checked
    /// (granted or refused), listing it again cannot prompt, so only folders
    /// the user already checked are re-probed automatically.
    static func shouldProbeFolderAutomatically(
        folderIdentifier: String,
        previouslyCheckedFolderIdentifiers: Set<String>
    ) -> Bool {
        previouslyCheckedFolderIdentifiers.contains(folderIdentifier)
    }
}

/// A user folder shown in the Files & Folders group.
nonisolated struct AgentFolderProbeTarget: Equatable {
    let identifier: String
    let folderName: String
    /// The folder's location relative to the home directory.
    let homeRelativePath: String

    /// Desktop, Documents and Downloads are TCC-protected; Pictures is not on
    /// its own (the Photos library is, and has its own row), but agents read
    /// it often enough that the row is useful.
    static let standardFolders: [AgentFolderProbeTarget] = [
        AgentFolderProbeTarget(identifier: "desktop", folderName: "Desktop", homeRelativePath: "Desktop"),
        AgentFolderProbeTarget(identifier: "documents", folderName: "Documents", homeRelativePath: "Documents"),
        AgentFolderProbeTarget(identifier: "downloads", folderName: "Downloads", homeRelativePath: "Downloads"),
        AgentFolderProbeTarget(identifier: "pictures", folderName: "Pictures", homeRelativePath: "Pictures"),
    ]
}

/// An app agents commonly script with AppleScript / JXA.
nonisolated struct AgentAutomationTarget: Equatable {
    let identifier: String
    let appName: String
    let bundleIdentifier: String

    static let commonTargets: [AgentAutomationTarget] = [
        AgentAutomationTarget(identifier: "finder", appName: "Finder", bundleIdentifier: "com.apple.finder"),
        AgentAutomationTarget(identifier: "system-events", appName: "System Events", bundleIdentifier: "com.apple.systemevents"),
        AgentAutomationTarget(identifier: "safari", appName: "Safari", bundleIdentifier: "com.apple.Safari"),
        AgentAutomationTarget(identifier: "chrome", appName: "Google Chrome", bundleIdentifier: "com.google.Chrome"),
        AgentAutomationTarget(identifier: "mail", appName: "Mail", bundleIdentifier: "com.apple.mail"),
        AgentAutomationTarget(identifier: "notes", appName: "Notes", bundleIdentifier: "com.apple.Notes"),
        AgentAutomationTarget(identifier: "messages", appName: "Messages", bundleIdentifier: "com.apple.MobileSMS"),
        AgentAutomationTarget(identifier: "music", appName: "Music", bundleIdentifier: "com.apple.Music"),
        AgentAutomationTarget(identifier: "terminal", appName: "Terminal", bundleIdentifier: "com.apple.Terminal"),
    ]
}
