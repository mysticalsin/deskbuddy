//
//  BrowserHostInstaller.swift
//  leanring-buddy
//
//  Registers the Deskbuddy native-messaging host (`deskbuddy-browser-host`,
//  built by scripts/build-browser-host.sh) with every installed Chromium
//  browser, so the Deskbuddy extension can reach the app
//  (docs/P4-CONTRACTS.md §1).
//
//  Chromium browsers look for `<host name>.json` in a per-user
//  `NativeMessagingHosts/` folder inside their own Application Support
//  folder. The manifest's `allowed_origins` lists the extension IDs that may
//  launch the host, and the same IDs go to `BrowserBridge/extension-ids.txt`
//  so the host can check the caller again at launch.
//
//  Foundation only (no AppKit), so tools/logic-tests/browser-host can compile
//  it as is.
//

import Foundation

nonisolated struct BrowserHostInstaller {
    static let nativeHostName = "com.deskbuddy.browser"
    static let nativeHostDescription = "Deskbuddy browser connection"
    static let hostExecutableName = "deskbuddy-browser-host"

    /// UserDefaults override for the host binary path (developer builds).
    static let hostExecutablePathUserDefaultsKey = "BrowserHostExecutablePath"

    /// UserDefaults comma list of extra allowed extension IDs (for example an
    /// unpacked development build's ID).
    static let extensionIDsUserDefaultsKey = "browserExtensionIDs"

    /// ID of the unpacked `extension/` build: Chrome derives it from the
    /// public `key` in extension/manifest.json, so it is the same on every
    /// machine. A Web Store build would add its own ID via `browserExtensionIDs`.
    static let defaultExtensionID = "iilgdkgajlaokimpmhdbpmcfdkggkfin"

    nonisolated struct KnownBrowser: Equatable, Sendable {
        let displayName: String
        /// The browser's data folder relative to `~/Library/Application Support`.
        /// It exists once the browser has run at least once.
        let applicationSupportRelativePath: String
    }

    /// Every Chromium browser the installer knows. Arc keeps its profile
    /// data, and so its `NativeMessagingHosts`, one level down in `User Data`.
    static let knownBrowsers: [KnownBrowser] = [
        KnownBrowser(displayName: "Google Chrome", applicationSupportRelativePath: "Google/Chrome"),
        KnownBrowser(displayName: "Google Chrome Beta", applicationSupportRelativePath: "Google/Chrome Beta"),
        KnownBrowser(displayName: "Google Chrome Dev", applicationSupportRelativePath: "Google/Chrome Dev"),
        KnownBrowser(displayName: "Google Chrome Canary", applicationSupportRelativePath: "Google/Chrome Canary"),
        KnownBrowser(displayName: "Microsoft Edge", applicationSupportRelativePath: "Microsoft Edge"),
        KnownBrowser(displayName: "Brave", applicationSupportRelativePath: "BraveSoftware/Brave-Browser"),
        KnownBrowser(displayName: "Arc", applicationSupportRelativePath: "Arc/User Data"),
        KnownBrowser(displayName: "Vivaldi", applicationSupportRelativePath: "Vivaldi"),
        KnownBrowser(displayName: "Chromium", applicationSupportRelativePath: "Chromium"),
    ]

    nonisolated enum InstallError: Error, Equatable, LocalizedError {
        case noExtensionIDs
        case invalidExtensionID(String)
        case hostBinaryNotFound(path: String)
        case noSupportedBrowserInstalled

        var errorDescription: String? {
            switch self {
            case .noExtensionIDs:
                return "No Deskbuddy extension ID is configured, so no browser would be allowed to connect."
            case .invalidExtensionID(let invalidExtensionID):
                return "\"\(invalidExtensionID)\" is not a Chrome extension ID (32 letters a–p)."
            case .hostBinaryNotFound(let path):
                return "The browser host is missing at \(path). Run scripts/build-browser-host.sh --install."
            case .noSupportedBrowserInstalled:
                return "No supported Chromium browser (Chrome, Edge, Brave, Arc, Vivaldi, Chromium) was found."
            }
        }
    }

    let homeDirectoryURL: URL
    let userDefaults: UserDefaults
    let fileManager: FileManager

    /// The real user's home, UserDefaults and file system. Tests pass a
    /// temporary home folder and their own UserDefaults suite instead.
    init(
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) {
        self.homeDirectoryURL = homeDirectoryURL
        self.userDefaults = userDefaults
        self.fileManager = fileManager
    }

    // MARK: - Paths

    var applicationSupportDirectoryURL: URL {
        return homeDirectoryURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
    }

    /// `~/Library/Application Support/Deskbuddy` (`DESKBUDDY_SUPPORT`).
    var deskbuddySupportDirectoryURL: URL {
        return applicationSupportDirectoryURL.appendingPathComponent("Deskbuddy", isDirectory: true)
    }

    var extensionIDsFileURL: URL {
        return deskbuddySupportDirectoryURL
            .appendingPathComponent("BrowserBridge", isDirectory: true)
            .appendingPathComponent("extension-ids.txt", isDirectory: false)
    }

    func browserDataDirectoryURL(for knownBrowser: KnownBrowser) -> URL {
        return applicationSupportDirectoryURL.appendingPathComponent(knownBrowser.applicationSupportRelativePath, isDirectory: true)
    }

    func nativeMessagingHostsDirectoryURL(for knownBrowser: KnownBrowser) -> URL {
        return browserDataDirectoryURL(for: knownBrowser).appendingPathComponent("NativeMessagingHosts", isDirectory: true)
    }

    func manifestFileURL(for knownBrowser: KnownBrowser) -> URL {
        return nativeMessagingHostsDirectoryURL(for: knownBrowser)
            .appendingPathComponent("\(Self.nativeHostName).json", isDirectory: false)
    }

    /// Where the host binary lives: the `BrowserHostExecutablePath` override
    /// when set, else `DESKBUDDY_SUPPORT/bin/deskbuddy-browser-host`, which is
    /// where `scripts/build-browser-host.sh --install` puts it.
    func hostBinaryPath() -> String {
        if let overriddenHostPath = userDefaults.string(forKey: Self.hostExecutablePathUserDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !overriddenHostPath.isEmpty {
            return (overriddenHostPath as NSString).expandingTildeInPath
        }
        return deskbuddySupportDirectoryURL
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent(Self.hostExecutableName, isDirectory: false)
            .path
    }

    // MARK: - Extension IDs

    static func isWellFormedExtensionID(_ candidateExtensionID: String) -> Bool {
        guard candidateExtensionID.count == 32 else { return false }
        return candidateExtensionID.unicodeScalars.allSatisfy { scalar in
            scalar.value >= UnicodeScalar("a").value && scalar.value <= UnicodeScalar("p").value
        }
    }

    /// The default ID (when set) followed by the `browserExtensionIDs`
    /// comma list, trimmed, deduplicated, in order. Malformed entries are
    /// skipped with a warning so one typo does not block the others.
    static func configuredExtensionIDs(defaultExtensionID: String, userDefaultsCommaList: String?) -> [String] {
        let candidateExtensionIDs = [defaultExtensionID] + (userDefaultsCommaList ?? "").split(separator: ",").map(String.init)
        var configuredIDs: [String] = []
        for candidateExtensionID in candidateExtensionIDs {
            let trimmedExtensionID = candidateExtensionID.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedExtensionID.isEmpty || configuredIDs.contains(trimmedExtensionID) { continue }
            guard isWellFormedExtensionID(trimmedExtensionID) else {
                print("⚠️ BrowserHostInstaller: ignoring malformed extension ID \"\(trimmedExtensionID)\"")
                continue
            }
            configuredIDs.append(trimmedExtensionID)
        }
        return configuredIDs
    }

    func configuredExtensionIDs() -> [String] {
        return Self.configuredExtensionIDs(
            defaultExtensionID: Self.defaultExtensionID,
            userDefaultsCommaList: userDefaults.string(forKey: Self.extensionIDsUserDefaultsKey)
        )
    }

    // MARK: - Manifest

    /// The contract §1 manifest fields.
    nonisolated private struct NativeMessagingHostManifest: Encodable {
        let name: String
        let description: String
        let path: String
        let type: String
        let allowed_origins: [String]
    }

    /// The `com.deskbuddy.browser.json` manifest (contract §1) for a host at
    /// `hostBinaryPath` that the given extensions may launch.
    static func manifestJSONData(hostBinaryPath: String, extensionIDs: [String]) throws -> Data {
        let hostManifest = NativeMessagingHostManifest(
            name: nativeHostName,
            description: nativeHostDescription,
            path: hostBinaryPath,
            type: "stdio",
            allowed_origins: extensionIDs.map { extensionID in "chrome-extension://\(extensionID)/" }
        )
        let manifestEncoder = JSONEncoder()
        // JSONEncoder does not keep declaration order, so keys are sorted to
        // make the file byte-identical across writes (Chrome ignores order).
        manifestEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try manifestEncoder.encode(hostManifest)
    }

    /// `extension-ids.txt`: one ID per line, newline-terminated.
    static func extensionIDsFileContents(extensionIDs: [String]) -> String {
        return extensionIDs.map { extensionID in extensionID + "\n" }.joined()
    }

    // MARK: - Install / uninstall

    /// Browsers whose data folder exists, i.e. that have run on this Mac.
    func installedBrowsers() -> [KnownBrowser] {
        return Self.knownBrowsers.filter { knownBrowser in
            var isDirectory: ObjCBool = false
            let browserDataDirectoryPath = browserDataDirectoryURL(for: knownBrowser).path
            return fileManager.fileExists(atPath: browserDataDirectoryPath, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    /// Writes `extension-ids.txt` and the manifest into every installed
    /// browser's `NativeMessagingHosts/` (created when missing). Returns the
    /// display names of the browsers it registered with.
    @discardableResult
    func installManifests(hostBinaryPath: String, extensionIDs: [String]) throws -> [String] {
        guard !extensionIDs.isEmpty else { throw InstallError.noExtensionIDs }
        if let invalidExtensionID = extensionIDs.first(where: { !Self.isWellFormedExtensionID($0) }) {
            throw InstallError.invalidExtensionID(invalidExtensionID)
        }
        // Chrome refuses a manifest whose path is not an existing absolute
        // file, and the failure only shows in the extension as a vague
        // "host not found"; catch it here with a useful message instead.
        guard hostBinaryPath.hasPrefix("/"), fileManager.isExecutableFile(atPath: hostBinaryPath) else {
            throw InstallError.hostBinaryNotFound(path: hostBinaryPath)
        }
        let browsersToRegisterWith = installedBrowsers()
        guard !browsersToRegisterWith.isEmpty else { throw InstallError.noSupportedBrowserInstalled }

        // The host checks the caller against this file, so it is written
        // before any manifest can launch the host.
        try fileManager.createDirectory(at: extensionIDsFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(Self.extensionIDsFileContents(extensionIDs: extensionIDs).utf8).write(to: extensionIDsFileURL, options: .atomic)

        let manifestData = try Self.manifestJSONData(hostBinaryPath: hostBinaryPath, extensionIDs: extensionIDs)
        var registeredBrowserNames: [String] = []
        for knownBrowser in browsersToRegisterWith {
            try fileManager.createDirectory(at: nativeMessagingHostsDirectoryURL(for: knownBrowser), withIntermediateDirectories: true)
            try manifestData.write(to: manifestFileURL(for: knownBrowser), options: .atomic)
            registeredBrowserNames.append(knownBrowser.displayName)
        }
        return registeredBrowserNames
    }

    /// Removes the manifest from every known browser (installed or not).
    /// Returns the display names of the browsers a manifest was removed from.
    @discardableResult
    func uninstallManifests() -> [String] {
        var unregisteredBrowserNames: [String] = []
        for knownBrowser in Self.knownBrowsers {
            let manifestFilePath = manifestFileURL(for: knownBrowser).path
            guard fileManager.fileExists(atPath: manifestFilePath) else { continue }
            do {
                try fileManager.removeItem(atPath: manifestFilePath)
                unregisteredBrowserNames.append(knownBrowser.displayName)
            } catch {
                print("⚠️ BrowserHostInstaller: could not remove \(manifestFilePath): \(error)")
            }
        }
        return unregisteredBrowserNames
    }
}
