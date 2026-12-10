# HeyClicky 1.1.7: Settings, Audio, LLM and Permissions spec (clean-room reference)

Scope: static RE of `HeyClicky.app/Contents` (arm64 slice `main_arm64`). The app was not run.
Method: `strings -n4` (line refs `L<n>` = `hc_work/main_strings.txt`), `xcrun swift-demangle` on surviving `$s9HeyClicky…` names, ARM64 adrp/add xref scripts (`spec/a/tools/*.py`, `spec/a/audio_*.py`), `en.lproj/Localizable.strings` (`k:` keys), bundled JSON/JS resources, and the harness JS (`H<n>` = `hc_work/harness/harness.pretty.js`).
Tags: **[O]** observed (pointer given) · **[D]** derived · **[I]** inferred.
Clean-room note: vendor prompts and copy are described, not reproduced. Key names, model ids and endpoint paths are short identifiers and are quoted as-is.
Caveats:
- No app-level `registerDefaults:` exists, so most defaults are [I].
- Swift small strings (15 bytes or fewer) are inlined in code, so a few keys (for example "Show in screen recordings") aren't recoverable from strings.
- About a dozen settings strings are Windows-build copy that shares the same keys.

## 1. Settings inventory

Legend: **[O]** observed. `L<n>` is a line in `main_strings.txt`, and `k:` is an `en.lproj/Localizable.strings` key. **[D]** derived. **[I]** inferred.
"Key" means the UserDefaults key unless the row says otherwise. Defaults: no app-level `registerDefaults:` was found. The only call registers `NSInitialToolTipDelay` (at 0x102fd3a84). Defaults are inline `@AppStorage(wrappedValue:)` or `object(forKey:) ?? x` values, so most default cells are [I]. They come from the copy and code shape, not from a decoded immediate.

### 1.0 Shell

| Item | Detail | Tag |
|---|---|---|
| Host | `HomeSpaceSettingsPage` inside the Home window (`HeyClickyWindow`; deep link `heyclicky:settings`, L17461). It has a sidebar (`HomeSpaceSettingsSidebarRow`, `SidebarGroup`), a content pane, a search field (`HomeSpaceSettingsSearchField`, `HomeSpaceSettingsSearchQueryKey`) and a build-info footer (`CFBundleShortVersionString`, L9305). | [O] set_syms |
| Page enum order | `account, billing, general, language, referral, voice, microphone, dictation, shortcuts, cursor, agents, routines, integrations, developer` (L144404-144417). Integrations also has `browser` and `customConnectors` sub-anchors (L142437-8, L153356). | [O] |
| Sidebar grouping | "Personal" (L9225); `HEYCLICKY` / `INTERNAL` group headers (L9313-9314). Developer sits under INTERNAL and is gated by `ClickyDeveloperPreviewAccess` (L4466). | [O] strings · [D] gating |
| Row primitives | `HomeSpaceSettingsGroup`, `…Row`, `…ToggleRow`, `…ActionRow`, `…ChipPicker` + `…Chip`, `…PillButton`, `…QuietLinkButton`, `…BrandLinkRow`, `…RowDivider`. Toggles render as `ClickyGelSwitch`. | [O] |
| Search | Rows carry search ids. Seen ids: `agent_folder, uses_custom_folder, agent_voice_announcements, agent_cursor_text_announcements, auto_approve_extra_usage, always_approve_file_uploads, suggest_agent_tasks, dock_cursor, cursor_color, voice_speed, screen_drawing_voice_captions, replay_welcome_tour, show_in_dock, show_in_screen_recordings, suggest_next_steps, microphone, dictation_dictionary, dictation_language, voice_shortcut, text_shortcut, dictation_shortcut, hands_free_shortcut, reset_defaults, files-and-folders` (L9286-9302, L7729-7733, L9168). Developer search text is persisted in `clicky.developerSettings.searchQuery` (L9232). | [O] |
| Notch entry | `NotchSettingsTab` (`HeyClicky/NotchSettingsTab.swift`, L17458) logs `settings_<x>` / `opened_<x>` events. It is a launcher that deep-links into the Home window (`expand_to_window`). | [O] strings · [I] role |
| Cross-platform copy | Several strings are Windows-only and reuse the same keys: `settings.showInTaskbar`, `settings.windowsPrivacySettingsHeyclickys`, `settings.heyclickysVoiceAndSounds` ("System Default follows Windows"), `settings.theDefaultIsIn` (OneDrive). They aren't rendered on macOS. | [O] k: · [D] |

### 1.1 General (`HomeSpaceGeneralSettingsContent`: `generalGroups`, `communityRow(title:assetName:action:)`)

| Group / row | Label (k:) | Control | Key | Default | Effect | Tag |
|---|---|---|---|---|---|---|
| Behavior | `settings.behavior` "Behavior" / `settings.howHeyclickyBehavesOn` | group | — | — | — | [O] |
| Show in Dock | `settings.showInDock`; caption `settings.turnOffToKeep` ("…notch only") | toggle | `isClickyDockIconEnabled` (L23275) | on [I] (the caption implies on) | Switches activation policy between Dock app and accessory (`dock_icon_enabled/disabled`, L20755-6). When off, reopening shows the panel (`dock_reopen_panel_shown`). | [O] key · [I] default |
| Show in screen recordings | `settings.showInScreenRecordings`; `settings.letScreenSharingAnd` | toggle | ivar `_isShowInScreenRecordingsEnabled` (L151343). The key string isn't recovered; it's probably a short inline Swift string. | off [I] | Sets HeyClicky windows' `sharingType` so recorders can capture them. When on, it disables "Screenshot compatibility mode", which hides overlays when the system screenshot UI appears (L23340-23345). | [O] ivar, log · [I] key |
| Suggest next steps | `settings.suggestNextSteps`; `settings.afterAnAnswerShowAFew` | toggle (inverted) | `clicky.answerPills.pausedByUser.v1` (L17637, `boolForKey:`) | on (paused = false) [D] (`boolForKey` defaults to false) | Shows next-question pills under the Clear button after an answer. Related state: `clicky.answerPills.{rest,snoozedUntil,resumedAfterPause}.v1`. | [O] |
| Updates | `settings.updates`, `settings.checkForUpdates`, `settings.youreUpToDate`, `settings.versionIsAvailableTo`, `settings.updateReadyToInstall` | action row (Sparkle) | `pendingUpdateInstall.{fromVersion,toVersion,timestamp}` (L23298-23300), `ClickySkipsUpdatedNotice` (L23303) | — | Manual Sparkle check, then Install & Relaunch. After an update it shows "What's new" unless skipped. | [O] |
| What's new | `settings.whatsNew` | link | — | — | Opens release notes | [O] |
| Welcome tour | `settings.welcomeTour` / `settings.replayTheWelcomeTour` | action | `clicky.onboarding.tutorialCompletedAt.v1` | — | Re-runs the onboarding tutorial (search id `replay_welcome_tour`) | [O] |
| Community | `settings.community`; rows `settings.whatsappCommunity`, `settings.reddit` | brand link rows | — | — | Opens external links (`whatsapp-logo`, `reddit-logo`, L9296-9298) | [O] |
| Support | `settings.support`, `settings.reportABug` | action | — | — | Builds a diagnostics bundle (`ClickyDiagnosticsReport`: settings, permissions, audio devices and a `log show` capture), POSTs `/report-error`, and opens an email draft (`ClickyFeedbackEmail`) | [O] L22095-22200 |

### 1.2 Voice (`HomeSpaceVoiceSettingsContent`: `voiceSection(label:caption:options:)`, `HomeSpaceVoiceTile`)

| Row | Label | Control | Key | Default | Effect | Tag |
|---|---|---|---|---|---|---|
| Header | `settings.voice` / `settings.howHeyclickySpeaksChanges` | — | — | — | Changes apply from the next spoken reply | [O] |
| Voice section A | `settings.goodAtEnglish` | tile grid with preview | `selectedRealtimeVoiceID` (L22156), `clicky.voice.pickedByUser.v1` (L10720) | `marin` [I] | OpenAI realtime voices: marin, cedar, alloy, ash, ballad, coral, echo, sage, shimmer, verse. Each has a trait line and a preview clip `realtime-voice-preview-<id>` (L27565-27600). | [O] |
| Voice section B | `settings.expressiveWithANative` | tile grid | same key, value `gemini:<Name>` | — | 30 Gemini voices (`gemini:Zephyr … gemini:Sadaltager`, L27530-27558), spoken via Gemini TTS (see §3). Previews are fetched from `/agent/realtime/voice-preview` and cached in `Clicky/VoicePreviews/*.wav` (L28380-28385). | [O] |
| More voices | `settings.moreVoices` / `settings.voices` | disclosure | — | — | Expands the grid (`VoiceDiscoveryMap`, `VoiceOrbitPicker`, etc. are alternative pickers, also used in onboarding) | [O] types |
| Speech speed | `settings.speechSpeed` | `VoiceStepSliderPicker` with 5 stops | `selectedRealtimeSpeechSpeed` (L27563; ivar `_selectedRealtimeSpeechSpeedMultiplier`) | 1x [D] (the only stop with no literal string; the others are `0.5x 0.75x 1.25x 1.5x`, L27559-27562) | Sent as `speed` in the session mint; a mid-session change uses `session.update` (search id `voice_speed`) | [O] |
| Captions | `settings.captions` / `settings.captionsWhileHeyclickyTalks`; `settings.showWhatHeyclickySays` | toggle | `ClickyScreenDrawingVoiceCaptions` (L19567; ivar `_voiceCaptionsEnabled`) | on [I] | Word-by-word subtitles at the bottom of the screen while it talks. Siblings: `ClickyScreenDrawingSubtitles`, `ClickyScreenDrawingPenSounds` (no UI found) | [O] |
| (Voice language lives on the Language page) | | | | | | |

### 1.3 Microphone (`HomeSpaceMicrophoneSettingsContent`, `HomeSpaceMicrophoneDeviceRow`, `HomeSpaceMicrophoneLevelBars`)

| Row | Label | Control | Key | Default | Effect | Tag |
|---|---|---|---|---|---|---|
| Input device | `settings.inputDevice` / `settings.whichMicrophoneHeyclickyListens` | device list (radio rows) | `selectedMicrophoneCaptureDeviceID` (L22376), with sentinels `__clicky_microphone_system_default__` and `__clicky_microphone_automatic__` (L22378-9). The change is broadcast as `clickyMicrophoneSelectionDidChange`. | automatic [I] | Selects the AVCaptureDevice used by every capture path (see §2) | [O] |
| Test microphone | `settings.testMicrophone`, `settings.speakNormallyTheBars`, `voice.tapToTestSelected` | button + level bars | — | — | `ClickyMicrophoneTestController` runs a test AVCaptureSession and shows the level | [O] |
| Output device | `settings.outputDevice`, `settings.playATestSound`, `settings.playsAChimeThrough`, `settings.unavailableOutput` | picker + test | — | system default | **macOS doesn't show a picker**: output follows the system default (§2). The test-chime row may still show. | [O] k: · [D] |
| Trouble state | `voice.heyclickyCantHearYou`, `voice.isntSendingAudio`, `voice.switchedToYourMacs` | inline notice | — | — | Dead-mic detection and automatic fallback to the built-in mic | [O] |

### 1.4 Dictation (`HomeSpaceDictationSettingsContent`, `HomeSpaceDictationLanguagePicker`, `DictationConfigRowLabel`)

| Row | Label | Control | Key | Default | Effect | Tag |
|---|---|---|---|---|---|---|
| Dictation language | `settings.dictationLanguage`; option `settings.autoDetect` / `dictation.autoDetect` | searchable list (`settings.searchLanguages`) | `ClickyDictationLanguage` (L17568, ivar `_dictationLanguageCode`) + `ClickyDictationAutoDetect` (L17569, ivar `_dictationAutoDetectEnabled`) | auto-detect on [I] | Language hint sent to `/v2/dictation/*`. About 140 `dictation.<lang>` names. | [O] |
| Words / dictionary | `settings.languagesAndTheWords`, `settings.addAWord`, `settings.upTo50Words`, `settings.pressReturnToSave` | chip list + text field | `ClickyDictationCustomWords` (L17570, ivar `_customWords`) | seeded with "HeyClicky" and "Claude" (L17571-2) plus the account name (`clicky.dictation.{claudeSeeded,accountNameSeeded}.v1`, L25845-6) [D] | Spelling bias for transcription and cleanup, max 50 words. `DictationCorrectionLearner` learns more on its own [I]. | [O] |
| Shortcut rows | see §1.5 (`dictation_shortcut`, `hands_free_shortcut`) | — | — | — | — | [O] |
| Announcement | `dictation.introducingDictationInHeyclicky` (`DictationAnnouncementPanel` with shortcut + language sections) | one-time sheet | `clicky.dictationAnnouncement.{seen,existingUser,trackingInitialized}.v1` | — | First-run promo for dictation, with a shortcut chooser | [O] |

### 1.5 Shortcuts (`HomeSpaceShortcutsSettingsContent`, `ClickyHotkeyConfiguration`, `ClickyHotkeyRecorder`)

The Codable value is `{triggerKind: holdCombo|doubleTapModifier, keyCode, modifierMaskRawValue}`, with modifiers `function, option, control` plus command/shift (L7734-7742). Recording rule: `app.shortcutsUseOnlyAnd` (modifiers only: ⌃⌥⌘⇧ and fn). Conflict messages: `settings.isAlreadyUsedBy`, `settings.alreadyUsedByPick`, `dictation.thatMatchesOneOf`. [O]

| Slot | Label | Key | Default | Effect | Tag |
|---|---|---|---|---|---|
| Voice hold (PTT) | `settings.pushToTalk` / `settings.holdToTalkTo` | `clicky.hotkeys.voiceHold.v1` | hold ⌃⌥ (Control+Option) [O] (onboarding copy `onboarding.allOfThisLivesUpHere`, `home.textMeBelowWhenever`) | Push-to-talk to the companion | [O] |
| Text trigger | `settings.pressToTypeTo` | `clicky.hotkeys.textTrigger.v1` | double-tap ⌃ [O] (`onboarding.doubleTapCtrlAnd`, log "Double-tap of control → opening text input" L23353) | Opens the notch text chat | [O] |
| Dictation hold | `settings.holdAndSpeakRelease` | `clicky.hotkeys.dictationHold.v1` | one of the presets `ctrl + option`, `shift + control`, `shift + fn` (`dictation.*`). The exact default isn't decoded; probably ⇧+fn or ⇧⌃ [I] | Hold → dictate → paste at cursor | [O] presets · [I] default |
| Hands-free dictation | `settings.handsFreeDictation` / `settings.dictateWithoutHoldingA` | `clicky.hotkeys.handsFreeDictation.v1` | preset `… + space` variants (`dictation.ctrlOptionSpace`, `dictation.shiftControlSpace`) [I] | Press to start, press to stop | [O] |
| Reset | `settings.resetToDefaults` | — | — | Restores all four (`reset_defaults`) | [O] |
| Not configurable | Always-on voice: triple-tap Control (`voice.alwaysOnVoiceDisconnected`). Esc interrupts. | `isAlwaysOnVoiceModeEnabled` (L22200) | off | Toggles always-on realtime mode (needs headphones unless echo cancellation is active, §2) | [O] |

### 1.6 Cursor (`HomeSpaceCursorSettingsContent`, `HomeSpaceCursorColorSwatch`)

| Row | Label | Control | Key | Default | Effect | Tag |
|---|---|---|---|---|---|---|
| Color | `settings.color`, `settings.cursorSetsTheCursor` ("{name} cursor. Sets the cursor and app accent color") | swatch picker (`OverlayCursorColorChoice`) | `overlayCursorColorHex` (L10619; `stringForKey:` at 7 sites) | blue [I] (`BlueCursorView` is the base type) | Tints the overlay cursor and the app accent. Also used as the Chrome tab-group colour (`cursorColor`, L21401). Choice names aren't recovered. | [O] key · [I] palette |
| Hide floating cursor | `settings.hideFloatingCursor` / `settings.hidesTheCursorAnd` | toggle | `clicky.cursor.docked.v2` (L22151; v1 and `forceUndockMigration.v1` are legacy) | off [I] | Docks the cursor buddy so it stops following the pointer (search id `dock_cursor`) | [O] |
| (hidden) | — | — | `isClickyCursorEnabled` (L23325, `objectForKey`→ default true [D]), `isShakeToDetachEnabled` (L23339, `objectForKey` pattern → default true [D]) | — | Master overlay-cursor switch; shake-to-detach gesture | [O] keys · [D] defaults |

### 1.7 Language (`HomeSpaceLanguageSettingsContent`: `appLanguageList`, `voiceLanguageList`, `LanguageList`)

| Row | Label | Control | Key | Default | Effect | Tag |
|---|---|---|---|---|---|---|
| App language | `settings.languageForTheApp` / `settings.theLanguageHeyclickyShowsAnd` | searchable list | `clicky.appLanguage.chosenCode.v1` (L10712) + writes `AppleLanguages` / `AppleTextDirection` / `NSForceRightToLeftWritingDirection` | `automatic` (follow the system) [O] (`chosen/automatic/sameAsApp`, L10716-10718) | UI language from 18 `.lproj` folders; relaunch [I] | [O] |
| Voice language(s) | `settings.voiceLanguageYouSpeakIn`, `settings.pickUpToLanguages`, `settings.upToLanguagesTake`, `settings.noLanguagesMatch` | multi-select, capped at `maximumSelectedCount` | `selectedVoiceLanguageCodes` (L28350; legacy single `selectedVoiceLanguageCode` L28349), `clicky.voiceLanguage.followsApp.v1` (L10719) | follows the app language [O] (`sameAsApp`) | Injected into the companion prompt ("[Language] They picked … in Settings → Language"), L23278-23281. RTL guidance is added for RTL scripts. | [O] |

### 1.8 Agents (`HomeSpaceAgentsSettingsContent`, `HomeSpaceAgentPermissionRow`, `AgentPermissionInspector`)

| Group / row | Label | Control | Key | Default | Effect | Tag |
|---|---|---|---|---|---|---|
| Workspace | `settings.workspace` / `settings.whereAgentsWorkAnd` | group | — | — | — | [O] |
| Agent folder | `settings.agentFolder`, `settings.pickAFolderWhere`, `settings.chooseAgentFolder`, `settings.useFolder`, `settings.resetToDefaultFolder` | folder picker (NSOpenPanel) + reset | `userSelectedAgentWorkingDirectoryPath` (L23276; `stringForKey`, `setObject`, `removeObject`). Search ids `agent_folder` / `uses_custom_folder`. | default `~/Library/Application Support/Clicky/projects` [I]. The log says it falls back to home if that's unavailable (L23306). | Where Codex/H1 jobs spawn and write outputs | [O] |
| Autonomy | `settings.autonomy` | group | — | — | — | [O] |
| Auto-approve extra usage | `settings.autoApproveExtraUsage` / `settings.letLongTasksKeep` | toggle | `ClickyAgentAutoApproveExtraUsage` (L17573) | off [I] | Long jobs continue past the per-turn message budget without the "paused, needs a yes" prompt (`voice.isPausedBecauseIts`) | [O] |
| Always approve file uploads | `settings.alwaysApproveFileUploads` / `settings.letJobsAddFiles` | toggle | `ClickyAgentAlwaysApproveFileUploads` (L17574) | off [I] | Skips the per-turn upload consent for the browser `upload` tool. Keys, keychains and browser profiles stay blocked. | [O] |
| Announcements | `settings.announcements` / `settings.heyclickysVoiceTellsYou` | group | — | — | — | [O] |
| Speak when a job starts or finishes | `settings.speakWhenAJob` | toggle | `ClickyAgentVoiceAnnouncementsEnabled` (L17575) | on [I] | Voice announcement of agent launch and finish | [O] |
| Show updates beside the cursor | `settings.showUpdatesBesideThe` / `settings.aJobsReplyStreams` | toggle | `ClickyAgentCursorTextAnnouncementsEnabled` (L17576) | on [I] | Streams the job reply in a cursor bubble | [O] |
| Suggest agent tasks | `settings.suggestAgentTasks` / `settings.freshTaskSuggestionsEvery` | toggle | `ClickyProactiveAgentSuggestionsEnabled` (L17565) | on [I] | Proactive or morning suggestion sweep every 24 h, surfaced in the morning notch | [O] |
| Quiet hours note | `settings.heyclickyStaysQuietWhile` | static text | — | — | Explains the call, screen-share and DND suppression (`ClickyCallPresenceDetector`, `ClickyFocusModeDetector`) | [O] |
| What agents can reach | `settings.whatAgentsCanReach`, `settings.macosPermissionsHeyclickysAgents`, `settings.foldersAnAgentOpens`, `settings.appsYourAgentsCan`, `settings.notGranted`, `settings.nothingGrantedYet`, `settings.checkingPermissions` | permission rows (tap → System Settings) | none (live TCC probe) | — | Rows for Files & Folders (Desktop, Documents, Downloads), Pictures, Camera, Location, Contacts, Calendar, Reminders, and Automation targets. See §4. | [O] |

### 1.9 Routines (`HomeSpaceRoutinesSettingsContent`, `HomeSpaceRoutineSettingsRow`, `HomeSpaceRoutineVoiceHint`)

| Row | Label | Control | Data | Effect | Tag |
|---|---|---|---|---|---|
| Header | `settings.routines` / `settings.thingsHeyclickyDoesOn`, `settings.routinesRunOnThis` | — | — | Routines run locally while the Mac is awake and the app is open (`ClickyRoutineKeepAwake`, `…FullWakeObserver`, `…NetworkObserver`) | [O] |
| Empty-state voice hint | `settings.andTellHeyclickyWhat`, `settings.everyMorningAt9`, `settings.andTellHeyclickyTo` | text | — | Routines are created or edited by voice or chat, not by a form | [O] |
| Routine row | title, description (expandable), `settings.next`, `settings.running`/`runningNow`, `settings.ran` "Ran N×", `settings.lastRunFailed`, `settings.pausedAfterFailedRuns`, `settings.retrying` | row + pause/resume + delete-confirm (`settings.deleteItItsPast`) | server `/agent/cron/*` mirrored locally (`ClickyRoutines`, `clicky.starterAgents.routines.v1` L23647) | Pause (`settings.pauseThisRoutine`), resume (`settings.turnThisRoutineBack`), delete (`settings.deleteThisRoutine`) | [O] |

### 1.10 Integrations (`HomeSpaceIntegrationsSettingsContent`: `integrationGroups`, `integrationRows(_:group:)`)

| Area | Label | Control | Storage | Effect | Tag |
|---|---|---|---|---|---|
| Built-in apps | `settings.appsYourAgentsCan`, `common.availableIntegrations`, `settings.noIntegrationsAvailableYet`, `settings.noMoreIntegrationsTo` | rows with Connect / Disconnect | server (`/agent/integrations`, Composio) | OAuth in the browser (`settings.openingSignInIn`, `settings.checkingForYourNew`). Free plan limit: `integrations.freeConnectsApps*`. | [O] |
| Multiple accounts | `settings.addAnotherAccount`, `settings.connectAnotherAccountLike`, `settings.accountsIsTheMost` (`maximumActiveAccountsPerApp`), `settings.labelYourAccountsSo`, `settings.labelLikeWork`, `settings.renameThisLabel` | per-account label editor | server | The label goes into the agent prompt to choose an account | [O] |
| Expired | `settings.signInExpired`, `settings.signInToThis`, `settings.removeThisExpiredAccount`, `settings.dismissReconnectFor` | inline actions | — | Reconnect flow | [O] |
| Obsidian | "Settings → Integrations → Obsidian" (prompt text L23214) | folder picker | `ClickyObsidianVaultPath` (L22157) | Exposed to agents as `$OBSIDIAN_VAULT_PATH` | [O] |
| Spotify | `integrations.iCanPlaySongs`, `integrations.trySayingPlayGood` | connect row | server | Voice tool `/agent/realtime/spotify/search` | [O] |
| Browser connection | see 1.10a | | | | |
| Custom connectors | see 1.10b | | | | |
| Suggestion nudges | `integrations.neverAskAgainFor` | — | `clicky.integrationSuggestions.{neverAskToolkitSlugs,snoozedUntilByToolkit,lastPromptAtByToolkit,lastGlobalPromptAt,recentPromptTimestamps}.v1` | Rate-limits "connect X?" prompts | [O] |

#### 1.10a Browser connection (`HomeSpaceBrowserConnectionSettings`: `header`, `headerAction`, `statusBadge`, `rows`, `disconnectConfirmation`)

| Row | Label | Control | Key | Effect | Tag |
|---|---|---|---|---|---|
| Header + status | `chrome.letHeyclickyWorkIn`, `chrome.worksWithChromeEdge`; badge `chrome.chromeConnected` / `chrome.waiting` / `chrome.notSetUp` / `chrome.setupFailed` | header + Connect/Disconnect | `clicky.browserConnection.enabled.v1` (L21279), `…hasConnected.v1` | Installs the native-messaging host manifest and opens the Web Store listing (`ClickyChromeSetupFlow`; `ClickyChromeAutoInstall` flag) | [O] |
| Browser | `chrome.browser` | picker (Chromium family) | `clicky.browserConnection.lastBrowser.v1` (L21281) | Which browser the extension lives in | [O] |
| Profile | `chrome.profile` "Profile {index}", `chrome.theProfileHeyclickyWorks` | picker | `clicky.browserConnection.profile.v1` (L21284) | Which profile's extension instance the jobs drive | [O] |
| Upgrade nudge | `chrome.theresANewVersion`, `common.getNewExtension` | button | `clicky.browserConnection.oldCopyToRemove.v1` | Migrates from the old unpacked extension to the Web Store one | [O] |
| Disconnect | `chrome.heyclickyStopsUsingIt` | confirm | — | Disables the bridge | [O] |

#### 1.10b Custom connectors (`HomeSpaceCustomConnectorsSettings.swift`, `HomeSpaceCustomConnectorEditorCard`, `…Row`, `…TransportOption`)

| Field | Label | Control | Storage | Notes | Tag |
|---|---|---|---|---|---|
| Gate | `integrations.customConnectorsComeWith` (Pro and Max), `integrations.bringYourOwnConnectors` | upsell | plan | — | [O] |
| Name | `common.name` (`integrations.eGMetaAds`) | text | `clicky.customConnectors.v1` (L21955, JSON array) | Unique (`integrations.youAlreadyHaveA`) | [O] |
| Type / transport | `integrations.type`: `integrations.remoteUrl` (`remote`) or `integrations.commandOnThisMac` (`stdio`) | segmented | same | stdio servers get proxied by the harness (§3) | [O] L21920-21925 |
| Server URL | `integrations.serverUrl` (`integrations.eGHttpsMcp`) | text | same | https required; plain http warns (`integrations.thisServerUsesPlain`) | [O] |
| Command + arguments | `common.command`, `integrations.arguments` (shell-quoted) | text | same | Resolved against PATH, plus `~/.cargo/bin` and `~/.bun/bin` (`ClickyCustomConnectorCommandResolver`) | [O] |
| Authentication | `integrations.authentication`: `browserSignIn` (OAuth with discovery and dynamic client registration; `ClickyCustomConnectorOAuth*`), `apiKey` (bearer token), `noAuthentication` | chip picker | secrets in Keychain `clicky.customConnector.secrets.<id>`, falling back to UserDefaults `clicky.customConnector.secretsFallback.<id>` (L21953-4) | Loopback callback port (`integrations.portIsInUse`) | [O] |
| OAuth client ID | `integrations.oauthClientId` | text (Advanced) | secret store | Pre-registered client, for example a Meta App ID | [O] |
| Extra headers / env vars | `integrations.extraHeaders`, `integrations.environmentVariables` | multiline `K: V` / `K=V` | secret store; injected as `CLICKY_CONNECTOR_<n>_HEADER_*` / `_BEARER_TOKEN` env (L21927-21930) | Validated names (`integrations.keyIsNotA`, `integrations.isNotAValid`) | [O] |
| Capability description | derived from the tool list (`ClickyCustomConnectorCapabilityDeriver`) or typed | text | same | Given to agents to describe the connector | [O] |
| Verify | `integrations.checking` / `integrations.checkFailed` / `integrations.youreAllSetHeyclicky` | status | — | `ClickyCustomConnectorVerification` lists tools (`ClickyCustomConnectorToolCatalog`) | [O] |

### 1.11 Billing (`HomeSpaceBillingSettingsContent`, `ClickyBillingPageModel`, `BillingInvoiceRow`)

| Row | Label | Control | Data | Effect | Tag |
|---|---|---|---|---|---|
| Plan card | `settings.yourPlanPaymentMethod`, `settings.youreOnTheFree`, `settings.includedWithYourTeamPlan`, `settings.freeFromYourInvites` | card | `/me/plan`, cached `clicky.billing.lastKnownPlanSnapshot.v1.<user>` | Plans: Free, Mini, Pro, Max, Legacy, Team (`billing.*`) | [O] |
| Usage meter | `settings.voiceAndAgentsShare`, `settings.youveUsedAllOf`, `settings.youveUsedTodaysFree` | meter (`planUsageMeter`) | credits | Voice and agents share one allowance; dictation is unlimited | [O] |
| Change / cancel | `billing.changePlan`, `billing.cancelPlan`, `billing.comparePlans`; retention offer `billing.beforeYouSwitchTry` / `billing.halfPriceItIs` | buttons | `/billing/{checkout,portal,cancel,manage}` | Opens Stripe in the browser (`billing.billingOpensInYour`) | [O] |
| Free reset | `settings.resetForFreeLeft` | button | `/billing/credits/reset` | Uses referral-earned resets | [O] |
| Invoices | `billing.invoices`, `billing.downloadPdf` | list | server | — | [O] |
| Billing info | `billing.addYourNameAnd`, `billing.address`, `billing.city`, `billing.country2LettersLike` | form | server | — | [O] |
| Payment problem | `settings.theresAProblemWith`, `settings.updateYourPaymentMethod` | banner | — | Pauses processing | [O] |
| Plan change notice | `settings.yourPlanIsChanging` | banner | `clicky.credits.planChangeNoticeSeen.v1.<user>` | — | [O] |

### 1.12 Account (`HomeSpaceAccountSettingsContent`: `planGroup`, `planUsageMeter`, `planActionButtons`, `subscriptionLinks`, `accountActionsGroup`, `signedOutGroup`, `creditsPlanChangeNotice`)

| Row | Label | Control | Effect | Tag |
|---|---|---|---|---|
| Signed out | `settings.youreNotSignedIn`, `settings.signInToSync` | Sign-in button | Supabase OAuth (Google or email) to the `heyclicky://` callback | [O] |
| Plan summary | `settings.yourPlanUsageAnd`, `settings.checkingYourPlan`, `settings.couldntLoadYourPlan` | card + meter | Mirrors Billing | [O] |
| Team | `settings.viewYourTeam` | link | `https://team.heyclicky.com` (L9303) | [O] |
| Log out | `settings.logOut` | button | Clears the session | [O] |
| Delete account | `settings.deleteAccount`, `settings.permanentlyEraseYourAccount`; confirm `settings.typeDeleteInAll`; survey `account.tooExpensive/tooBuggy/notUsefulForMe/privacyConcerns/foundSomethingBetter` | destructive flow | `/me/account/delete`, then purges CodexHome and local data (L23336) | [O] |

### 1.13 Referral (page `referral`, `HomeSpaceReferralPage.swift`)

| Row | Label | Effect | Tag |
|---|---|---|---|
| Invite link | `referral.yourInviteLink`, `settings.yourInviteLinkAnd`, editable username | `/me/referral`, `/me/referral/code` | [O] |
| Friend code | `referral.yourFriendsReferralCode` | `/me/referral/claim` | [O] |
| Earnings estimator | sliders `referral.newReferralsPerMonth`; payout email (L9183) | local calculator | [O] |

### 1.14 Developer (`HomeSpaceDeveloperSettingsContent`: `agentHarnessGroup`, `oneBrainGroup`, `newAgentFeaturesGroup`; "Previews and debug tools.", L9312)

| Group / row | Label (literal, not localized) | Control | Key | Default | Effect | Tag |
|---|---|---|---|---|---|---|
| Search | "Search developer settings" | search | `clicky.developerSettings.searchQuery` | — | — | [O] L9236 |
| Chrome and HeyClicky drive | "Preview HeyClicky drive" | action | — | — | Plays the drive card, sounds, pill and glow without clicking | [O] L9233, L9274 |
| Agent harness → H1 model | "H1 model" | picker | `ClickyAgentHarnessModel` (L6661; ivar `_agentHarnessModelRawValue`) | server default effort; a job keeps its starting model | Allowed set listed in §3 | [O] L9272 |
| Agent harness (hidden flags) | — | — | `ClickyAgentHarnessDeviceHelperOff`, `ClickyAgentHarnessNoteToolsOff`, `ClickyAgentHarnessRunnerPath`, `ClickyAgentHarnessNodePath`, `ClickyAgentHarnessThreadMap.` | — | Runner overrides for local development | [O] L6661-6685 |
| One brain → model | "One brain model" | picker | `ClickyOneBrainModelKey` (L19571) | GPT-6.1 Sol medium [D, §3] | Selects the `/brain/turn` model | [O] L9253 |
| One brain reads apps | "One brain reads apps" | toggle | `ClickyOneBrainReadsApps` (L19572) | off [I] | Read-only Composio reads inside a voice turn (GPT-6.1 Sol only) | [O] L9254 |
| Keep screens in history | "Keep screens in history" | toggle | `ClickyOneBrainKeepsScreensInHistory` (L19573) | off [I] | Keeps per-turn screenshots in context (cached) | [O] |
| Always show pills | "Always show pills" | toggle | `clicky.answerPills.always.v1` (L17635) | off [I] | Forces next-step pills on every answer | [O] |
| Rest pills when ignored | "Rest pills when ignored" | toggle | `clicky.answerPills.restsWhenIgnored.v1` (L17636; `objectForKey` → non-false default [D]) | on [D] | Rest after 3 clears or 8 untapped rows: 1, 2, 4, then 7 days | [O] |
| Show one brain stats | "Show one brain stats" | toggle | `ClickyOneBrainStatsHUD` (L18281) | off | Token, cache and timing HUD, hidden from screenshots | [O] |
| Start a fresh session | "Start a fresh session" | action | ivar `__oneBrainFreshSessionStartedAt` | — | Drops the brain conversation; the note and memory are still written | [O] |
| New agent features → Skills in notch | "Skills in notch" | toggle | `ClickySkillPinnedNotchStateEnabled` (L17562) | off [I] | Pins active skill logos in the notch | [O] L9247 |
| Upcoming meetings | "Upcoming meetings" | toggle | `ClickyUpcomingMeetingsEnabled` (L17577) | off [I] | Meeting countdown notch from Google Calendar (`/me/calendar/upcoming`) | [O] L9250 |
| Moments | "Fetch suggestions now", "Reset suggestions", "Run welcome-website agent", "Run SpaceX report agent" | actions | `clicky.morningSuggestions.*`, `clicky.proactiveAgents.*` | — | Forces or clears the proactive sweep | [O] L9238-9245 |
| Previews | onboarding, paywall and notch previews | actions | — | — | `developer_onboarding_preview`, `developer_paywall_preview`, `developer-notch-preview` | [O] L20685-8, L24439 |
| Developer chat model / effort | (Codex thread menu) | picker | `clicky.developerChat.model.v1.<thread>`, `clicky.developerChat.effort.v1.<thread>` | §3 | Per-thread model override | [O] L23102-3 |

### 1.15 Keys with no settings row (hidden, debug, menu or notch toggles)

| Key | Seen | Meaning | Tag |
|---|---|---|---|
| `isAlwaysOnVoiceModeEnabled` | L22200 | Always-on mode (triple-tap ⌃) | [O] |
| `ClickyNotchSoundsEnabled` | L22150 | Notch UI sounds on/off (included in diagnostics) | [O] |
| notch "Read aloud" | `notch.readAloud`, event `read_aloud_on` L17444 | Typed-chat replies spoken aloud; key not recovered | [O]/[I] |
| `clicky.notch.chatSize.v1` | L17342 | Remembered notch chat size | [O] |
| `ClickyTransparentPanesEnabled`, `ClickyUseLegacyMenuBarPanel`, `ClickyNotchDefaultMigrationV1Done` | L22149-22152, L26658 | UI variants; the migration removes the legacy menu-bar flag | [O] |
| `ClickyLibraryModeEnabled`, `ClickyMorningPaperEnabled`, `ClickyStreamMode`, `ClickyShowAgentLabelsInActivityStrip`, `ClickyLiveNotesEnabled`, `ClickyLiveNotesStreamPatches`, `ClickyCatModeEnabled` | L17561-17579, L7392, L7896 | Feature flags (Cat mode is an easter-egg sprite skin) | [O] |
| `ClickyProactiveCapsLockDebugTriggerEnabled`, `clicky.morningSuggestions.debugCadence.v1`, `clicky.debug.agentTurnCosts.v1`, `ClickyAgentTurnCostFooter`, `ClickyAITracing` | L17563-4, L20545, L4028-30 | Debug | [O] |
| `ClickyUseProductionBackendInLocalDev`, `ClickyPreferHostedIntroVideos`, `ClickyForceHosted*VideoFailure` | L17580, L24649 | Development and backend switches | [O] |
| `agentDiffsDevelopmentPreviewEnabled`, `fullAgentActivityDebugEnabled`, `screenShareDemoModeEnabled`, `screenHighlightDrawingDevelopmentPreviewEnabled` | L22153-5, L23311 | Development previews | [O] |
| `ClickyActivePowerUpIDs`, `ClickyRecentlyUsedPowerUpIDs` | L22400-1 | Active skills ("power-ups"), synced to `/skills/*` | [O] |
| `clicky.notePaperColors.v1`, `ClickyNotePaperColors` | L10585, L2135 | Note card colour assignments | [O] |
| onboarding and permission state: `clicky.onboarding.completed.v2`, `clicky.preSignInIntro.dismissed.v2`, `clicky.permissionIntro.acknowledged.v2`, `persistedPermissionSnapshot.*` | L23284-23297 | See §4 | [O] |
| window state: `clicky.heyClickyWindow.{frame,sidebarShown,documentWidth}.v1` | L17462-6 | Home window geometry | [O] |
| job and agent persistence: `clicky.jobs.v1`, `clicky.roster.v1`, `clicky.codex.*ByThreadID.v1`, `clicky.starterAgents.*`, `clicky.approvedTaskQueue.v1.` | dotkeys | State, not settings | [O] |

## 2. Audio routing

Pointers: `L<n>` = line in `main_strings.txt`; `0x1…` = arm64 code address in `main_arm64` (found by scanning for `movz/movk` immediates and adrp+add string cross-references; scripts in `spec/a/audio_xref.py`, `spec/a/audio_sref.py`). [O] observed · [D] derived · [I] inferred.

### 2.1 Microphone capture: three capture stacks

| Component | API | Role / behaviour | Tag / pointer |
|---|---|---|---|
| `RealtimeMicrophoneCapture` ("legacy" pipeline) | **AVCaptureSession** + `AVCaptureAudioDataOutput` (`setAudioSettings:`), delegate via `SampleBufferDelegateProxy` (an NSObject trampoline so the Swift class isn't retained by AVFoundation) | Default mic path for the realtime voice companion. Queues `…RealtimeMicrophoneCapture.configuration` / `.sampleBufferDelivery`. Converts each buffer with an `AVAudioConverter` into PCM16 chunks (`pcm16Converter`, `accumulatedPCM16Bytes`, `pcm16ChunkHandler`). Liveness watchdog: if no audible chunk arrives for 2.5 s it rebuilds the AVCaptureSession ("rebuild ladder"). Once the ladder is exhausted it reports `legacy_capture_dead`. | [O] L27458–27500, L28079 ("no audible chunks for 2.5s … rebuilding AVCaptureSession"), L153540–153560 ivars; `So16AVCaptureSessionC`, `So24AVCaptureAudioDataOutputC` L110286 |
| `RealtimeDuplexAudioEngine` + `DuplexMicrophoneCaptureProcessor` ("duplex AEC" pipeline) | **AVAudioEngine** with `inputNode.setVoiceProcessingEnabled(true)` (Apple voice-processing I/O = AEC, noise suppression, AGC). Capture and playback (`playerNode`) run on the **same** engine so echo cancellation has the reference signal. | Opportunistic upgrade. It is started as a *probe* while the legacy capture is paused ("sequential AEC bring-up"). The probe is checked for deafness (all zeros, or no chunks), then **PROMOTED** only when the session is idle. It is retired back to legacy on silence or route change. Upgrade attempts per session are budgeted. Verdicts are cached per audio-topology fingerprint (`RealtimeDuplexAECTopologyVerdicts`: `promoted` / `zombie`), so a known-bad topology skips the probe. | [O] L27408–27458, L27895–27920, L28075; `setVoiceProcessingEnabled:error:` L164241; error enum `voiceProcessingEnableFailed / inputFormatInvalid / engineStartFailed / bringUpAbandoned` L153524 |
| Duplex mic pinning (`InputDevicePinPolicy`) | Sets `kAudioOutputUnitProperty_CurrentDevice` on the input AudioUnit (`element1`) | `systemDefaultOnly` follows the default input. `configured` translates the selected device UID to an AudioDeviceID and pins it. On failure it falls back to the default input. | [O] L27425–27445 ("duplex mic pin(…)", "could not translate UID", "input audioUnit unavailable"), L153519 |
| `BuddyMicrophoneCaptureInput` | AVCaptureSession (queues `…BuddyMicrophoneCaptureInput.sampleBufferDelivery/.configuration`) + AVAudioConverter | Feeds `BuddyDictationManager` → `BuddyTranscriptionProvider` (Apple Speech). This is the older "learning buddy" push-to-talk/dictation path. Logs the selected device's uniqueID and transportType. | [O] L20447–20470 |
| `ClickyMicrophoneTestController` | AVCaptureSession (`com.clicky.microphone-settings-test.capture` / `.samples`) | Settings → Microphone "Test microphone" level bars (`HomeSpaceMicrophoneLevelBars`, `ClickyAudioLevelModel`) | [O] L22382–22383 |
| `TutorialMicLevelMonitor` / `TutorialMicLevelOutputDelegate` | AVCaptureAudioDataOutput delegate | Onboarding "can I hear you?" meter | [O] types; `onboarding.microphoneLevelMeter` |
| Bluetooth handling | — | When mic deliveries are muted it **holds the BT capture session open** so the headset doesn't flip between HFP and A2DP profiles. The held session (`lingeringBluetoothMicrophoneCapture`) is torn down later, on a timer or when a new capture starts. Onboarding copy recommends built-in or wired mics. | [O] L27467, L27880 ("closing the held Bluetooth mic session"), L18484 |
| Mic failover | — | If the selected mic proves dead (stalled, or all-zero audio), it pins the **built-in** mic (`mic_capture_failover_to_built_in`) and shows "Switched to your Mac's microphone". If there's no failover left it marks the mic `mic_capture_irrecoverable`. Changing the mic in Settings drops the failover pin. | [O] L18475–18480, L27937, L27882; loc `voice.switchedToYourMacs` |

### 2.2 Device selection and monitoring

| Item | Detail | Tag |
|---|---|---|
| UserDefaults key | `selectedMicrophoneCaptureDeviceID` (an AVCaptureDevice uniqueID or a sentinel) | [O] L22376 |
| Sentinels | `__clicky_microphone_system_default__` (follow the macOS default) and `__clicky_microphone_automatic__` (the app picks, preferring built-in or wired over BT and virtual) | [O] L22378–22379; the meaning of "automatic" is [I] |
| Change notification | `clickyMicrophoneSelectionDidChange` NSNotification, plus `MicrophoneSelectionDefaultsObserver` (KVO on UserDefaults) → the realtime client rebuilds capture | [O] L22377, type list |
| Device list | `AVCaptureDevice.DiscoverySession` (`discoverySessionWithDeviceTypes:mediaType:position:`). Aggregate devices named `CADefaultDeviceAggregate-*` are filtered out. Rows: `HomeSpaceMicrophoneDeviceRow`, "Unavailable Microphone" | [O] L160041, L22380 (`CADefaultDeviceAggregate-`), loc `common.unavailableMicrophone` |
| Output device | **No picker on macOS.** Playback follows the system default output. `RealtimePlayer` installs default-device listeners (`defaultDeviceListenerBlock`, `defaultDeviceChangeDebounceTask`) and rebuilds on route change. The `settings.outputDevice` string is Windows copy ("System Default follows Windows"). | [D] L153512–153523; loc `settings.heyclickysVoiceAndSounds` |
| `ClickyAudioTopologyMonitor` / `ClickyAudioTopologySnapshot` | CoreAudio property listeners on default in/out. Logs `output`, `inputTransport`, `headphones`, `lidClosed` (from the IOPMrootDomain `AppleClamshellState`). Transport categories: built_in, bluetooth, usb, continuity_capture, firewire, thunderbolt, aggregate, virtual, airplay, displayport, hdmi. Used to gate always-on and to fingerprint AEC verdicts. | [O] L21176–21178, L22105–22125 |
| `ClickyMicrophoneInUseMonitor` | Watches the CoreAudio device list and process list (`pid`). `isAnyMicrophoneInUse` by **another** app, excluding pro-audio apps and Apple speech daemons (GarageBand, Logic, Ableton, Audio Hijack, Pro Tools, CoreSpeech, Siri, `historicalaudiod`…) | [O] L21704–21731, L22374–22375; exclusion semantics [I] |
| Call and focus quieting | `ClickyCallPresenceDetector` reasons: `meeting_window_on_screen` (Zoom/Meet window titles), `microphone_in_use_by_another_app`, `camera_in_use`. `ClickyFocusModeDetector` reads the DoNotDisturb `Assertions.json` / `ModeConfigurations.json` plus the menu-bar AX. `ClickyQuietContextReason`: `do_not_disturb`, `call_<reason>`, plus screen-share/recording. Effect: proactive voice cues, morning greetings and routine announcements stay silent (Settings: "stays quiet while you're on a call or sharing your screen… DND"). | [O] L21697–21703, L22382–22424, L24394 (`quiet_context`), loc `settings.heyclickyStaysQuietWhile` |

### 2.3 Formats, sample rates and the resampler

| Path | Format | Evidence | Tag |
|---|---|---|---|
| Realtime voice uplink (legacy capture) | PCM16 mono **24 kHz** → `input_audio_buffer.append` (base64) | `24000.0` literal at 0x1035b3170 inside RealtimeMicrophoneCapture start (next to "[Realtime] mic device"). OpenAI realtime pcm16 is 24 kHz. | [D] |
| Realtime voice uplink (duplex AEC) | Voice-processing input format (device rate, usually 48k or 44.1k) → AVAudioConverter → PCM16 **24 kHz** mono | `24000.0` at 0x10359fb38 and 0x1035acde8 (RealtimeDuplexAudioEngine); "Voice-processing input format is unusable (sampleRate=" L27410 | [D] |
| Realtime downlink (`response.audio.delta` / `response.output_audio.delta`) | PCM16 24 kHz; **48,000 bytes/s** used to turn bytes into audio seconds | `48000.0` at 0x103624850 beside "response audio totals: chunks= bytes=" | [D] |
| OneBrain "ears" (Gemini Live streaming) | Capture at 24 kHz → `PCM16MonoResampler(24000→16000)` → `realtimeInput.audio {mimeType:"audio/pcm;rate=16000"}` | 0x1019c614c: `d0=24000.0, d1=16000.0` passed to the resampler init; int `16000` stored next to the `audio/pcm;rate=` refs at 0x1019cfed0 and 0x1019d53a4 | [O] (code) |
| OneBrain ears fallback | WAV (RIFF/`WAVE`) built at **24 kHz**, base64 in `audio_wav_base64` → `POST /brain/ears/transcribe` | int `24000` passed to the WAV builder at 0x101a530e0; L18485–18488 | [D] |
| Dictation streaming (`DictationGeminiTranscriber`) | AVAudioConverter → PCM16 24 kHz, then the shared Gemini socket (`purpose=dictation`) resamples to 16 kHz | `24000.0` at 0x102e9cf20 beside "Dictation streaming: PCM16 converter init failed"; the Gemini WS code exists only in OneBrainGeminiTranscriber, with `/dictation/` and `purpose=` strings L18228–18232 | [D] |
| Dictation batch (`DictationTranscriptionClient`) | PCM16 **16 kHz** → WAV → `POST /v2/dictation/transcribe` | `16000.0` at 0x102eacc74 beside "Dictation batch: PCM16 converter init failed"; int 16000 at 0x102eabcbc beside `audio_seconds` | [D] |
| Screen-drawing sound mixer | 48 kHz float engine (`com.humansongs.clicky.drawing-sounds`) | `48000.0` at 0x101efd4f4 and 0x101f0306c beside the bed and accent names | [D] |
| `ClickyFormatKeyedAudioConverter` / `ClickyAudioBufferConversion` | Caches one AVAudioConverter per (source format → target format) key. Holds the CMSampleBuffer → AVAudioPCMBuffer helpers. | type names L21169 (`ClickyAudioBufferConversion.swift`) | [O] / [I] for the caching semantics |

### 2.4 Echo cancellation, voice processing and ducking

| Item | Detail | Tag |
|---|---|---|
| AEC | Only through the duplex AVAudioEngine voice-processing I/O (`isEchoCancellationActive`). Analytics: `realtime_always_on_echo_cancellation`, `aec_active`. | [O] L20726–20728, L153720 |
| Other-audio ducking | `setVoiceProcessingOtherAudioDuckingConfiguration:` is imported. The app configures how much voice-processing ducks other apps' audio (likely minimal ducking, so music isn't crushed). There is no MediaRemote or media-key pause. | [O] selector L164242; level [I] |
| Always-on route gate | Without AEC, always-on **requires headphones** (blocked otherwise: `always_on_voice_mode_blocked_without_headphones`). It ends if output switches to speakers. Route tags: `trusted` / `untrusted_route` / `upgrading` (AEC probe in flight). | [O] L16869–16873, L20875, L27772–27774 |
| Client-side barge-in gate | Per-turn `speechLike`, `alwaysOnSpeechLike`, `bargeInSpeechLike` durations and `peak` power against thresholds (always / barge). It rejects "self/post-response audio" (echo) commits. If speech is confirmed during output, local playback stops, or `response.cancel` is sent; then `conversation.item.truncate` with `audio_end_ms` = played ms. | [O] L25018–25032, L25581–25587, L27758–27771, L27988 |
| Server VAD config | `turn_detection {type: server_vad, threshold, prefix_padding_ms, silence_duration_ms, create_response, interrupt_response}`. `0.72` appears next to it (probable threshold). `input_audio_noise_reduction {type: near_field | far_field}` (near for headsets, far for built-in [I]). `turnDetectionMode`: `manualPushToTalk` / `serverVoiceActivityDetection`. | [O] L27924–27934, L153657–153658; threshold value [D] |

### 2.5 Output

| Component | API / behaviour | Tag |
|---|---|---|
| `RealtimePlayer` | AVAudioEngine + `AVAudioPlayerNode` (`scheduleBuffer:completionHandler:`), wrapped by the `AVAudioPlayerNode+CatchingPlay` ObjC exception guard. Tracks scheduled and played frames (drives the truncate position and the "player drained → responseDidFinish" signal). Listens for engine configuration changes and default-device changes, and recovers after a route change with delayed retries. | [O] L27506–27512, L20348–20350, L153500–153523, L28058–28060 |
| `RealtimeOutputEngineStarter` | Starts the engine off the main thread (`start(maximumFramesPerSlice:playing:)`, queue `…realtime-player.engine-start`) | [O] L27504–27505 |
| `RealtimeAudioPlaybackSink` | Protocol or enum selecting the active sink for a response: legacy `RealtimePlayer` or the duplex engine's player node (`playbackSinkForCurrentResponse`). If the backend changes mid-response, truncation is skipped. | [O] L153750 area ("playback backend changed mid-response" L27983); shape [I] |
| Gemini "mouth" | Alternative TTS. `POST /agent/realtime/speak` (Worker, model `gemini-3.8-flash-lite-tts`) streams lines and plays them through the same player. If it fails, that session falls back to the OpenAI voice for 10 min. | [O] L27883, L27812–27814, L28040–28052 |
| Speech speed | `selectedRealtimeSpeechSpeed`: 0.5x / 0.75x / 1x / 1.25x / 1.5x (`RealtimeSpeechSpeedCatalog`). Sent in the session mint (`speed`). Updated mid-session via `session.update`, queued until `response.done`. | [O] L27561–27563, L27871 |
| `ClickyChimeWarmer` + `ChimePlaybackEngine` | Plays UI chimes (enum `Chime`, below) on queue `com.humansongs.clicky.chime-playback`. Keeps prepared players per chime (`preparedPlayersByChime`, `primedChimes`). Warms the output with a silent player (`audioOutputWarmupPlayer`) using a lead-in that is longer for Bluetooth and a freshness window, and re-warms after sleep/wake. A `PendingMicrophoneStartCue` defers the "mic started" cue until capture is running ("mic running / mic not running yet"). If a chime file isn't bundled it logs "not in bundle yet; playing <fallback>". Per-chime `volume`. | [O] L21753–21767, L149895–149910, demangled `ClickyChimeWarmer.PendingMicrophoneStartCue` |
| `ScreenDrawingSoundPlayer` | Separate engine: looping **texture beds** (`felt`→`pen-screen-bed`, `pencil`→`pencil-paper-bed`, `writing`→`handwriting-bed`, `eraser`→`eraser-bed`) plus one-shot accents, timed by JS `HOST.markSound(i,{texture,events,delay,dur})`. Toggle `ClickyScreenDrawingSounds` (pen sounds `ClickyScreenDrawingPenSounds`). | [O] L19686–19698, `clicky-draw-native.js` `soundOf()`; bed↔texture mapping [D] |
| `ClickyInkAudioPlayer`, `ClickyLessonPlayer` | AVAudioPlayer-based. Plays recorded lesson narration (`narration.caf`, `narrationSampleRate`, captured from realtime via `onLessonNarrationAudio`) and Ink note audio. | [O] L10599, L145591, L153778; roles [I] |
| Onboarding music | `ff.m4a` (welcome tour / onboarding music, user-mutable: `onboarding_tutorial_music_toggled`) | [O] L23373, L24543, L20841 |
| Voice previews | Bundled MP3s: `realtime-voice-preview-*` (10 OpenAI voices), `gemini-voice-preview-*` (30), `voice-preview-*` (13 persona presets). Missing previews are fetched from `/agent/realtime/voice-preview` into the `Clicky/VoicePreviews/*.wav` cache (`VoicePreviewStore`). | [O] Resources, L28368–28372 |

### 2.6 Muted-speaker detection and volume

| Item | Behaviour | Tag |
|---|---|---|
| Detection | Before playing reply audio the realtime client asks `shouldSuppressResponseAudioForSilentSpeaker` (output muted or volume 0). If so, it suppresses the audio (`suppressAudioForCurrentResponseSilentSpeaker`) and copies the reply text to the clipboard (`voiceReplyMutedCopiedToClipboard`). | [O] L153652–153653, L146633 |
| UI | `NotchMutedSpeakerVoiceReplySurface` ("Reply copied (Mac muted)" / "Your sound is off. The reply was copied…"), with a `MutedSpeakerCountdownRing` auto-hide (`mutedSpeakerVoiceReplyNoticeRemainingSeconds`, which pauses on hover) and a `MutedSpeakerRestoreSoundButton` ("Unmute" / "Turn your sound back on") | [O] L24413, L24428, L150901–150903; loc `notch.yourSoundIsOff`, `common.unmute` |
| `SystemAudioOutputVolume` | Reads and writes the default output's CoreAudio mute and volume properties per element. Unmute ladder: property write → "volume-rewrite nudge" → if the writes don't stick, it **sends the system mute key toggle**. Restores the previous state afterwards. | [O] L28300–28308 |
| Onboarding | `OnboardingTutorialSystemVolume`: "Your volume is at zero" plus a "Set volume to 50%" button (`onboarding_tutorial_speaker_volume_fixed`). The mic-device switch is logged too. | [O] L14789, L14820, L20848 |

### 2.7 Sound effects: when each plays

Chime enum (`ClickyChimeWarmer`), declared order: `textOpen, textSend, textReceive, textClose, agentDone, agentClose, agentLaunch, hatching, clickyQuestion, agentNeedsYou, clickySurprised, connectionQuestion, skillUp, skillDown, steerTapback, homeReveal, clickyReveal, integrationPop, revealBoot` [O] L149860–149882; file names [O] L21734–21752.

| File | Trigger | Tag |
|---|---|---|
| clicky-text-open.wav | Notch text box opens (double-tap Ctrl) | [I] by name |
| clicky-text-send.wav | Typed message sent | [I] |
| clicky-text-receive.wav | First reply arrives (once per response: `hasPlayedTextReceiveChimeForCurrentResponse`) | [D] L151115 |
| clicky-text-close.wav | Text box closes | [I] |
| agent-launch.wav | Agent job launched | [I] |
| agent-done.wav | Agent job finished (notch `agentDone`) | [D] L24421 |
| agent-close.wav | Job dismissed or closed | [I] |
| agent-needs-you.wav | Job needs approval or an answer (notch `agentNeedsYou`) | [D] L24422 |
| hatching.wav | A new Clicky/agent is "founded" (starter cast hatching) | [I] |
| clicky-question.wav | Clicky raises a question or heads-up (OneBrain `raised_heads_up` / `played_chime`, morning suggestions notice `morningSuggestionsNoticeChimedID`) | [I] L18257–18258, L150929 |
| clicky-surprised.wav | Surprise reaction (portrait reaction) | [I] |
| connection-question.wav | "Connect an app" integration suggestion | [I] |
| integration-pop (no file bundled) | Integration connected. Falls back to another chime. | [O] name; missing file [O] |
| skill-up / skill-down.wav | Skill (power-up) attached or detached | [I] |
| tapback-thumbs-up.wav | `steerTapback`: steering message to a running agent acknowledged (`playsTapbackChime`) | [D] L150774 |
| home-reveal.wav, reveal-boot.wav, clicky-reveal (no file) | Onboarding reveal finale: notch opens on Home, boot reveal | [I] L24535 "[reveal]" logs |
| (mic start cue) | `hasPlayedVoiceRecordingStartChimeForCurrentSession`: one cue per voice session when the mic goes live. Which file it uses was not determined. | [O] L151116; file unknown |
| pen-screen-bed, pencil-paper-bed, handwriting-bed, eraser-bed (-1/-2) | Looping texture while a mark draws: felt stroke on screen, stroke on a drawn card, handwriting text, erase | [O] JS `soundOf` |
| pen-flick | Arrow head lands | [O] JS |
| target-ping | target / hover mark | [O] JS |
| type-keys | `typeText` mark | [O] JS |
| copy-tick | `copyText` mark; also the onboarding-drive copy check | [O] JS, L18052 |
| build-3d (1–4) | 3D part (`part3d`) | [O] JS |
| highlighter (1–3) | highlight mark or edit | [O] JS |
| slide (1–3) | Edit move/moveTo/scale | [O] JS |
| page-clear | Edit `startOver` | [O] JS |
| tape, paper-place, photo-drop, sparkle, whoosh | Piece `snd` fields (tape, sticky card, photo, sparkle, cards tucked) | [O] `clicky-draw-pieces.js` |
| tada, ding, nope, stamp, sparkle, whoosh, boing | `sfx(name)` accents chosen by the model (`SOUND_ACCENTS`) | [O] JS |
| button-appear, sticky-press | Drawn button goes up; sticky note pressed | [O] L19226–19227 |
| badge-pop (1–3) | Answer pills ("suggest next steps") shown or tapped; next-question pills | [O] L17656, xref 0x101892a28 |
| gel-pop (1–4) | Edge shelf / pinned-card gel buttons, deck turn | [O] L7007 (ClickyEdgeShelf) |
| photo-drop, stamp, bin-drop | Suggestions table: cards dealt, stamped, binned | [O] L19985–19987, L20024 |
| paper-crumple (1–3) | Card discarded or crumpled | [O] mixer list L19698 area |
| ff.m4a | Onboarding / tour music | [O] |
| enter.mp3, eshop.mp3 | No string reference in the binary or draw JS (unused, or referenced only from bundled HTML/video) | [O] absence |
| page-turn, scissor-snip, card-deal, paper-unfold | Referenced by the mixer but **no file bundled** | [O] L19235, L19695–19698 |

Gates: `ClickyNotchSoundsEnabled` (notch sounds, debug/diagnostics key), `ClickyScreenDrawingSounds`, `ClickyScreenDrawingPenSounds` [O]. Agent spoken cues (not chimes): `_didSpeakAgentStartVoiceCue` / `…FinishedVoiceCue`, suppressed by `_shouldSuppressAgentVoiceCues` (quiet context) and toggled by `ClickyAgentVoiceAnnouncementsEnabled` [O] L150745–150748.

### 2.8 Input modes and transcription providers

| Mode | Trigger (default) | Capture | Transcription → consumer | Tag |
|---|---|---|---|---|
| **Push-to-talk voice companion** (OpenAI realtime) | Hold `clicky.hotkeys.voiceHold.v1` (Ctrl+Option) | RealtimeMicrophoneCapture or the duplex engine, 24 kHz PCM16 | Mint `POST /agent/realtime/session` → `wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1[-mini]`. `turnDetectionMode=manualPushToTalk`: appends while held, then on release `input_audio_buffer.commit` + `response.create`. User transcript via `conversation.item.input_audio_transcription.delta/completed` (the transcription model is set server-side in the mint). Sessions are reused if healthy and pre-opened "ahead of the first press" (`/agent/realtime/warmup`). | [O] L27747, L24990–25000, L27995–27996, L27810–27880 |
| **OneBrain push-to-talk** (ears → brain → mouth) | Same hold key when the OneBrain path is active | Same capture. Mic failover is handled separately. | **Ears** = `OneBrainGeminiTranscriber`: Gemini Live `BidiGenerateContentConstrained` WS with an ephemeral token from `POST /brain/ears/token`, manual `activityStart/activityEnd` (press-bounded, no server VAD), `interimInputTranscription`/`inputTranscription`, `keyterms`. Socket states `warm_idle / warm_connecting / press / press_connecting / finishing`. If Gemini refuses the account it falls back for 10 min to `POST /brain/ears/transcribe` (WAV b64). It drops words in scripts the user doesn't use (`clicky.oneBrain.heardScripts/heardLanguages`). Then `/brain/turn`; **mouth** = the realtime session in `isOneBrainMouth` mode reading lines verbatim, or Gemini TTS via `/agent/realtime/speak`. | [O] L18190–18242, L18470–18560, L17679–17682 |
| **Always-on voice** (experimental) | Triple-tap Control; Escape exits | Continuous capture; needs headphones or the AEC duplex | Same realtime WS with `server_vad` (`serverVoiceActivityDetection`) + the client barge-in and echo gates (§2.4). It restarts the session when integrations change and skips idle teardown. | [O] L16869–16876, L16952, L24984–25032 |
| **Typed notch chat** | Double-tap Ctrl (`clicky.hotkeys.textTrigger.v1`, `triggerKind=doubleTapModifier`) | none | Text (`submitTextTurn`, `respondWithVoice` flag). The reply can still be voiced. | [O] L23380, L7739, L27820 |
| **Dictation (hold)** | Hold `clicky.hotkeys.dictationHold.v1` (presets: ctrl+option, ctrl+option+space, shift+fn) | AVAudioConverter → PCM16 | **Streaming first**: `DictationGeminiTranscriber` (token from `POST /v2/dictation/gemini-token`, Gemini Live, `purpose=dictation`). **Batch fallback** if streaming fails: `POST /v2/dictation/transcribe` (16 kHz WAV, header `X-Clicky-Dictation-Receipt`, retries with the bearer on 401). Then `POST /v2/dictation/cleanup` (`fast_cleanup`, `known_terms` = custom words, `app_name`, before/selected/after text, `single_line`, `site_host`). If cleanup fails it inserts the raw transcript. Output goes to `DictationInsertion` (AX focus target → paste/type; clipboard fallback; refuses secure fields). Telemetry `stt_provider`, `stt_ms`, `audio_seconds`. A 402 shows the word-quota paywall. | [O] L24253–24283, L25856–25866, L25993–26012; presets loc `dictation.ctrlOption/ctrlOptionSpace/shiftFn`; which preset is the default [I] |
| **Hands-free dictation** | `clicky.hotkeys.handsFreeDictation.v1`: press to start, press again to stop ("Dictating (hands-free)") | same | same as dictation | [O] L7728, loc `settings.dictateWithoutHoldingA` |
| **Legacy buddy PTT / dictation** | `BuddyPushToTalkShortcut` / `GlobalPushToTalkShortcutMonitor` | `BuddyMicrophoneCaptureInput` (AVCaptureSession) | `BuddyTranscriptionProviderFactory` → `AppleSpeechTranscriptionProvider` (display name "Apple Speech"): `SFSpeechAudioBufferRecognitionRequest` with `requiresOnDeviceRecognition`, `shouldReportPartialResults`, `addsPunctuation`, `taskHint`; needs **Speech Recognition** TCC ("speech recognition permission is required for push to talk"). A final-transcript timeout gives "Speech final transcript timed out". The diagnostic field `transcription_provider` reports the active provider name. | [O] L20305–20306, L20430–20470, L157825, L163458, L164087, L164149, L17091, L22130; whether it's still on the main path [I] (probably fallback or legacy) |
| Mic level / test | Settings "Test microphone", onboarding meter | test AVCaptureSession | none | [O] |

Diagnostics bundle fields (bug report): `transcription_provider`, `selected_microphone`, `active_microphone`, `active_output_device`, `active_input_transport`, `active_output_transport`, `laptop_lid_closed`, `always_on_voice_mode_enabled`, `voice_state`, `last_recording_start_source`, `has_microphone_permission` [O] L22128–22140.

## 3. LLM map

Legend: **[O]** observed (literal string, or `L<n>` = line in `main_strings.txt`, `H<n>` = line in `harness/harness.pretty.js`), **[D]** derived, **[I]** inferred. "Worker" means the vendor backend (`WorkerBaseURL`, api.heyclicky.com). Server-side model choices are invisible to the client and are marked [I].

### 3.1 Feature → provider / model / endpoint

| # | Feature | Provider and transport | Model id(s) | Endpoint(s) | Default vs user-selectable | Effort / tier | Evidence |
|---|---|---|---|---|---|---|---|
| 1 | Realtime voice companion (PTT and always-on) | OpenAI Realtime over WebSocket. The client mints an ephemeral token from the Worker, then connects directly. | `gpt-realtime-2.1` (L28093); `gpt-realtime-2.1-mini` (L18371, sits in the OneBrain cluster) | `POST /agent/realtime/session` (L27887) → `wss://api.openai.com/v1/realtime?model=` (L27888); `/agent/realtime/warmup` (L25016); `https://api.openai.com/v1/models` reachability probe (region diagnosis) | The model comes from the mint response (`realtime_model_from_mint`, L28087), so the server decides. No user picker. A marketing string advertises "GPT Realtime 2" (`app.gptRealtime2Unlocks`, L13621). | `session.update` → `reasoning.effort` mid-session ("mid-session reasoning effort update", L27832 area). The effort values are not visible. | [O] endpoints and ids · [D] server picks model · [I] mini is for the OneBrain "mouth" or a cheaper tier |
| 1a | Companion "higher model" (`send_to_higher_model` tool) | Worker proxy, upstream not visible | not visible | `/chat-tool-call` (L24952; "no http response from /chat-tool-call", L25091) and `/agent/realtime/turn` (L25577) | Server-side only | n/a | [O] paths and tool name (L17422) · [I] upstream is Claude ("I use Claude in the background", `onboarding.doubleTapCtrlAnd`) |
| 1b | Companion voice: Gemini mouth | Gemini TTS through the Worker, one request per spoken line | `gemini-3.8-flash-lite-tts` (L27883) | `POST /agent/realtime/speak` (L28052) | Used when a `gemini:<Name>` voice is picked. If it fails, the app falls back to the OpenAI voice for 10 minutes (L27819-27821). | Speed is applied per line ("Gemini voice speed", L27843) | [O] |
| 2 | OneBrain (screen-drawing brain: text model, separate ears and mouth) | Worker `/brain/*`. The request body is gzip'd (`x-clicky-accepts-gzip`). | Choices: see table 3.3 (GPT-6.1/6.2 Sol and Astra tiers, Claude 5.5 family, DeepSeek V4.1 Flash via OpenRouter) | `/brain/prewarm`, `/brain/turn`, `/brain/compact`, `/brain/session-end` (L17679-17682) | Developer setting "One brain model" (L9253), stored in UserDefaults `ClickyOneBrainModelKey` (L19571; ivar `_oneBrainModelRawValue`), sent as `brain_model` (L18472). The current default is GPT-6.1 Sol medium (L15087 copy says low was "the default until Oct 20"). | low / medium / high efforts; service tiers standard / fast / ultrafast | [O] strings · [D] current default |
| 2a | OneBrain ears (speech-to-text) | Google Gemini Live, `BidiGenerateContentConstrained` (ephemeral constrained token) | Not in the client: the token locks the model server-side | `/brain/ears/token` (L18491) → `wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained` (L18209). Fallback: `/brain/ears/transcribe` with `audio_wav_base64` (L18485-18486). | Automatic. A warm socket is kept ("ears: on the warm socket"). | n/a | [O] · [I] the Live model is chosen server-side |
| 2b | OneBrain mouth (speaking `say(...)` lines) | OpenAI Realtime session with `purpose=one_brain_mouth` (L25076), or the Gemini TTS line path | `gpt-realtime-2.1-mini` is likely [I]; otherwise `gemini-3.8-flash-lite-tts` | `/agent/realtime/session`, `/agent/realtime/speak` | follows the voice pick | n/a | [O] purpose and mouth log strings (L24885, L25432) · [I] model |
| 3 | Typed notch chat (double-tap Ctrl, "ChatGPT style") | Worker `/v2/chat`, which streams Anthropic-style SSE (`content_block_delta`, `server_tool_use`, plus custom `clicky_widget` and `clicky_tool_start`) | Not in the client. Upstream is Anthropic or OpenRouter ("Worker /chat upstream Anthropic", "Worker /v2/chat upstream OpenRouter", L20491-20492). | `/v2/chat` (L20487); legacy `/chat` (L20488) | Request fields include `response_model_selection`, `prompt_profile`, `open_router_custom_model`, `open_router_verbosity` and `is_provider_fallback_retry` (L20480-20482), so the server or debug can override the model. `prompt_profile` values seen: `text_companion`, `voice_companion`, `onboarding_tutorial_draw`, `onboarding_demo`. | n/a | [O] fields and upstream labels · [I] default model is Claude. Note: when a realtime session is live, typed text can also go via `submitTextTurn` (L27830 area). |
| 4 | Dictation transcription (streaming) | Gemini Live, using a token minted by the Worker | Server-side | `/v2/dictation/gemini-token` (L24261) → `generativelanguage.googleapis.com` (L24281) | Automatic. Language comes from the Dictation language setting (`ClickyDictationLanguage`) and custom words (`ClickyDictationCustomWords`, sent as `known_terms`). | n/a | [O] |
| 4a | Dictation transcription (batch fallback) | Worker | Server-side; the response carries `stt_provider` (L25996 area) | `/v2/dictation/transcribe` (L24259). Auth header `X-Clicky-Dictation-Receipt`, retried with a bearer token on 401. | Used when streaming fails ("streaming failed, batch fallback", L24268) | n/a | [O] |
| 4b | Apple on-device speech | `SFSpeechRecognizer` (`AppleSpeechTranscriptionProvider`, "Apple Speech", L20306-20307) | n/a | local | Chosen by `BuddyTranscriptionProviderFactory` ("Transcription: using …", L20471). Legacy or fallback path. | n/a | [O] types · [I] when it is chosen |
| 4c | Dictation cleanup (LLM rewrite) | Worker | Server-side | `/v2/dictation/cleanup` (L24260). Context fields: `app_name`, `before_text`, `selected_text`, `after_text`, `single_line`, `site_host`, `known_terms`; flag `fast_cleanup`. | Automatic. On failure the raw transcript is inserted (L24283). | n/a | [O] · [I] model |
| 5 | Agent jobs, H1 harness (default runtime) | Bun runner → Worker proxies: OpenAI Responses (SSE) and Anthropic Messages | Allowed set: `gpt-6-astra`, `gpt-6.1-sol`, `gpt-6.1-terra`, `gpt-6-luna` and `claude-fable-5-1`, `claude-opus-5-5`, `claude-sonnet-5-5`, `claude-haiku-5-5` (H23760-23761). Context-compaction summariser: `gpt-6-luna` at effort low (H20225-20230). | `{worker}/agent/openai/v1/responses`, `{worker}/agent/anthropic/v1/messages`, `{worker}/agent/web-search` (H22816-22818) | Developer setting "H1 model" (L9268), UserDefaults `ClickyAgentHarnessModel` (L6653). Picker: Claude Haiku/Sonnet/Opus 5.5, Claude Fable 5.1, GPT-6 Luna, GPT-6.1 Terra, GPT-6.1 Sol, GPT-6 Astra (L6646-6652 plus display names). Empty means the server's model (`agents.theServersModelWhat`). Mapping (H`T_`): on a Mac, an unknown model becomes `gpt-6-luna`; in the cloud, everything except Luna becomes `gpt-6-sol`. | Effort fixed at **medium** (H24134). "New jobs start on it at the server's effort." If a call runs past N minutes it steps down one level (max→xhigh→high→medium→low, H20451, H20573). Anthropic: `thinking:{type:adaptive}`, `output_config.effort`; `max_tokens` is 32000 (64000 for Haiku). | [O] |
| 5a | Agent jobs, Codex app-server (alt runtime) | Bundled Codex app-server over stdio JSON-RPC, using the provider `clicky` (Responses wire API) through the Worker | From the catalog (3.4) and developer chat picks (3.2) | `config.toml` writes `model_provider = "clicky"`, `[model_providers.clicky] base_url = <CodexWorkerBaseURL…> env_key = OPENAI_API_KEY wire_api = "responses"` (L23156-23171), `model_catalog_json = <bundled catalog>` | The default lane comes from `/runtime/model-policy` (L20559, `codexAgentLane`), labelled "GPT-6 Luna, Fast, lightweight tasks (default lane)" (L23090). | `model_reasoning_effort = …` (L23155); `approval_policy="never"`, `sandbox_mode="danger-full-access"`, `features.fast_mode=false`, `multi_agent=true` | [O] |
| 5b | Agent runtime picker | — | — | — | Three options (L6641-6644): H1 (default; local runner or the cloud "lab Worker" with a device helper); pi-coding-agent 0.87.1 (local or cloud box); bundled Codex app-server (local or cloud). Flags: `ClickyAgentHarnessDeviceHelperOff`, `ClickyAgentHarnessNoteToolsOff`. | — | [O] |
| 6 | Developer chat (Codex thread model override) | Codex runtime | Options (L23079-23092): GPT-6 Astra "Hardest tasks"; GPT-5.6 Sol "Previous-generation Sol"; GPT-5.6 Terra "Balanced everyday work"; GPT-5.6 Luna "Previous default"; GPT-6 Sol "Previous default"; GPT-6.1 Sol "Complex work"; GPT-6 Luna "Fast, lightweight tasks (default lane)" | sent as `clicky_developer_model` and `clicky_developer_reasoning_effort` (L23077-23078) | Stored per thread: `clicky.developerChat.model.v1.<thread>` and `clicky.developerChat.effort.v1.<thread>` (L23093-23094). Types `ClickyDeveloperChatModel`, `ClickyDeveloperReasoningEffort`, gated by `ClickyDeveloperModelAccess`. | Extra High / High / Medium (`xhigh`/`high`/`medium`, L23073-23075) | [O] · [I] access gate is a server flag |
| 7 | Thread / job titles | Worker | Server-side | `/codex-thread-title` (L23715), body includes `names_in_use` ("Clicky name backfill") | Automatic. Flags: `clicky.jobNames.variedPersonas.v1`, `clicky.jobNames.allNamedAfterUpdate.v1`. | n/a | [O] · [I] model |
| 8 | Proactive agents / morning suggestions | Worker agent sweep over connected apps (Composio) | Server-side | `/proactive-agents` (+ `/jobs`, `/jobs/<id>`, `/invitation-claim`, `/resolution`) and `/suggestions/statuses` (L27315-27321). Request flags: `good_morning`, `reuse_research`, `autonomous_cards`, `brief_style`, `research_only`, `local_day`, `supports_morning_notch`. | Setting "Suggest agent tasks" (`ClickyProactiveAgentSuggestionsEnabled`): fresh suggestions every 24 h through the morning notch. Daily slots are kept in `clicky.proactiveAgents.dailySlots.v1`. | n/a | [O] · [I] model |
| 8a | Next-step "answer pills" | Produced by the OneBrain turn (`askNext()` / `{ask}` buttons) | same as #2 | `/brain/turn` (`answer_pills`, `always_pills` capability flags, L18470 area) | Setting "Suggest next steps"; developer toggles `one_brain_always_pills` and `one_brain_pills_rest` | n/a | [O] |
| 9 | Skill creation and library | Worker | Server-side | `POST /skills/create` (`raw_text`, `logo_base64`, `logo_content_type`), `/skills/creations` (polling), `/skills/<id>` PATCH, `/publish`, `/unpublish`, `/share-to-team`, `/skills/library`, `/skills/activations/sync` (`active_slugs`) (L22552-22582) | The user pastes raw material and the server writes SKILL.md. The bundled Codex skills include `skill-creator` and `skill-installer` (L23143-23150). | n/a | [O] · [I] model |
| 10 | Memory | Worker profile, plus a per-job file | Server-side | `GET /me/memory` is injected into Codex agents as `userMemory` ("server reports no profile yet", L23857 area); `/me/memory/save` is a realtime tool (`clicky_memory`, L24883); `/brain/session-end` writes "note and memory" (developer copy, L9266 area). H1 per-job `.clicky/memory.md`. | Automatic | n/a | [O] · [I] extraction model |
| 11 | Voice previews | Worker TTS, plus bundled assets | The voice's own model (OpenAI realtime or Gemini TTS) [I] | `/agent/realtime/voice-preview` (L28413), cached as `.wav` in `Clicky/VoicePreviews`; bundled `realtime-voice-preview-<voice>` and `gemini-voice-preview-<voice>` assets | Prefetched per language ("Voice preview prefetching") | n/a | [O] |
| 12 | Web search | H1: OpenAI hosted `web_search` tool, or Exa through `/agent/web-search` when it reports `{available:true}`, or Brave when running in the cloud (`api.search.brave.com`). Anthropic: `web_search_20250305` with `max_uses: 8`. Realtime: Worker `/web-search` (L24884). | — | H24048-24062, H17146, H17664 | automatic | — | [O] |
| 13 | Runtime model / tool policy | Worker | — | `/runtime/model-policy` (L20559) sets the Codex lane, model and effort; `/runtime/tool-policy` (L22335) sets `enabledRootTools` (shell, file) | server-controlled | — | [O] · [D] |
| 14 | Cost accounting | client ledger | `ClickyOpenAIModelPricing` keyed by lane names luna/terra/sol/astra and `gpt-6.1-sol`/`gpt-6-sol` (L20536-20542). Prices are numeric constants (not strings); see 3.3 for the prices quoted in UI copy. | `/agent/turn-lease/*` (credits, `requires_extra_effort`, `cost_limit_usd`); the Worker bills "incl. cache writes + web searches" | Debug ledger `clicky.debug.agentTurnCosts.v1`; `ClickyAgentTurnCostFooter` | — | [O] |

### 3.2 Developer / runtime pickers (summary)

| Picker | Key | Options | Default |
|---|---|---|---|
| H1 model [O] | `ClickyAgentHarnessModel` | claude-haiku-5-5, claude-sonnet-5-5, claude-opus-5-5, claude-fable-5-1, gpt-6-luna, gpt-6.1-terra, gpt-6.1-sol, gpt-6-astra | the server's model (empty) [D]. The harness falls back to gpt-6-luna on a Mac and gpt-6-sol in the cloud [O H T_]. |
| Agent runtime [O] | (developer "Agent harness" group) | H1 · pi-coding-agent 0.87.1 · Codex app-server; each can run locally or in the cloud | H1 local [O "The default: H1 on this Mac"] |
| Developer chat model [O] | `clicky.developerChat.model.v1.<thread>` | gpt-6-astra, gpt-5.6-sol, gpt-5.6-terra, gpt-5.6-luna, gpt-6-sol, gpt-6.1-sol, gpt-6-luna | gpt-6-luna "default lane" [O] |
| Developer chat effort [O] | `clicky.developerChat.effort.v1.<thread>` | medium, high, xhigh | server effort [I] |
| One brain model [O] | `ClickyOneBrainModelKey` | table 3.3 | gpt-6.1-sol-medium [D] |
| One brain flags [O] | `ClickyOneBrainReadsApps`, `ClickyOneBrainKeepsScreensInHistory`, `ClickyOneBrainStatsHUD` | bool | reads apps: GPT-6.1 Sol only |

### 3.3 OneBrain model choices (`OneBrainModelChoice`) [O L19528-19559, localisation keys `drawing.*`]

| Raw id | Label | Provider / notes (from localisation copy) |
|---|---|---|
| `gpt-6.1-sol` | GPT-6.1 Sol (low) | Default until Oct 20; price $2 in / $10 out per M tokens |
| `gpt-6.1-sol-medium` | GPT-6.1 Sol (medium) | "Clearer pictures, about 13% more per turn". **Current default [D]** |
| `gpt-6.1-sol-fast` / `-fast-medium` | GPT-6.1 Sol fast (low/medium) | OpenAI "fast" processing, 2× price |
| `gpt-6.1-sol-ultrafast` / `-ultrafast-medium` / `-ultrafast-high` | GPT-6.1 Sol Ultrafast (low/medium/high) | about 300 tok/s, 6× price ($12 / $60). Reasoning is not carried between turns at high. |
| `gpt-6.1-terra-fast-medium` | GPT-6.1 Terra fast (medium) | "Being tested"; Terra is $1 / $5 |
| `gpt-6.2-sol`, `-medium`, `-fast-medium`, `-ultrafast-medium` | GPT-6.2 Sol Standard/Fast/Ultrafast (medium) | — |
| `gpt-6.2-astra`, `-medium`, `-fast-medium`, `-ultrafast-medium` | GPT-6.2 Astra Standard/Fast/Ultrafast (medium) | — |
| `claude-opus-5-5` | Claude Opus 5.5 (experimental) | low effort, $4 / $20 |
| `claude-sonnet-5-5` | Claude Sonnet 5.5 (experimental) | low effort |
| `claude-haiku-5-5` | Claude Haiku 5.5 (experimental) | low effort, adaptive thinking, about 10 s to first speech |
| `deepseek-v4.1-flash-medium` / `-high` | DeepSeek V4.1 Flash 1017 (medium/high, experimental) | via OpenRouter, $0.15 / $0.60; no app reads or drive |

The naming pattern is `<model>[-<tier>][-<effort>]`, where tier is fast or ultrafast (standard when omitted) and the effort defaults to low when omitted [D].

### 3.4 Voices and speech speed [O L27525-27720, L28350 area]

| Group (Settings copy) | Voice id format | Voices |
|---|---|---|
| OpenAI "Good at English" (`settings.goodAtEnglish`) | bare name | cedar, marin, alloy, ash, ballad, coral, echo, sage, shimmer, verse (10) |
| Gemini "Expressive, with a native accent in most languages" (`settings.expressiveWithANative`) | `gemini:<Name>` | Puck, Zephyr, Aoede, Fenrir, Leda, Sulafat, Achird, Sadachbia, Kore, Charon, Orus, Callirrhoe, Autonoe, Enceladus, Iapetus, Umbriel, Algieba, Despina, Erinome, Algenib, Rasalgethi, Laomedeia, Achernar, Alnilam, Schedar, Gacrux, Pulcherrima, Zubenelgenubi, Vindemiatrix, Sadaltager (30) |

- Each voice has a preview asset, an SF Symbol, a one-line preview sentence and a "trait" line (for example "Sunny and natural; a great all-rounder", `app.*` keys) [O]. Gender tags are `male`/`female` (`voice_gender` is sent at mint) [O].
- Voice-language suggestions mention `gemini:Leda`, `gemini:Puck` and `gemini:Aoede` near `VoiceLanguageSuggestions.swift` [O].
- The selection is stored as `selectedRealtimeVoiceID` [O], with `clicky.voice.pickedByUser.v1` marking an explicit pick. The default is `marin` [I]: it is the first literal in the voice block.
- Speech speed is stored as `selectedRealtimeSpeechSpeed` (`RealtimeSpeechSpeedCatalog`) with options 0.5x, 0.75x, 1x, 1.25x and 1.5x [O; 1x is derived]. It is sent as `speed` at mint and applied via `session.update`, or per line for Gemini.

### 3.5 `ClickyCodexModelCatalog.json` structure [O, python dump in `spec/a/llm_catalog.txt`]

- **Top level:** `{ "models": [14 objects] }`, which is a Codex CLI model-catalog format. The app points Codex at it via `model_catalog_json`.
- **Fields per model (38):** `slug`, `display_name`, `description`, `default_reasoning_level`, `supported_reasoning_levels[{effort,description}]`, `default_reasoning_summary` ("auto"), `visibility` (list/hide), `supported_in_api`, `priority`, `additional_speed_tiers`, `service_tiers[{id,name,description}]`, `default_service_tier`, `availability_nux`, `upgrade{model,migration_markdown}`, `model_messages` (`persistent_instructions`, `instructions_template`, `instructions_variables`, `approvals`, `collaboration_modes`, `auto_review`, `permissions`, `multi_agent`, `token_budget`, `guardian_v2`, `confirmation_policies`), `base_instructions` (about 11-21 KB of system prompt, not reproduced here), `shell_type` ("unified_exec"), `web_search_tool_type` (text or text_and_image), `truncation_policy{mode:bytes|tokens,limit:10000}`, `context_window`, `max_context_window`, `effective_context_window_percent` (95), `input_modalities` (text, image), `support_verbosity`, `default_verbosity`, `apply_patch_tool_type`, `supports_search_tool`, `use_responses_lite`, `tool_mode` (`code_mode_only` on the 5.6 family), `multi_agent_version` (v1/v2), `include_{skills,plugin,apps}_usage_instructions`, `node_repl_*`, `comp_hash`, `model_specialty` ("cyber").

| slug | visibility | priority | default effort | efforts | ctx / max | service tiers |
|---|---|---|---|---|---|---|
| gpt-6-luna | list | 3 | medium | low–max | 272k / 872k | — |
| gpt-6-sol | list | 2 | medium | low–ultra | 272k / 872k | — |
| gpt-6.1-sol | list | 2 | medium | low–ultra | 272k / 872k | — |
| gpt-6-astra | list | 1 | low | low–ultra | 272k / 872k | — |
| gpt-5.6-sol | list | 1 | low | low–ultra | 272k / 872k | priority "Fast", ultrafast |
| gpt-5.6-terra | list | 2 | medium | low–ultra | 272k / 872k | priority "Fast" |
| gpt-5.6-luna | list | 3 | medium | low–max | 272k / 872k | priority "Fast" |
| gpt-daybreak-blue-latest | hide | 3 | low | low–ultra | 272k / 872k | — (cyber) |
| gpt-daybreak-red-latest | hide | 3 | medium | low–ultra | 372k / 372k | — (cyber) |
| gpt-5.5 | list | 7 | medium | low–xhigh | 272k / 272k | Fast |
| gpt-5.4 | hide | 16 | medium | low–xhigh | 272k / 1M | Fast; upgrade → gpt-5.6-terra |
| gpt-5.4-mini | hide | 23 | medium | low–xhigh | 272k / 272k | upgrade → gpt-5.6-luna |
| gpt-5.2 | list | 29 | medium | low–xhigh | 272k / 272k | — |
| codex-auto-review | hide | 43 | medium | low–max | 272k / 872k | Fast |

Effort ladder: `low < medium < high < xhigh < max < ultra`. Ultra is "max reasoning with automatic task delegation".

### 3.6 `languages.json` [O]
`{languages:[18 × {code, native, english, rtl, voice}], countries:{ISO2:[lang codes]} (97 entries)}`. The 18 codes are the app UI locales: en, es, ar, pt-BR, hi, fr, de, ru, ur, it, zh-Hans, nl, tr, id, ko, ja, pl, he. Three are RTL, and 17 have a `voice` code (en is null). `countries` seeds language suggestions by region. The voice-language picker uses a much larger in-binary list (`selectedVoiceLanguageCode(s)`, L28349-28350).

## 4. Permissions flow (TCC)

Legend: **[O]** observed (string or symbol given, `L<n>` = line in `main_strings.txt`), **[D]** derived from observations, **[I]** inferred.
Imports were checked with `nm -u main_arm64` and `otool -L`.

### 4.1 Declared capability surface

| Item | Value | Tag |
|---|---|---|
| Bundle id | `com.humansongs.clicky`, `LSUIElement=true` | [O] Info.plist |
| App Sandbox | `com.apple.security.app-sandbox=false`, so file-system TCC (Desktop/Documents/Downloads) applies but sandbox scoping does not | [O] entitlements |
| Entitlements | `device.audio-input`, `device.camera`, `network.client`, `cs.allow-jit`, mach-lookup `com.apple.screencapturekit.picker` | [O] `codesign -d --entitlements` |
| `NSMicrophoneUsageDescription` | present (wording: talk to it) | [O] |
| `NSScreenCaptureUsageDescription` | present (wording: see your screen) | [O] |
| `NSSpeechRecognitionUsageDescription` | present (wording: transcribe voice) | [O] |
| `NSDesktop/Documents/DownloadsFolderUsageDescription` | all three share one text: it reads the document you are viewing so it can answer about the whole file | [O] |
| No usage string for | Camera, Location, Contacts, Calendars, Reminders, Photos, AppleEvents, Notifications | [O] (absent from the plist) |
| Camera | The entitlement exists, but there is no usage string and no video capture path, so the camera is never requested on macOS. The `settings.camera`, `settings.location` and `settings.pictures` labels belong to the shared Windows privacy rows (`settings.windowsPrivacySettingsHeyclickys`) | [D] |
| Location | Only `libswiftCoreLocation` is weak-linked, for MapKit `CLLocationCoordinate2D`. No `CLLocationManager` is imported, so location is never requested | [O] imports, [D] |
| Notifications | No `UserNotifications` import, so the notification permission is never requested | [O]/[D] |
| Input Monitoring | No `IOHIDRequestAccess` or `IOHIDCheckAccess`. Hotkeys use `CGEventTapCreate` (`GlobalPushToTalkShortcutMonitor.globalEventTap` L152034; escape tap `com.humansongs.clicky.escape-interrupt-tap`) plus `NSEvent addGlobal/LocalMonitor`. The code treats a failed tap as an Accessibility problem: "Escape interrupt: couldn't create CGEvent tap (accessibility permission?)" L24313 | [O]/[D] |
| Full Disk Access | It is never requested. It appears only as the text of the Agents "Files & Folders" row (`agents.manageDesktopDocumentsDownloads`) | [O]/[D] |
| Login item | `SMAppService.mainAppService` (L161870), `clicky.loginItem.registrationSettled.v1`. This is not TCC, but it triggers macOS's "background item added" notice | [O] |

### 4.2 Permission inventory: what is requested, when, and how

| Permission | Request API (imported) | Status check | When it is requested | Deep link | Tag |
|---|---|---|---|---|---|
| Microphone | `+[AVCaptureDevice requestAccessForMediaType:completionHandler:]` (L163171), `requestMicrophonePermissionIfNeeded()` (L20460) | `authorizationStatusForMediaType:` (L159183), `AVAuthorizationStatus` | (a) The onboarding first-run flow, step 1 ("First, can I hear you?", `onboarding.firstCanIHear`, then the mic level meter). (b) Lazily on the first push-to-talk or dictation (`BuddyDictationManager: requesting initial permissions` L20444). Denied: `voice.microphonePermissionIsOff`, `dictation.microphonePermissionIsRequired` | `…preference.security?Privacy_Microphone` L20464 | [O] |
| Speech Recognition | `+[SFSpeechRecognizer requestAuthorization:]` (L163173), `requestSpeechRecognitionPermissionIfNeeded()` (L20461) | `SFSpeechRecognizerAuthorizationStatus` (L51) | Only when the active transcription path is Apple Speech (`requiresSpeechRecognitionPermission` L149245; `AppleSpeechTranscriptionSession`). It is **not** a step in the guided flow: `permissions.speechRecognitionStaysOn` says Speech "stays on the current fallback path". Denied: `dictation.speechRecognitionPermissionIs` | `…?Privacy_SpeechRecognition` L20463 | [O]/[D] |
| Accessibility | **No `AXIsProcessTrustedWithOptions` and no `kAXTrustedCheckOptionPrompt` import.** Only `AXIsProcessTrusted` is imported. The native one-time alert is therefore triggered indirectly, most likely by the first AX or `CGEventPost`/active event-tap use. The UI button "Show Accessibility Prompt" (`permissions.showAccessibilityPrompt`) exists, then the app opens Settings | `AXIsProcessTrusted`, polled by `accessibilityCheckTimer` (L151242) and on app reactivation (`permissionFlowAppDidBecomeActiveObserver`) | Onboarding step 2. Also on demand for: dictation insert (`dictation.enableAccessibilityForHeyclicky`; text injection falls back to the clipboard and logs `refused_accessibility_permission`), agent "drive" or take-over (": Accessibility isn't granted, so Clicky can't drive" L17936), and the Esc-interrupt tap | `…preference.security?Privacy_Accessibility` L28419 and the newer `com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility` L27162 | [O] (imports), [I] (trigger mechanism) |
| Screen Recording (`screenRecording`) | No `CGRequestScreenCaptureAccess` import. The prompt is raised by ScreenCaptureKit use: `SCShareableContent getShareableContentExcludingDesktopWindows:onScreenWindowsOnly:` (L160613) and `SCScreenshotManager captureImageWithFilter:` (L159426) | `CGPreflightScreenCaptureAccess` (imported) | Onboarding step 3 ("Let me see your screen", `onboarding.grantScreenCapture`). At runtime, a screen-aware turn without it is blocked: "Screen-aware interaction blocked: Screen Recording permission missing; opening Notch permission UI" (L24774), which opens the flow in `recovery` context. The model is then told the user was prompted (L25167) | `…?Privacy_ScreenCapture` L28420 and `com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture` L27161 | [O]/[D] |
| Screen Content (`screenContent`) | It verifies that ScreenCaptureKit can actually capture by taking a test screenshot ("Let HeyClicky take one test screenshot", `permissions.letHeyclickyTakeOne`). The status `waitingForPicker` and the strings "Pick a display to finish." / "Pick a display in the picker." (L16253) plus the picker mach-lookup suggest the macOS 15+ system content-sharing picker or a "screencaptureui" prompt may appear. `SCContentSharingPicker` itself is not imported | The test-capture result: "Screen content capture result width/height" L23398; failure: "Screen content permission request failed (source: …)" L23397 | Onboarding step 4 (the analytics field `includes_screen_content` L20739 shows it is optional or conditional). On failure: `permissions.iCouldntTakeATestScreenshot` | (uses the Screen Recording link) | [O]/[I] |
| Desktop / Documents / Downloads folders | There is no explicit API. TCC prompts when `ActiveDocument` reads the file the user is viewing (`contentsOfDirectoryAtPath:` / `isReadableFileAtPath:`) | Access denied is detected on read | Lazily, when the user asks about an open document. If it was denied earlier, the notch shows `NotchDocumentAccessSurface.givePermissionButton` ("Give permission", `notch.openSystemSettingsTo`) and the model is told "access to its folder was denied … A 'Give permission' prompt was just shown" (L24976). Limits come from `clicky.documentAccess.noticeShowCount.v1` and `clicky.documentAccess.noticeSuppressed.v1` ("permanently suppressed by the user") | `…?Privacy_FilesAndFolders` L24293 | [O] |
| Contacts, Calendars, Reminders, Photos | **Probe only, never requested by the app.** `CNContactStore`/`EKEventStore` use `authorizationStatusForEntityType:` (L159182); `PHPhotoLibrary` uses `authorizationStatusForAccessLevel:` (L159181). No `requestAccess…` selectors are present | Probes are timed and logged ("AgentPermissions: contacts/calendar/reminders/photos probe done in %.2fs" L20199–20207) | Only shown on Settings > Agents > "What agents can reach". The agents (harness or osascript) inherit the app's TCC identity, so the prompt appears when an agent first touches the data | `Privacy_Contacts`, `Privacy_Calendars`, `Privacy_Reminders`, `Privacy_Photos` L20201–20209 | [O] |
| Automation (AppleEvents) | Probed with `AEDeterminePermissionToAutomateTarget` (imported) plus `AECreateDesc`, per bundle id, with a timeout ("AgentPermissions: AE probe … status=%d in %.2fs", "AE probe timeout for" L20253–20259). The probe most likely runs without prompting (`askUserIfNeeded=false`), so the real prompt comes from the agent's own osascript calls | `automationStatus(forBundleID:)`, cache `AgentPermissionInspector.observedGrantedAutomationTargets` L20251–20252 | Settings > Agents page | `Privacy_Automation` L20261 | [O]/[I] |

**Automation targets probed** [O] (L20212–20249), as row id, app and bundle id:
- auto-notes: Notes (`com.apple.Notes`)
- auto-mail: Mail (`com.apple.mail`)
- auto-messages: Messages (`com.apple.iChat`)
- auto-music: Music (`com.apple.Music`)
- auto-safari: Safari
- auto-chrome: Google Chrome
- auto-finder: Finder (`com.apple.finder`)
- auto-system-events: System Events (`com.apple.systemevents`)
- auto-terminal: Terminal (`com.apple.Terminal`)
- auto-keynote, auto-pages, auto-numbers: Keynote, Pages, Numbers (`com.apple.iWork.*`)
- auto-textedit: TextEdit
- auto-preview: Preview

Each row's subtitle comes from an `agents.*` key, for example `agents.readAndSendEmail`, `agents.runCommandsInTerminal`, `agents.runUiScriptingAnd`, `agents.controlFinderWindowsAnd`, `agents.sendAndReadImessages` and `agents.playAndQueueMusic`.

### 4.3 Guided first-run flow (PermissionFlowCoordinator)

| Element | Detail | Tag |
|---|---|---|
| Source files | `HeyClicky/PermissionFlowCoordinator.swift` L27151, `CompanionManager+PermissionFlow.swift` L24773, `PermissionGuideAssistant.swift` L27175 | [O] |
| `PermissionKind` (ordered cases) | `microphone`, `accessibility`, `screenRecording`, `screenContent` (L153061–153063). Analytics `permission_category` takes `system`, `capture_readiness`, `screen_content` or `screen_recording` (L27152–27158) | [O] |
| `PermissionStatus` | `notDetermined`, `prompting`, `waitingInSettings`, `waitingForPicker`, `restartRequired`, `granted`, `denied` (L153064–153070) | [O] |
| `PermissionFlowEntryContext` | `firstRun` (onboarding) and `recovery` (opened later when a feature hits a missing grant) | [O] L153071–72 |
| `PermissionGuideStyle` | `dragToAllow` (drag the app icon into the System Settings list) and `callout` (point at the toggle) | [O] |
| `PermissionRequestTransition` | `alreadyGranted`, `promptedBySystem`, `openedSystemSettings`. This is what a driver's request returns | [O] |
| `PermissionSnapshot` | `hasAccessibilityPermission`, `hasScreenRecordingPermission`, `hasMicrophonePermission`, `hasScreenContentPermission`, `isRequestingScreenContent` | [O] L153078–82 |
| `PermissionStepState` (per row) | `kind`, `status`, `progressIndex`, `totalSteps`, `title`, `headline`, `body`, `footnote`, `heroAssetName` (`permission-{microphone,accessibility,screen-recording,screen-content}-hero` L27163–66), `primaryActionTitle`, `isPrimaryActionEnabled`, `usesFloatingGuide`. The progress label is `permissions.of` ("{i} of {n} · {title}") | [O] |
| Panel state | `PermissionPanelViewState{completedChips, activeCard}`, `PermissionPanelChipState{label}`, `PermissionPanelCardState{eyebrowText, explanation, privacyLine, showsSuccessTreatment}`. It renders in the notch (`NotchOnboardingCardSurface.permissionActiveCardBlock(_:)` and `.permissionPrimaryControl(for:)`) | [O] |
| Coordinator fields | `permissionSnapshot`, `runtimeStatuses`, `activeGuidePermissionKind`, `currentViewState`, `activeRequestID` | [O] L153055–59 |
| `PermissionDriver` (protocol, `$s9HeyClicky16PermissionDriverP` L130858) | Concrete type `ClosureBackedPermissionDriver{kind, usesFloatingGuide, currentStatusProvider, requestAction}`. `CompanionManager.makePermissionDrivers()` (L24776, lazy `permissionDrivers`) builds one driver per kind, wrapping the APIs in 4.2. The coordinator stays API-agnostic, which is a good clone seam | [O]/[D] |
| Copy | `PermissionCopyProvider` maps kind and status to text from the `permissions.*` table (91 keys) | [O]/[D] |
| Intro gate | `clicky.permissionIntro.acknowledged.v2` (`hasAcknowledgedPermissionIntro`) means the intro card was seen. `onboarding.needPermissionsToGet` | [O] L23290 |
| Persisted snapshot | `persistedPermissionSnapshot.{hasSnapshot,accessibility,screenRecording,microphone,screenContent}` (key enum `CompanionManager.PersistedPermissionSnapshotKey`). It shows the last-known state at launch until `hasCompletedInitialPermissionRefresh` | [O] L23295–99 |
| Legacy key | `com.learningbuddy.hasPreviouslyConfirmedScreenRecordingPermission` (WindowPositionManager; from the app's earlier "learning buddy" name) | [O] L28418 |
| Launch log | "HeyClicky start accessibility: … screen: … mic: … screenContent: … onboarded: …" | [O] L23365 |
| Native-prompt handoff | `PendingPermissionSystemPromptHandoff{permissionKind, sourceRectInScreenSpace, openButtonRevealDate, expirationDate, minimumSystemSettingsActivationSequenceNumber, didRequestSettingsPaneRetarget, settingsPaneRetargetRequestDate}` plus `permissionPromptHandoffTimer` and `workspaceApplicationActivationSequenceNumber`. After the native alert fires, the coordinator waits for System Settings (`com.apple.systempreferences` L23316) to become frontmost. Then it re-targets the exact pane and attaches the guide. If the alert is dismissed instead, the row switches to an "Open" button after `openButtonRevealDate` (`permissions.ifYouCloseThe`, `permissions.ifTheSystemAlert`) | [O] fields, [D] behaviour |
| Screen-content picker | `pendingScreenContentPickerSourceRectInScreenSpace`, `pendingScreenContentRequestResignActiveObserver`, `screenContentProbeActive` (suppresses nudges, L24345) | [O] |
| Restart | When Screen Recording flips on, the status becomes `restartRequired` and the UI shows "Quit & Reopen HeyClicky". The relaunch helper (L24766–68) is `/bin/sh -c 'attempt=0; while kill -0 "$1"; do …; [ "$attempt" -lt 300 ] || exit 1; sleep 0.1; done; exec /usr/bin/open "$2"' heyclicky-relaunch <pid> <bundle>`: it waits up to 30 s for the old PID to exit, then reopens the app. The flow resumes using the persisted snapshot. Accessibility needs no relaunch (`permissions.accessibilityShouldNotNeed`) | [O] |
| Analytics events | `permission_flow_shown`, `permission_step_shown`, `permission_native_prompt_triggered`, `permission_settings_opened`, `permission_floating_guide_shown`, `permission_guide_drag_started`, `permission_guide_drag_completed`, `permission_denied`, `permission_restart_required`, `permission_restart_tapped`, `permission_granted`, `permission_auto_probe_triggered` (`probe_source`), `core_permissions_granted`, `all_permissions_granted`, `permission_flow_completed`. Properties: `permission_step_index`, `permission_step_count`, `is_system_permission`, `required_permission_count`, `system_permissions` | [O] L20856–71, L20734–39 |
| Gating elsewhere | Nudges, greetings and suggestions are suppressed while `permissionsIncomplete` or `accessibilityMissing` (L24360–61): "Greeting trigger bail: onboarding/permissions not ready" | [O] |

**Per-kind step sequence** [D from the `permissions.*` copy]:

1. **Microphone**
   - Press "Allow Microphone" to trigger the native alert ("Click Allow in the Mac prompt").
   - Denied: "Open Microphone Settings", then "Turn HeyClicky on in the Microphone list", then "Reopen to check microphone access".
   - Ends with "Microphone is ready."
2. **Accessibility**
   - Press "Grant Accessibility" or "Show Accessibility Prompt".
   - The macOS alert appears; the user chooses Open System Settings.
   - The floating drag guide appears ("Drag me into the Accessibility list" / "Flip my toggle on"). The app polls until granted.
   - Ends with "Accessibility is ready."
3. **Screen Recording**
   - Press "Grant Screen Recording".
   - The guide attaches when the Screen & System Audio Recording pane comes forward.
   - The guide warns the user against the "System Audio Recording Only" list (`permissions.addAndEnableHeyclicky`, `permissions.dragIntoScreenSystem`).
   - The status reaches `restartRequired`, then "Quit & Reopen".
4. **Screen Content**
   - Press "Grant Access" to take a test screenshot. The system may ask once, or show the display picker ("Pick a display to finish").
   - Ends with "Screen content is ready", or "I couldn't take a test screenshot. Try again."

### 4.4 Floating guide (PermissionGuideAssistant family)

| Type | Role and members | Tag |
|---|---|---|
| `PermissionGuideAssistant` (protocol, `$s9HeyClicky24PermissionGuideAssistantP` L130859) | Callback surface: `onGuidePresented`, `onGuideSettled`, `onGuideDismissed`, `onDragStarted`, `onDragCompleted`. These feed the analytics events above | [O] L153126–30 |
| `PremiumPermissionGuideAssistant` (class) | Implementation. Fields: `guidePanel`, `viewModel`, `currentPermissionKind`, `currentGuideStyle`, `sourceRectInScreenSpace`, `trackingTimer`, `hasShownGuideForCurrentPermission`, `isGuideVisible`, `suppressGuideUntilDate`, `earliestGuideRevealDate`, `guideSettleDispatchWorkItem`, `guideHideDispatchWorkItem`, `isGuideAnimatingOut`, `visibilityGeneration`, `revealAnimationEndsAt`. It runs a timer that keeps re-locating the System Settings window and pins a small panel to it, revealing it with a delay and settle animation. It hides when Settings loses focus or the grant lands | [O] fields, [D] behaviour |
| `SystemSettingsWindowLocator`, `SettingsWindowCandidate{quartzFrame, quartzBounds, windowID, appKitFrame}`, `ScreenGeometryCandidate` | Finds the System Settings window through `CGWindowListCopyWindowInfo` (imported) and converts Quartz coordinates to AppKit coordinates | [O] types and fields, [D] the API |
| `SettingsWindowSnapshot` | `frame`, `visibleFrame`, `hasBlockingModal`, `blockingModalFrame` (for example the macOS "Quit & Reopen" sheet), `screenRecordingBoundary`, `screenRecordingWindowKey` | [O] L153116–21 |
| `PermissionGuideAnchorResolver` | Picks the anchor point (the list area or toggle) in the Settings window for the guide or coach | [O] name, [I] |
| `ScreenRecordingGuideBoundary`, `…Geometry`, `…Prober`, `…BoundaryTracker` | Screen Recording-specific helpers. They probe the Settings pane layout to find the boundary between the "Screen & System Audio Recording" list and the audio-only list, and track it as the user scrolls or resizes, so the drag target sits on the right list. This feeds `SettingsWindowSnapshot.screenRecordingBoundary` | [O] names (L5940–43), [I] mechanism |
| `PermissionGuidePanel` (NSPanel, file-private) | Hosts the strip | [O] |
| `PermissionGuideViewModel` | `permissionKind`, `guideStyle`, `isSettledOnSettingsWindow`, `overrideInstructionText` | [O] |
| `PermissionGuideStripView` | SwiftUI strip with `body`, `dragSourcePill` (the draggable "I'm HeyClicky — drag me into the list above" pill) and `microphoneCalloutPill`. State: `isHoveringDragSource`, `isArrowPulseExpanded`, `reduceMotion`, `colorScheme` | [O] symbols L5564–66 |
| `PermissionGuideDragSourceView` / `…Overlay` | An AppKit `NSView` that starts a real drag session (`mouseDownLocation`) using the app bundle's file URL. The user drops it into the TCC list in System Settings, which adds the app. The fallback is "reveal it in Finder and drag from there" (`permissions.theGuideWillStay`) | [O] fields and copy, [D] mechanism |
| Coach (cursor mascot) | `PermissionCoachPresentationState{permissionKind, text, showsBubble, anchorKind(settingsHelper or settingsLaunch), launchOriginInScreenSpace, neutralPointInScreenSpace, demonstrationStartPointInScreenSpace, targetPointInScreenSpace, motionStyle, autoDismissAfter}`. The overlay cursor is borrowed (`hasBorrowedOverlayForPermissionCoaching`, `overlay_hide:permission_coaching`) and plays the animation states `permissionGuidePoint`, `permissionGuideDrag`, `permissionGuideWait`, `permissionGuideSuccess` and `permissionGuideRecover` (L143254–58), pointing at the Settings button and acting out the drag | [O] |

### 4.5 Settings > Agents: "What agents can reach" (AgentPermissionInspector)

| Item | Detail | Tag |
|---|---|---|
| UI | `HomeSpaceAgentPermissionRow` (`permissionRow`, `__permissionRows`, `__isLoadingPermissionRows`), heading `settings.whatAgentsCanReach` with subtitle `settings.macosPermissionsHeyclickysAgents` ("…agents inherit. Tap one to review it in System Settings."). Each row shows granted or `settings.notGranted`; the empty state is `settings.nothingGrantedYet`; loading shows `settings.checkingPermissions` | [O] |
| Load | `currentRows()` = `dataRows()` + `automationRows()`, with per-probe timings (L20194–20207). It runs off the main thread [I] | [O] |
| Data rows | Contacts (`person.2`), Calendar, Reminders, Photos (`photo.on.rectangle.angled`), Files & Folders | [O] |
| Automation rows | The 14 targets in 4.2. Resolution state is `AgentPermissionInspector.AutomationProbeResolutionState`; a probe can time out, and granted targets are remembered in `observedGrantedAutomationTargets` | [O] |
| Tap action | Opens `x-apple.systempreferences:com.apple.preference.security?Privacy_<Contacts or Calendars or Reminders or Photos or FilesAndFolders or Automation>` | [O] L20211 |

### 4.6 Other permission-adjacent behaviour

| Item | Detail | Tag |
|---|---|---|
| tccutil | `/usr/bin/tccutil reset <service> com.humansongs.clicky` runs on the onboarding-reset path (next to `overlay_hide:onboarding_reset`; the error is "failed to run tccutil reset for"). This is a developer or debug reset | [O] L23376–77, [I] scope |
| Codex runtime | The JSON-RPC `item/permissions/requestApproval` (L22841) is the agent-level approval, not TCC | [O] |
| Browser | The Chrome extension install counts as browser permission (L21301). "Another browser permission request is open" | [O] |
| Screenshot compatibility | `ClickySystemWindowPickerMonitor` / `…Yield` watch `com.apple.screencaptureui` and hide the overlay while the system capture UI is up, unless "Show in screen recordings" is on | [O] L17616, L22634 |
| Diagnostics | Bug reports include `has_accessibility_permission`, `has_screen_recording_permission`, `has_screen_content_permission`, `has_microphone_permission` and `permissionFlowViewState` | [O] L22140–43 |

### 4.7 Clone notes [D]

- Model the flow as `PermissionKind × PermissionStatus` with injectable drivers, as `PermissionDriver` does.
- Use `AXIsProcessTrustedWithOptions(prompt:true)` and `CGRequestScreenCaptureAccess()` directly. This is simpler than the vendor's indirect triggers.
- Verify screen capture with a real `SCScreenshotManager` capture.
- Relaunch through a detached `sh` that waits on the PID and then runs `open`.
- For Agents rows, probe status only and never request: the agent's first use triggers the system prompt.
