// Standalone logic tests for the browser host installer
// (Browser/BrowserHostInstaller.swift): the native-messaging manifest JSON,
// per-browser paths, host binary path resolution (default and UserDefaults
// override), extension ID parsing, and a real install/uninstall into a
// temporary home folder. Compiled with the sources in sources.txt (see ../run.sh).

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

func thrownInstallError(_ throwingWork: () throws -> Any) -> BrowserHostInstaller.InstallError? {
    do {
        _ = try throwingWork()
        return nil
    } catch {
        return error as? BrowserHostInstaller.InstallError
    }
}

let developmentExtensionID = "abcdefghijklmnopabcdefghijklmnop"
let storeExtensionID = "ponmlkjihgfedcbaponmlkjihgfedcba"

// Each run gets its own temporary home folder and UserDefaults suite, so the
// tests never touch the real browsers or the app's settings.
let temporaryHomeDirectoryURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("deskbuddy-browser-host-tests-\(UUID().uuidString)", isDirectory: true)
let testUserDefaultsSuiteName = "deskbuddy.browser-host-tests.\(UUID().uuidString)"
let testUserDefaults = UserDefaults(suiteName: testUserDefaultsSuiteName)!
try! FileManager.default.createDirectory(at: temporaryHomeDirectoryURL, withIntermediateDirectories: true)
let browserHostInstaller = BrowserHostInstaller(homeDirectoryURL: temporaryHomeDirectoryURL, userDefaults: testUserDefaults)
let applicationSupportPath = temporaryHomeDirectoryURL.path + "/Library/Application Support"

// MARK: - Constants and browser list

print("Constants and browser list")
check(BrowserHostInstaller.nativeHostName == "com.deskbuddy.browser", "host name is com.deskbuddy.browser")
check(BrowserHostInstaller.isWellFormedExtensionID(BrowserHostInstaller.defaultExtensionID), "default extension ID is a well-formed Chrome extension ID")
let knownBrowserNames = BrowserHostInstaller.knownBrowsers.map(\.displayName)
check(knownBrowserNames == ["Google Chrome", "Google Chrome Beta", "Google Chrome Dev", "Google Chrome Canary",
                            "Microsoft Edge", "Brave", "Arc", "Vivaldi", "Chromium"],
      "all nine Chromium browsers are known, Chrome stable first")
let chromeStable = BrowserHostInstaller.knownBrowsers[0]
let arcBrowser = BrowserHostInstaller.knownBrowsers.first { $0.displayName == "Arc" }!
let braveBrowser = BrowserHostInstaller.knownBrowsers.first { $0.displayName == "Brave" }!
check(browserHostInstaller.manifestFileURL(for: chromeStable).path
        == applicationSupportPath + "/Google/Chrome/NativeMessagingHosts/com.deskbuddy.browser.json",
      "Chrome manifest path")
check(browserHostInstaller.nativeMessagingHostsDirectoryURL(for: arcBrowser).path
        == applicationSupportPath + "/Arc/User Data/NativeMessagingHosts",
      "Arc keeps NativeMessagingHosts under User Data")
check(browserHostInstaller.nativeMessagingHostsDirectoryURL(for: braveBrowser).path
        == applicationSupportPath + "/BraveSoftware/Brave-Browser/NativeMessagingHosts",
      "Brave NativeMessagingHosts path")
check(browserHostInstaller.extensionIDsFileURL.path
        == applicationSupportPath + "/Deskbuddy/BrowserBridge/extension-ids.txt",
      "extension-ids.txt lives in Deskbuddy/BrowserBridge")

// MARK: - Host binary path

print("Host binary path")
check(browserHostInstaller.hostBinaryPath() == applicationSupportPath + "/Deskbuddy/bin/deskbuddy-browser-host",
      "default host path is DESKBUDDY_SUPPORT/bin/deskbuddy-browser-host")
testUserDefaults.set("  /opt/custom/deskbuddy-browser-host \n", forKey: "BrowserHostExecutablePath")
check(browserHostInstaller.hostBinaryPath() == "/opt/custom/deskbuddy-browser-host", "UserDefaults override wins, trimmed")
testUserDefaults.set("~/bin/host", forKey: "BrowserHostExecutablePath")
check(browserHostInstaller.hostBinaryPath() == NSHomeDirectory() + "/bin/host", "override expands a tilde")
testUserDefaults.set("   ", forKey: "BrowserHostExecutablePath")
check(browserHostInstaller.hostBinaryPath().hasSuffix("/Deskbuddy/bin/deskbuddy-browser-host"), "blank override is ignored")
testUserDefaults.removeObject(forKey: "BrowserHostExecutablePath")

// MARK: - Extension IDs

print("Extension IDs")
check(BrowserHostInstaller.isWellFormedExtensionID(developmentExtensionID), "32 letters a–p is well formed")
check(!BrowserHostInstaller.isWellFormedExtensionID("abcdefghijklmnopabcdefghijklmnoq"), "q is outside a–p")
check(!BrowserHostInstaller.isWellFormedExtensionID("abc"), "short ID is malformed")
check(!BrowserHostInstaller.isWellFormedExtensionID(developmentExtensionID.uppercased()), "upper case is malformed")
check(BrowserHostInstaller.configuredExtensionIDs(defaultExtensionID: "", userDefaultsCommaList: nil).isEmpty,
      "no default and no list gives no IDs")
check(BrowserHostInstaller.configuredExtensionIDs(
        defaultExtensionID: storeExtensionID,
        userDefaultsCommaList: " \(developmentExtensionID) , bogus,\(storeExtensionID),,") == [storeExtensionID, developmentExtensionID],
      "default first, list trimmed, malformed and duplicate entries dropped")
testUserDefaults.set(developmentExtensionID, forKey: "browserExtensionIDs")
check(browserHostInstaller.configuredExtensionIDs() == [BrowserHostInstaller.defaultExtensionID, developmentExtensionID], "reads the browserExtensionIDs UserDefaults key after the built-in ID")
testUserDefaults.removeObject(forKey: "browserExtensionIDs")

// MARK: - Manifest JSON

print("Manifest JSON")
let hostPathWithSpaces = "/Users/someone/Library/Application Support/Deskbuddy/bin/deskbuddy-browser-host"
let manifestData = try! BrowserHostInstaller.manifestJSONData(
    hostBinaryPath: hostPathWithSpaces, extensionIDs: [developmentExtensionID, storeExtensionID])
let manifestObject = (try? JSONSerialization.jsonObject(with: manifestData)) as? [String: Any] ?? [:]
check(Set(manifestObject.keys) == ["name", "description", "path", "type", "allowed_origins"], "manifest has exactly the contract keys")
check(manifestObject["name"] as? String == "com.deskbuddy.browser", "manifest name")
check(manifestObject["description"] as? String == "Deskbuddy browser connection", "manifest description")
check(manifestObject["path"] as? String == hostPathWithSpaces, "manifest path is the absolute host path, spaces intact")
check(manifestObject["type"] as? String == "stdio", "manifest type is stdio")
check(manifestObject["allowed_origins"] as? [String] == [
        "chrome-extension://\(developmentExtensionID)/", "chrome-extension://\(storeExtensionID)/"],
      "allowed_origins are chrome-extension://<id>/ in order")
let manifestText = String(decoding: manifestData, as: UTF8.self)
check(!manifestText.contains("\\/"), "slashes are not escaped")
let repeatedManifestData = try! BrowserHostInstaller.manifestJSONData(
    hostBinaryPath: hostPathWithSpaces, extensionIDs: [developmentExtensionID, storeExtensionID])
check(repeatedManifestData == manifestData, "manifest bytes are identical across builds (sorted keys)")
check(BrowserHostInstaller.extensionIDsFileContents(extensionIDs: [developmentExtensionID, storeExtensionID])
        == "\(developmentExtensionID)\n\(storeExtensionID)\n",
      "extension-ids.txt is one ID per line")

// MARK: - Install / uninstall in a temporary home

print("Install and uninstall")
check(browserHostInstaller.installedBrowsers().isEmpty, "no browsers in an empty home")

let fakeHostBinaryURL = temporaryHomeDirectoryURL.appendingPathComponent("deskbuddy-browser-host")
try! Data("#!/bin/sh\n".utf8).write(to: fakeHostBinaryURL)
try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeHostBinaryURL.path)

check(thrownInstallError { try browserHostInstaller.installManifests(hostBinaryPath: fakeHostBinaryURL.path, extensionIDs: []) }
        == .noExtensionIDs,
      "installing with no extension IDs throws noExtensionIDs")
check(thrownInstallError { try browserHostInstaller.installManifests(hostBinaryPath: fakeHostBinaryURL.path, extensionIDs: ["bad"]) }
        == .invalidExtensionID("bad"),
      "installing with a malformed ID throws invalidExtensionID")
check(thrownInstallError { try browserHostInstaller.installManifests(hostBinaryPath: "/nonexistent/host", extensionIDs: [developmentExtensionID]) }
        == .hostBinaryNotFound(path: "/nonexistent/host"),
      "installing with a missing host binary throws hostBinaryNotFound")
check(thrownInstallError { try browserHostInstaller.installManifests(hostBinaryPath: "relative/host", extensionIDs: [developmentExtensionID]) }
        == .hostBinaryNotFound(path: "relative/host"),
      "a relative host path is refused")
check(thrownInstallError { try browserHostInstaller.installManifests(hostBinaryPath: fakeHostBinaryURL.path, extensionIDs: [developmentExtensionID]) }
        == .noSupportedBrowserInstalled,
      "installing with no browsers throws noSupportedBrowserInstalled")

// Pretend Chrome and Arc have run (data folders exist; Arc's manifest folder does not yet).
try! FileManager.default.createDirectory(atPath: applicationSupportPath + "/Google/Chrome", withIntermediateDirectories: true)
try! FileManager.default.createDirectory(atPath: applicationSupportPath + "/Arc/User Data", withIntermediateDirectories: true)
// A plain file where a browser folder would be does not count as installed.
try! FileManager.default.createDirectory(atPath: applicationSupportPath + "/BraveSoftware", withIntermediateDirectories: true)
try! Data().write(to: URL(fileURLWithPath: applicationSupportPath + "/BraveSoftware/Brave-Browser"))
check(browserHostInstaller.installedBrowsers().map(\.displayName) == ["Google Chrome", "Arc"],
      "installedBrowsers finds browsers whose data folder exists")

let registeredBrowserNames = (try? browserHostInstaller.installManifests(
    hostBinaryPath: fakeHostBinaryURL.path, extensionIDs: [developmentExtensionID])) ?? []
check(registeredBrowserNames == ["Google Chrome", "Arc"], "install registers with the installed browsers")
let writtenChromeManifest = (try? Data(contentsOf: browserHostInstaller.manifestFileURL(for: chromeStable))) ?? Data()
check(writtenChromeManifest == (try! BrowserHostInstaller.manifestJSONData(
        hostBinaryPath: fakeHostBinaryURL.path, extensionIDs: [developmentExtensionID])),
      "Chrome manifest on disk matches the builder")
check(FileManager.default.fileExists(atPath: browserHostInstaller.manifestFileURL(for: arcBrowser).path),
      "Arc's NativeMessagingHosts folder is created and holds the manifest")
check((try? String(contentsOf: browserHostInstaller.extensionIDsFileURL, encoding: .utf8)) == "\(developmentExtensionID)\n",
      "extension-ids.txt is written")

let unregisteredBrowserNames = browserHostInstaller.uninstallManifests()
check(unregisteredBrowserNames == ["Google Chrome", "Arc"], "uninstall removes the manifests it installed")
check(!FileManager.default.fileExists(atPath: browserHostInstaller.manifestFileURL(for: chromeStable).path),
      "Chrome manifest is gone after uninstall")
check(browserHostInstaller.uninstallManifests().isEmpty, "a second uninstall is a no-op")

// Clean up before reporting, because exit(1) skips anything after it.
try? FileManager.default.removeItem(at: temporaryHomeDirectoryURL)
testUserDefaults.removePersistentDomain(forName: testUserDefaultsSuiteName)

print("browser-host: \(passedCheckCount) passed, \(failedCheckNames.count) failed")
if !failedCheckNames.isEmpty {
    print("Failed: \(failedCheckNames.joined(separator: ", "))")
    exit(1)
}
