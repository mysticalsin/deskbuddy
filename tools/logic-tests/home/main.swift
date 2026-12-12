// Standalone logic tests for the Home window's settings: the page catalog
// (sidebar groups, provider/developer visibility, fallback page), search,
// deep links, the build footer, the settings key registry and defaults, the
// value rules (voice speed, cursor colour, languages, models, agent folder),
// shortcut labels and the microphone device / level logic.
// Compiled together with the app sources listed in sources.txt (see ../run.sh).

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

// MARK: - Pages and sidebar

print("pages and sidebar")
check(HomeSettingsPage.allCases.map(\.rawValue) == [
    "account", "billing", "general", "language", "referral", "voice", "microphone", "dictation",
    "shortcuts", "cursor", "agents", "routines", "memory", "integrations", "developer",
], "page enum order matches the contract")
check(Set(HomeSettingsPage.allCases.filter(\.isProviderBacked)) == [.account, .billing, .referral, .routines, .memory, .integrations],
      "exactly the six provider pages are provider-backed")
check(HomeSettingsPage.allCases.allSatisfy { !$0.searchableRowTitles.isEmpty }, "every page declares searchable rows")
check(HomeSettingsPage.allCases.allSatisfy { Set($0.searchableRowTitles).count == $0.searchableRowTitles.count },
      "no page declares the same row twice")

let noProvidersAvailability = HomeSettingsPageAvailability()
let noProvidersSections = noProvidersAvailability.visibleSidebarSections
check(noProvidersSections.map(\.group) == [.deskbuddy], "without providers or developer flag only the Deskbuddy group shows")
check(noProvidersSections.first?.pages == [.general, .language, .voice, .microphone, .dictation, .shortcuts, .cursor, .agents],
      "Deskbuddy group lists the built-in pages in order")

let fullAvailability = HomeSettingsPageAvailability(
    providerBackedPagesWithProviders: [.account, .billing, .referral, .routines, .memory, .integrations],
    isDeveloperPageVisible: true,
    hasAgentPermissionsSection: true
)
let fullSections = fullAvailability.visibleSidebarSections
check(fullSections.map(\.group) == [.personal, .deskbuddy, .internalTools], "all three groups in order when everything is provided")
check(fullSections[0].pages == [.account, .billing, .referral], "Personal = account, billing, referral")
check(fullSections[1].pages == [.general, .language, .voice, .microphone, .dictation, .shortcuts, .cursor, .agents, .routines, .memory, .integrations],
      "Deskbuddy group order with provider pages")
check(fullSections[2].pages == [.developer], "Internal = developer")

let billingOnlyAvailability = HomeSettingsPageAvailability(providerBackedPagesWithProviders: [.billing])
check(billingOnlyAvailability.visibleSidebarSections.first?.pages == [.billing], "a single provider shows only its page in Personal")
check(noProvidersAvailability.resolvedPage(forRequestedPage: .billing) == .general, "a hidden provider page falls back to General")
check(noProvidersAvailability.resolvedPage(forRequestedPage: .developer) == .general, "hidden developer page falls back to General")
check(noProvidersAvailability.resolvedPage(forRequestedPage: nil) == .general, "no request resolves to General")
check(fullAvailability.resolvedPage(forRequestedPage: .memory) == .memory, "a provided page resolves to itself")
check(noProvidersAvailability.resolvedPage(forRequestedPage: .voice) == .voice, "built-in page resolves to itself")

// MARK: - Search

print("search")
check(HomeSettingsSearch.results(forQuery: "   ", availability: fullAvailability).isEmpty, "blank query returns no results")
let dockResults = HomeSettingsSearch.results(forQuery: "dock", availability: fullAvailability)
check(dockResults.count == 1 && dockResults[0].page == .general && dockResults[0].matchingRowTitles == [HomeSettingsRowTitle.showInDock],
      "'dock' finds General → Show in Dock")
let accentResults = HomeSettingsSearch.results(forQuery: "DICTÉE", availability: fullAvailability)
check(accentResults.isEmpty, "unrelated accented query finds nothing")
let caseResults = HomeSettingsSearch.results(forQuery: "SPEECH spéed", availability: fullAvailability)
check(caseResults.first?.matchingRowTitles == [HomeSettingsRowTitle.speechSpeed], "search ignores case and accents")
let voiceSpeedResults = HomeSettingsSearch.results(forQuery: "voice speed", availability: fullAvailability)
check(voiceSpeedResults.count == 1 && voiceSpeedResults[0].page == .voice && voiceSpeedResults[0].matchingRowTitles == [HomeSettingsRowTitle.speechSpeed],
      "'voice speed' uses the page title to find Speech speed")
let voiceResults = HomeSettingsSearch.results(forQuery: "voice", availability: fullAvailability)
let voicePageResult = voiceResults.first { $0.page == .voice }
check(voicePageResult?.pageTitleMatches == true, "'voice' matches the Voice page title")
check(voicePageResult?.matchingRowTitles == [HomeSettingsRowTitle.voiceEngine, HomeSettingsRowTitle.speakerVoice],
      "'voice' lists only rows that say voice, not every Voice row")
let shortcutResults = HomeSettingsSearch.results(forQuery: "shortcut", availability: noProvidersAvailability)
check(shortcutResults.map(\.page) == [.dictation, .shortcuts], "results come in sidebar order")
let hiddenPageResults = HomeSettingsSearch.results(forQuery: "subscription", availability: noProvidersAvailability)
check(hiddenPageResults.isEmpty, "rows on hidden provider pages are not found")
check(HomeSettingsSearch.results(forQuery: "subscription", availability: fullAvailability).first?.page == .billing,
      "provider page rows are found when the page is provided")
check(HomeSettingsSearch.results(forQuery: "harness", availability: noProvidersAvailability).isEmpty,
      "developer rows stay hidden without the developer flag")
let reachWithoutProvider = HomeSettingsSearch.results(forQuery: "reach", availability: noProvidersAvailability)
check(reachWithoutProvider.isEmpty, "'What agents can reach' is not searchable without its provider")
let reachWithProvider = HomeSettingsSearch.results(forQuery: "reach", availability: fullAvailability)
check(reachWithProvider.first?.matchingRowTitles == [HomeSettingsRowTitle.whatAgentsCanReach], "'What agents can reach' is searchable with its provider")

// MARK: - Deep links

print("deep links")
func deepLinkTarget(_ urlString: String) -> HomeSettingsDeepLinkTarget? {
    HomeSettingsDeepLink.target(from: URL(string: urlString)!)
}
check(deepLinkTarget("deskbuddy://settings/voice") == HomeSettingsDeepLinkTarget(page: .voice, anchor: nil), "deskbuddy://settings/voice")
check(deepLinkTarget("deskbuddy://settings") == HomeSettingsDeepLinkTarget(page: nil, anchor: nil), "bare settings link opens without a page")
check(deepLinkTarget("deskbuddy://settings/") == HomeSettingsDeepLinkTarget(page: nil, anchor: nil), "trailing slash settings link")
check(deepLinkTarget("DESKBUDDY://Settings/Agents") == HomeSettingsDeepLinkTarget(page: .agents, anchor: nil), "scheme, host and page are case-insensitive")
check(deepLinkTarget("deskbuddy://settings/integrations/browser") == HomeSettingsDeepLinkTarget(page: .integrations, anchor: "browser"), "second segment is the anchor")
check(deepLinkTarget("deskbuddy://settings/integrations#customConnectors") == HomeSettingsDeepLinkTarget(page: .integrations, anchor: "customConnectors"), "fragment is the anchor")
check(deepLinkTarget("deskbuddy://settings/browser") == HomeSettingsDeepLinkTarget(page: .integrations, anchor: "browser"), "browser alias opens Integrations")
check(deepLinkTarget("deskbuddy://settings/customConnectors") == HomeSettingsDeepLinkTarget(page: .integrations, anchor: "customConnectors"), "customConnectors alias")
check(deepLinkTarget("deskbuddy:settings/dictation") == HomeSettingsDeepLinkTarget(page: .dictation, anchor: nil), "host-less form deskbuddy:settings/<page>")
check(deepLinkTarget("deskbuddy://settings/nonsense") == HomeSettingsDeepLinkTarget(page: nil, anchor: nil), "unknown page still opens settings")
check(deepLinkTarget("deskbuddy://auth-callback?code=1") == nil, "auth callback is not a settings link")
check(deepLinkTarget("https://settings/voice") == nil, "other schemes are not settings links")
check(HomeSettingsPage.allCases.allSatisfy { deepLinkTarget(HomeSettingsDeepLink.url(for: $0).absoluteString)?.page == $0 },
      "url(for:) round-trips every page")

// MARK: - Build footer

print("build footer")
check(HomeBuildInfo.footerLabel(shortVersion: "1.2", buildNumber: "34") == "Deskbuddy 1.2 (34)", "version and build")
check(HomeBuildInfo.footerLabel(shortVersion: "1.2", buildNumber: "1.2") == "Deskbuddy 1.2", "build equal to version is not repeated")
check(HomeBuildInfo.footerLabel(shortVersion: nil, buildNumber: nil) == "Deskbuddy dev", "missing info reads dev")
check(HomeBuildInfo.footerLabel(infoDictionary: ["CFBundleShortVersionString": "2.0", "CFBundleVersion": "7"]) == "Deskbuddy 2.0 (7)", "reads the Info.plist keys")

// MARK: - Settings keys

print("settings keys")
check(DeskbuddySettingsKeys.homeOwnedKeys.allSatisfy { $0.hasPrefix("deskbuddy.") }, "every new key uses the deskbuddy. prefix")
check(Set(DeskbuddySettingsKeys.allKeys).count == DeskbuddySettingsKeys.allKeys.count, "no key is listed twice")
check(Set(DeskbuddySettingsKeys.keysClearedByResetAllSettings).isSubset(of: Set(DeskbuddySettingsKeys.allKeys)), "reset only clears registered keys")
let protectedStateKeys: Set<String> = [
    DeskbuddySettingsKeys.agentJobs, DeskbuddySettingsKeys.routines, DeskbuddySettingsKeys.dictationPersonalDictionary,
    DeskbuddySettingsKeys.hasCompletedOnboarding, DeskbuddySettingsKeys.onboardingCompletedAt,
    DeskbuddySettingsKeys.developerSettingsVisible, DeskbuddySettingsKeys.memoryEnabled,
]
check(protectedStateKeys.isDisjoint(with: Set(DeskbuddySettingsKeys.keysClearedByResetAllSettings)), "reset leaves user data and the developer flag alone")
check(DeskbuddySettingsKeys.dictationLanguageCode == "dictationLanguageCode"
      && DeskbuddySettingsKeys.agentHarnessModel == "agentHarnessModel"
      && DeskbuddySettingsKeys.takeoverModel == "takeoverModel"
      && DeskbuddySettingsKeys.dictationShortcut == DictationShortcut.userDefaultsKey,
      "existing key names are unchanged")
check(Set(DeskbuddySettingsKeys.registeredDefaultValues().keys).isSubset(of: Set(DeskbuddySettingsKeys.homeOwnedKeys)), "defaults only cover new keys")

let keysSuiteName = "deskbuddy.home.logic-tests.\(ProcessInfo.processInfo.processIdentifier)"
let keysTestDefaults = UserDefaults(suiteName: keysSuiteName)!
keysTestDefaults.removePersistentDomain(forName: keysSuiteName)
check(keysTestDefaults.bool(forKey: DeskbuddySettingsKeys.agentVoiceAnnouncements) == false, "before registration a missing bool reads false")
DeskbuddySettingsKeys.registerDefaults(in: keysTestDefaults)
check(keysTestDefaults.bool(forKey: DeskbuddySettingsKeys.agentVoiceAnnouncements), "registered: voice announcements default on")
check(keysTestDefaults.bool(forKey: DeskbuddySettingsKeys.agentCursorTextAnnouncements), "registered: cursor text announcements default on")
check(keysTestDefaults.bool(forKey: DeskbuddySettingsKeys.analyticsEnabled), "registered: analytics default on")
check(!keysTestDefaults.bool(forKey: DeskbuddySettingsKeys.proactiveSuggestionsEnabled), "registered: proactive suggestions default off")
check(!keysTestDefaults.bool(forKey: DeskbuddySettingsKeys.showInScreenRecordings), "registered: screen recordings default off")
check(keysTestDefaults.double(forKey: DeskbuddySettingsKeys.voiceSpeed) == 1.0, "registered: voice speed default 1.0")
keysTestDefaults.set(false, forKey: DeskbuddySettingsKeys.agentVoiceAnnouncements)
check(!keysTestDefaults.bool(forKey: DeskbuddySettingsKeys.agentVoiceAnnouncements), "an explicit value beats the registered default")

// MARK: - Voice speed

print("voice speed")
check(DeskbuddyVoiceSpeed.speedStops.contains(DeskbuddyVoiceSpeed.defaultSpeed), "default speed is one of the stops")
check(DeskbuddyVoiceSpeed.speedStops.allSatisfy { DeskbuddyVoiceSpeed.allowedRange.contains($0) }, "every stop is in range")
check(DeskbuddyVoiceSpeed.clampedSpeed(3) == 1.5 && DeskbuddyVoiceSpeed.clampedSpeed(0.1) == 0.5, "speed clamps to 0.5…1.5")
check(DeskbuddyVoiceSpeed.clampedSpeed(.nan) == 1.0, "NaN speed falls back to 1")
let speedSuiteName = keysSuiteName + ".speed"
let speedTestDefaults = UserDefaults(suiteName: speedSuiteName)!
speedTestDefaults.removePersistentDomain(forName: speedSuiteName)
check(DeskbuddyVoiceSpeed.storedSpeed(in: speedTestDefaults) == 1.0, "missing stored speed reads 1")
speedTestDefaults.set(1.25, forKey: DeskbuddySettingsKeys.voiceSpeed)
check(DeskbuddyVoiceSpeed.storedSpeed(in: speedTestDefaults) == 1.25, "stored speed is read back")
speedTestDefaults.set(9.0, forKey: DeskbuddySettingsKeys.voiceSpeed)
check(DeskbuddyVoiceSpeed.storedSpeed(in: speedTestDefaults) == 1.5, "out-of-range stored speed is clamped")
speedTestDefaults.set(0.0, forKey: DeskbuddySettingsKeys.voiceSpeed)
check(DeskbuddyVoiceSpeed.storedSpeed(in: speedTestDefaults) == 1.0, "a stored 0 reads as the default")
check(DeskbuddyVoiceSpeed.label(forSpeed: 1.0) == "1×" && DeskbuddyVoiceSpeed.label(forSpeed: 0.75) == "0.75×" && DeskbuddyVoiceSpeed.label(forSpeed: 1.5) == "1.5×",
      "speed labels")
speedTestDefaults.removePersistentDomain(forName: speedSuiteName)

// MARK: - Cursor colour

print("cursor colour")
check(DeskbuddyCursorColorPalette.normalizedHex("#3380ff") == "#3380FF", "lower-case hex is upper-cased")
check(DeskbuddyCursorColorPalette.normalizedHex("3380FF") == "#3380FF", "hex without # is accepted")
check(DeskbuddyCursorColorPalette.normalizedHex(" #abc ") == "#AABBCC", "3-digit hex expands")
check(DeskbuddyCursorColorPalette.normalizedHex("#12345") == nil && DeskbuddyCursorColorPalette.normalizedHex("#GGGGGG") == nil
      && DeskbuddyCursorColorPalette.normalizedHex("") == nil, "malformed hex is rejected")
if let blueComponents = DeskbuddyCursorColorPalette.rgbComponents(ofHex: "#3380FF") {
    check(abs(blueComponents.red - 0.2) < 0.001 && abs(blueComponents.green - 128.0 / 255) < 0.001 && blueComponents.blue == 1,
          "rgb components of the default blue")
} else {
    check(false, "rgb components of the default blue")
}
check(DeskbuddyCursorColorPalette.choices.first?.hex == DeskbuddyCursorColorPalette.defaultHex, "palette starts with the default")
check(DeskbuddyCursorColorPalette.choices.allSatisfy { DeskbuddyCursorColorPalette.normalizedHex($0.hex) == $0.hex }, "palette hexes are normalized")
check(Set(DeskbuddyCursorColorPalette.choices.map(\.hex)).count == DeskbuddyCursorColorPalette.choices.count, "palette has no duplicates")
let colorSuiteName = keysSuiteName + ".color"
let colorTestDefaults = UserDefaults(suiteName: colorSuiteName)!
colorTestDefaults.removePersistentDomain(forName: colorSuiteName)
check(DeskbuddyCursorColorPalette.storedHex(in: colorTestDefaults) == "#3380FF", "missing colour reads the default")
colorTestDefaults.set("not a colour", forKey: DeskbuddySettingsKeys.cursorColorHex)
check(DeskbuddyCursorColorPalette.storedHex(in: colorTestDefaults) == "#3380FF", "malformed stored colour reads the default")
colorTestDefaults.set("#e84d9e", forKey: DeskbuddySettingsKeys.cursorColorHex)
check(DeskbuddyCursorColorPalette.storedHex(in: colorTestDefaults) == "#E84D9E", "stored colour is normalized")
check(DeskbuddyCursorColorPalette.choiceName(forHex: "#e84d9e") != nil && DeskbuddyCursorColorPalette.choiceName(forHex: "#010203") == nil, "choice names")
colorTestDefaults.removePersistentDomain(forName: colorSuiteName)

// MARK: - Languages

print("languages")
check(DeskbuddyAppLanguages.supportedLanguageCodes.count == 19, "English plus 18 translations")
check(DeskbuddyAppLanguages.appleLanguagesOverride(forChosenCode: DeskbuddyAppLanguages.automaticCode) == nil, "automatic removes the override")
check(DeskbuddyAppLanguages.appleLanguagesOverride(forChosenCode: "fr") == ["fr"], "a supported code becomes the override")
check(DeskbuddyAppLanguages.appleLanguagesOverride(forChosenCode: "xx") == nil, "an unsupported code is ignored")
check(DeskbuddyAppLanguages.nativeDisplayName(forLanguageCode: "fr") == "Français", "native name of French")
check(DeskbuddyAppLanguages.displayName(forLanguageCode: "de", inLocale: Locale(identifier: "en_US")) == "German", "English name of German")
check(!DeskbuddyDictationLanguages.languageCodes.contains(DeskbuddyDictationLanguages.automaticCode), "auto is a separate row, not a list entry")
check(DeskbuddyDictationLanguages.filteredLanguageCodes(matchingFilterText: "").count == DeskbuddyDictationLanguages.languageCodes.count, "empty filter lists all")
check(DeskbuddyDictationLanguages.filteredLanguageCodes(matchingFilterText: "german", displayLocale: Locale(identifier: "en_US")) == ["de"], "filter by English name")
check(DeskbuddyDictationLanguages.filteredLanguageCodes(matchingFilterText: "españ", displayLocale: Locale(identifier: "en_US")) == ["es"], "filter by native name")

// MARK: - Agent models and folder

print("agents")
check(DeskbuddyAgentModels.effectiveModel(storedValue: nil, defaultModel: "claude-sonnet-5-5") == "claude-sonnet-5-5", "nil model means default")
check(DeskbuddyAgentModels.effectiveModel(storedValue: "   ", defaultModel: "claude-sonnet-5-5") == "claude-sonnet-5-5", "blank model means default")
check(DeskbuddyAgentModels.effectiveModel(storedValue: " gpt-x ", defaultModel: "claude-sonnet-5-5") == "gpt-x", "custom model is trimmed")
check(DeskbuddyAgentModels.backgroundJobModelChoices.first?.modelIdentifier == DeskbuddyAgentModels.defaultBackgroundJobModel, "job model default listed first")
check(DeskbuddyAgentModels.screenTakeoverModelChoices.first?.modelIdentifier == DeskbuddyAgentModels.defaultScreenTakeoverModel, "takeover model default listed first")

let temporaryAgentFolderURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("deskbuddy-home-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
try? FileManager.default.createDirectory(at: temporaryAgentFolderURL, withIntermediateDirectories: true)
let temporaryFileURL = temporaryAgentFolderURL.appendingPathComponent("not-a-folder.txt")
FileManager.default.createFile(atPath: temporaryFileURL.path, contents: Data("x".utf8))
let defaultProjectsURL = URL(fileURLWithPath: "/tmp/default-projects", isDirectory: true)
check(DeskbuddyAgentWorkingDirectory.resolvedDirectoryURL(customPath: nil, defaultDirectoryURL: defaultProjectsURL) == defaultProjectsURL, "no custom folder → default")
check(DeskbuddyAgentWorkingDirectory.resolvedDirectoryURL(customPath: temporaryAgentFolderURL.path, defaultDirectoryURL: defaultProjectsURL).path
      == temporaryAgentFolderURL.standardizedFileURL.path, "existing custom folder is used")
check(DeskbuddyAgentWorkingDirectory.resolvedDirectoryURL(customPath: temporaryAgentFolderURL.path + "/missing", defaultDirectoryURL: defaultProjectsURL) == defaultProjectsURL,
      "missing custom folder falls back")
check(DeskbuddyAgentWorkingDirectory.resolvedDirectoryURL(customPath: temporaryFileURL.path, defaultDirectoryURL: defaultProjectsURL) == defaultProjectsURL,
      "a file instead of a folder falls back")
check(DeskbuddyAgentWorkingDirectory.resolvedDirectoryURL(customPath: "relative/folder", defaultDirectoryURL: defaultProjectsURL) == defaultProjectsURL,
      "a relative path falls back")
check(DeskbuddyAgentWorkingDirectory.validCustomDirectoryURL(customPath: "~") != nil, "tilde paths expand")
try? FileManager.default.removeItem(at: temporaryAgentFolderURL)
check(DeskbuddyAgentWorkingDirectory.abbreviatedDisplayPath("/Users/sam/Jobs", homeDirectoryPath: "/Users/sam") == "~/Jobs", "home paths abbreviate")
check(DeskbuddyAgentWorkingDirectory.abbreviatedDisplayPath("/Users/samuel/Jobs", homeDirectoryPath: "/Users/sam") == "/Users/samuel/Jobs", "a sibling home prefix is not abbreviated")
check(DeskbuddyAgentWorkingDirectory.abbreviatedDisplayPath("/Volumes/Work", homeDirectoryPath: "/Users/sam") == "/Volumes/Work", "paths outside home stay absolute")

// MARK: - Shortcut labels

print("shortcut labels")
check(HomeShortcutLabels.pushToTalkKeyCapGlyphs == ["⌃", "⌥"], "push-to-talk caps")
check(HomeShortcutLabels.keyCapGlyphs(forModifiers: [.shift, .function]) == ["fn", "⇧"], "shift + fn in menu order")
check(HomeShortcutLabels.keyCapGlyphs(forModifiers: [.command, .shift, .option, .control, .function]) == ["fn", "⌃", "⌥", "⇧", "⌘"], "all modifiers in menu order")
check(HomeShortcutLabels.dictationPresetMenuTitle(for: .shiftControl) == "⌃ ⇧", "plain preset title")
check(HomeShortcutLabels.dictationPresetMenuTitle(for: .controlOption).contains("replaces push-to-talk"), "push-to-talk preset warns")
check(HomeShortcutLabels.isPushToTalkReplacedByDictation(selectedDictationShortcut: .controlOption), "ctrl+option dictation replaces push-to-talk")
check(!HomeShortcutLabels.isPushToTalkReplacedByDictation(selectedDictationShortcut: .shiftFunction), "default dictation leaves push-to-talk alone")

// MARK: - Microphone devices

print("microphone")
check(MicrophoneTransportKind.fourCharacterCode("bltn") == 0x626C_746E, "four-character code packing")
check(MicrophoneTransportKind(transportTypeCode: 0x626C_746E) == .builtIn, "bltn → built-in")
check(MicrophoneTransportKind(transportTypeCode: MicrophoneTransportKind.fourCharacterCode("blea")) == .bluetooth, "blea → bluetooth")
check(MicrophoneTransportKind(transportTypeCode: 0) == .other, "unknown transport → other")

let builtInMicrophone = MicrophoneDeviceDescriptor(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", transportKind: .builtIn, inputChannelCount: 1, isSystemDefaultInput: true)
let headsetMicrophone = MicrophoneDeviceDescriptor(uid: "AA-BB-CC:input", name: "AirPods", transportKind: .bluetooth, inputChannelCount: 1, isSystemDefaultInput: false)
let usbMicrophoneB = MicrophoneDeviceDescriptor(uid: "usb-b", name: "Yeti", transportKind: .usb, inputChannelCount: 2, isSystemDefaultInput: false)
let usbMicrophoneA = MicrophoneDeviceDescriptor(uid: "usb-a", name: "Shure MV7", transportKind: .usb, inputChannelCount: 1, isSystemDefaultInput: false)
let speakersOnly = MicrophoneDeviceDescriptor(uid: "speakers", name: "MacBook Pro Speakers", transportKind: .builtIn, inputChannelCount: 0, isSystemDefaultInput: false)
let systemAggregate = MicrophoneDeviceDescriptor(uid: "CADefaultDeviceAggregate-1234-5", name: "CADefaultDeviceAggregate", transportKind: .aggregate, inputChannelCount: 2, isSystemDefaultInput: false)
let virtualMicrophone = MicrophoneDeviceDescriptor(uid: "virtual", name: "BlackHole", transportKind: .virtual, inputChannelCount: 2, isSystemDefaultInput: false)
let selectableDevices = MicrophoneDeviceCatalog.selectableInputDevices(from: [headsetMicrophone, virtualMicrophone, speakersOnly, usbMicrophoneB, systemAggregate, builtInMicrophone, usbMicrophoneA])
check(selectableDevices.map(\.uid) == ["BuiltInMicrophoneDevice", "usb-a", "usb-b", "AA-BB-CC:input", "virtual"],
      "inputs only, no system aggregate, built-in → USB (by name) → Bluetooth → virtual")
check(MicrophoneDeviceCatalog.resolveSelection(savedDeviceUID: nil, availableDevices: selectableDevices) == .systemDefault, "nothing saved → system default")
check(MicrophoneDeviceCatalog.resolveSelection(savedDeviceUID: "  ", availableDevices: selectableDevices) == .systemDefault, "blank saved → system default")
check(MicrophoneDeviceCatalog.resolveSelection(savedDeviceUID: "usb-a", availableDevices: selectableDevices) == .device(usbMicrophoneA), "connected saved device resolves")
check(MicrophoneDeviceCatalog.resolveSelection(savedDeviceUID: "gone", availableDevices: selectableDevices) == .unavailable(savedDeviceUID: "gone"), "unplugged saved device is unavailable")
check(MicrophoneDeviceCatalog.captureDeviceUID(savedDeviceUID: "gone", availableDevices: selectableDevices) == nil, "unplugged device captures from the default")
check(MicrophoneDeviceCatalog.captureDeviceUID(savedDeviceUID: "usb-b", availableDevices: selectableDevices) == "usb-b", "connected device is captured from")

let silentSamples: [Float] = Array(repeating: 0, count: 256)
let fullScaleSamples: [Float] = (0..<256).map { $0 % 2 == 0 ? 1 : -1 }
let quietSamples: [Float] = Array(repeating: 0.0001, count: 256)
silentSamples.withUnsafeBufferPointer { check(MicrophoneLevelMath.rootMeanSquare(of: $0) == 0, "RMS of silence is 0") }
fullScaleSamples.withUnsafeBufferPointer { check(abs(MicrophoneLevelMath.rootMeanSquare(of: $0) - 1) < 0.0001, "RMS of full-scale square wave is 1") }
[Float]().withUnsafeBufferPointer { check(MicrophoneLevelMath.rootMeanSquare(of: $0) == 0, "RMS of no samples is 0") }
check(MicrophoneLevelMath.normalizedLevel(rootMeanSquare: 1) == 1, "full scale → level 1")
check(MicrophoneLevelMath.normalizedLevel(rootMeanSquare: 0) == 0, "silence → level 0")
quietSamples.withUnsafeBufferPointer { check(MicrophoneLevelMath.normalizedLevel(rootMeanSquare: MicrophoneLevelMath.rootMeanSquare(of: $0)) == 0, "-80 dB is below the floor") }
let speechLevel = MicrophoneLevelMath.normalizedLevel(rootMeanSquare: 0.05)
check(speechLevel > 0.4 && speechLevel < 0.6, "-26 dB speech sits mid-meter (\(speechLevel))")
check(MicrophoneLevelMath.normalizedLevel(rootMeanSquare: .nan) == 0, "NaN RMS → 0")
let attackStep = MicrophoneLevelMath.smoothedLevel(previousLevel: 0, newLevel: 1) - 0
let releaseStep = 1 - MicrophoneLevelMath.smoothedLevel(previousLevel: 1, newLevel: 0)
check(attackStep > releaseStep && releaseStep > 0, "attack is faster than release")
check(MicrophoneLevelMath.litBarCount(forLevel: 0.5, totalBarCount: 10) == 5 && MicrophoneLevelMath.litBarCount(forLevel: 2, totalBarCount: 10) == 10
      && MicrophoneLevelMath.litBarCount(forLevel: -1, totalBarCount: 10) == 0, "lit bar counts clamp")

keysTestDefaults.removePersistentDomain(forName: keysSuiteName)

// MARK: - Summary

let totalCheckCount = passedCheckCount + failedCheckNames.count
print("\nhome logic tests: \(passedCheckCount)/\(totalCheckCount) passed")
if !failedCheckNames.isEmpty {
    print("failed: \(failedCheckNames.joined(separator: "; "))")
    exit(1)
}
