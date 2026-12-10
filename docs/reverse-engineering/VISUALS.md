# HeyClicky 1.1.7: when and how visuals reach the screen

Static RE of `HeyClicky.app` 1.1.7 (macOS), for a clean-room functional clone. The vendor's prompts are paraphrased here, never copied. Identifiers and short log fragments are quoted only where they are load-bearing.

**Labels:** **[O]** observed (with a pointer) · **[D]** derived from several observations · **[I]** inferred (plausible, not proven).
**Pointers:** `S:<line>` = line in `hc_work/main_strings.txt`; `T:` = type in `hc_work/types.txt`; `E:`/`N:`/`P:` = `Resources/clicky-draw-engine.js` / `clicky-draw-native.js` / `clicky-draw-pieces.js` line; `L:` = key in `en.lproj/Localizable.strings`; `OSS:` = MIT open-source Clicky (`oss/clicky-main/leanring-buddy`).

---

## 0. Big picture

HeyClicky puts things on screen through three independent lanes:

| Lane | What the model emits | What the user sees | Status |
|---|---|---|---|
| **A. Drawing lane ("one brain")** | A streamed JavaScript program in ```` ```js ```` blocks: `step(n)`, `say("…")` and drawing calls (`ring`, `point`, `target`, `paper`, `photo`, `figure`…) | A full-screen transparent canvas painted with Core Animation, kept in step with the speech line by line. Click-wait rings, buttons, cards, 3D figures and next-step pills. | Current default for push-to-talk voice turns [D] (S:18406 `drawing_code`, S:18614 ```` ```js ````, S:18370 `say\(\s*("…")` regex, S:25609) |
| **B. Tag lane (realtime / "higher model")** | Inline tags in answer text: `[POINT:…]`, `[HIGHLIGHT:…]`, `[SHAPE:…]`, `[TARGET:…]`, `[HOVER:…]`, `[TYPE:…] <<< … >>>`, `[IMAGES:…]` | The blue cursor "actor" flies to the target, shows a label bubble, draws an annotation shape, arms a click target and runs a guided walkthrough. Response cards (images, places, stocks). | Kept for the OpenAI-Realtime full-voice path, guided walkthroughs and the legacy fallback [D] (S:23533–23552, S:25701, S:28178) |
| **C. App-driven surfaces** | Tool calls and state (jobs, agents, permissions, morning, drive consent) | The notch, the edge dock and deck, pinned cards, the morning deck, the permission guide, the take-over overlay and so on | Always on [O] |

The model never sends raw screen coordinates for lane C. In lanes A and B, coordinates are in **screenshot pixel space** (top-left origin), and the app maps them to the display (§2.3).

---

## 1. Every overlay and window surface

Window levels, masks and mouse behaviour: see **§1.1**.

### 1.0 Surface catalogue (what, trigger in, trigger out)

| Surface (types) | What it is | Appears when | Disappears when | Tag |
|---|---|---|---|---|
| **Notch window** (`NotchWindowManager`, `NotchRootView`, `NotchPresenter`, `NotchScreenInstance`, `NotchSystemOverlayCoordinator`) | A borderless panel at the top centre of each screen, around the hardware notch (or a virtual notch). It hosts every `Notch*Surface`. | Always present while HeyClicky runs and the user is signed in. Surfaces grow out of it. | It yields to system UI (Spotlight, Control Center, the screenshot UI) and to full-screen hosts (`FullscreenHostProbeSample`). It hides when visuals are suppressed (secure-commerce or system-capture compatibility mode). | [O] S:3035-3036, S:17613-17627; [D] yielding |
| `NotchActivitySurface` | Status strip: "Listening", "Thinking", "Working on it", "N Clickys working", agent face badges | A push-to-talk press, a turn in progress, or agents running | The turn ends or the agents go idle | [O] T:, L:`notch.listening`, `notch.thinking`, `notch.clickysWorking` |
| `NotchTextInputSurface` / `NotchTextResponseSurface` / `NotchHeyClickyPeekSurface` / `NotchHeyClickyChat*` | Typed composer, answer text, chat with a Clicky (agent), and an expanded reply | A click on the notch, the double-control shortcut, a typed turn, an agent reply, a drawing caption moved to text | Esc ("Back to the chat (esc)"), a click elsewhere, the notch folding | [O] S:17583-17599 (`opened_via`, `click_elsewhere`, `escape`, `drawing_caption`) |
| Toast surfaces: `NotchAgentSurface`, `NotchHandoffSurface`, `NotchMeetingCountdownSurface`, `NotchMicrophoneTroubleSurface`, `NotchMutedSpeakerVoiceReplySurface`, `NotchDictationClipboardSurface`, `NotchDictionaryLearnedSurface`, `NotchAppUpdatedSurface`, `NotchDocumentAccessSurface`, `NotchCreditsPlanChangeSurface`, `NotchUsageNudgeSurface`, `NotchVoiceOfferSurface`, `NotchSuggestionsFeedbackSurface`, `NotchIntegration{Connected,Suggestion}Surface`, `NotchSpotifyVoiceTipSurface`, `NotchSkillPinnedSurface`, `NotchSidecarLearningSuggestionSurface`, `NotchTutorialInviteSurface`, `NotchOnboardingCardSurface`, `NotchRestingMarkSurface`, `ClickyNotchUpdateSurface` | One-shot cards out of the notch. Kinds are enumerated in S:24420-24437: `spotifyTip, integrationConnected, integrationSuggestion, dictionaryWord, planChange, appUpdated, documentAccess, mutedSpeaker, dictationClipboard, microphoneTrouble, meetingCountdown, voiceOffer, suggestionsFeedback, usageNudge, clickyDrive, agentDone, agentNeedsYou` | The matching event: an agent finishes or needs you, a meeting is near, the mic is dead, the Mac is muted during a voice reply (reply copied to the clipboard), and so on | Auto-dismiss clock (`NotchAutoDismissClockButton`), a tap, or Esc | [O] S:24420-24455 |
| `NotchMorningSuggestionsSurface` (+ `MorningSuggestionsRolodex`, `MorningFloatingClicky`, `MorningClickyGreetingBeat`) | The morning greeting, plus the "today's ideas" invitation, spoken aloud | The first suitable moment of the day, gated by `MorningSuggestionsInvitationPolicy`. Held back for `quiet_context, post_onboarding_quiet_hour, text_response, screen_capture_mode, secure_commerce_mode, user_away, notch_busy, shown_on_another_device` | Dismissed, or "Show me" (opens the morning deck) | [O] S:24359-24410 |
| `ClickyDriveConsentNotchSurface` / `ClickyDriveNotchSurface` (`ClickyDriveNotchState`, `ClickyDriveNudgeShake`) | The drive consent card ("Want me to do it?", "Let HeyClicky drive"), then a live drive status ("HeyClicky is driving", the step text, "esc to stop") | A take-over is offered, or an agent asks for a `mac_step` (§5) | The take-over ends, is declined, or Esc is pressed | [O] T:, L:`drive.*`, S:17677 |
| **Cursor overlay** (`OverlayWindowManager`, `OverlayWindow`, `BlueCursorView`, `OverlayCursorStage*`, `OverlayCursorPerformanceController`, `CompanionActorRenderer`, `RenderServerCursorWaveform`, `RenderServerCursorThinkingDots`, `RenderServerGuidedTargetPulse`) | One full-screen transparent, click-through window per display (`overlaysByScreen`, `overlayWindowsByScreenID`). It draws the "Clicky" cursor character next to the real pointer: it follows the pointer, shows a waveform while listening and thinking dots while waiting, flies on a Bézier arc to targets, points, shows a speech bubble, then returns. | Overlay on (the cursor setting). It is rebuilt on display changes. | The user hides the cursor ("Hides the cursor and stops it from following you"), compatibility modes, or the screenshot UI | [O] S:5347-5397, S:27045-27048 (`overlay_hide:display_rebuild_suppressed`); OSS:`OverlayWindow.swift:14-31` |
| Cursor-adjacent bubbles (`CursorMessageBubbleView`, `CursorMessageBubbleWordRevealModifier`, `CursorAdjacentPanelPlacement(s)`, `streamedCursorBubble*`, `navigationBubble*`) | A word-by-word speech bubble beside the cursor. It carries the label of a pointed element, a streamed agent reply ("A job's reply streams in a bubble next to your cursor when it finishes"), and short status lines. Placement picks the side of the cursor with room. | A pointing flight reaches its target. An agent finishes (if `ClickyAgentCursorTextAnnouncementsEnabled`). A streamed text answer. | A timer, or the cursor flying home | [O] S:5365-5368, S:12408, S:150990 (`_detectedElementBubbleText`), ivars `_streamedCursorBubbleText` |
| Detached-cursor click panel (`DetachedCursorClickPanel`, `DetachedCursorClickCatcherView`, `DetachedClickAgainToStopPill`, `BlueCursorStopIconView`) | A small clickable panel riding on the cursor character when it is "detached" from the pointer (listening hands-free, or parked on a mark). Clicking it stops recording ("click again to stop recording"). | The cursor detaches (`cursor_detached*` analytics) | A click, auto-reattach | [O] S:5348-5353, S:27046, L:`notch.clickAgainToStop`; S:20918-20921 |
| **Annotation shapes** (`AnnotationShapeOverlayView`, `_annotationShapeOverlay`, `_retainedAnnotationShapeOverlays`, `_annotationHighlightDisplayFrame`) | Lane-B marks: highlight rect, line, arrow, circle, curve, polygon, drawn on the cursor overlay layer | `[HIGHLIGHT]`, `[SHAPE]` tags | Fade generation (`annotationDrawnMarksFadeGeneration`), a Space change (`annotationVisualsSuppressedAfterSpaceChange`), the walkthrough ending | [O] S:150990-151010 |
| **Screen-drawing canvas** (`ScreenDrawingCanvas`, `ScreenDrawingNativeEngine`, `ScreenDrawingNativePainter`, `ScreenDrawing3DStage`, `ScreenDrawingPenCursor`, `ScreenDrawingActionButtons`, `ScreenDrawingCardDragHandles`, `ScreenDrawingLiveCaption`/`NativeCaption`) | A full-screen transparent canvas window on one display. Marks are painted with Core Animation layers; 3D runs on a Metal stage. There is a pen cursor ("Clicky's pen") that travels to each mark. Separate small panels carry the action buttons (Clear, next-step pills, drawn `button()`s) and card drag handles. | A lane-A turn starts streaming (`beginStream`) | Clear button, Esc, a screen change (§2.5), a new turn's `startOver()`, `fadeAway()` (tour) | [O] S:19395-19470, N:641-760 |
| **Pinned cards** (`PinnedCardsPanel`, `PinnedCardsStackView`, `PinnedCardView`, `PinnedCardFlight`, `ScreenDrawingPinnedCardViewer`) | A stack of card snapshots on the side of the screen | The user presses "Pin to the side of the screen" on a drawing card. The card is captured from the canvas window and flies to the stack. | The user unpins or closes it. If the canvas window cannot be captured, nothing is pinned. | [O] S:19511-19512, S:19588-19594, L:`drawing.pinToTheSide` |
| **ResponseCardPanel** (`ResponseCardView`, `ResponseCardGallery*`, `StockWidget`, `PlaceCardView`, `TransparentResponseCardHostingView`) | A floating card beside the answer with an image gallery (Brave image search), a stock quote with sparkline, or place cards | The `[IMAGES:query]` tag in lane B, or `widgets` (`images`/`places`/`stock`) in the `/chat-tool-call` higher-model response | Dismissed, or a new turn | [O] S:28170-28182, S:25100-25104, S:25134 |
| **PlaceDetailPanel** (`PlaceDetailOverlay`, `PlaceSearchAPI`, `PlaceWidget`) | Detail sheet for one place: photos, rating, phone, website, directions | A click on a place card | Dismissed | [O] S:27176-27199 (`google_maps_url`, `phone_number`, `website_url`) |
| **Edge dock: shelf, rail and deck** (`ClickyEdgeShelfView`, `ClickyEdgeShelfRailEntry`, `ClickyEdgeDeck`, `ClickyEdgeDeckCard`, `ClickyEdgeStackInk*`, `ClickyTopArcDock`, `ClickyArcCard`) | Job and agent windows docked on the screen edge as a rail. Hovering fans out a deck of ink cards; arrow keys turn the deck. | Jobs exist and setup is done. Auto-presented when a job finishes, from the tour showcase, the pointer at the top edge while tucked, or the notch on Home. | Reasons are logged: `panel hidden: dock stopped / switched off / not shown / visuals suppressed`, the notch opened on another display, the pointer left the arc and the notch, a window's red button, job dismissed | [O] S:6978-7040 |
| **Morning deck** (`MorningDeckPanels`, `MorningDeckRoot`, `MorningDeckCard`, `MorningDeckHostingView`, `MorningDeckPanelAnchor`, `MorningClickyConstellation`) and the **morning paper** (`GoodMorningBrief`) | Suggestion cards spread over the screen "like index cards on a desk". The brain narrates them in 4 lines, boxing each card as it is mentioned. The morning paper is a drawing of the day's research. | "Show me" on the morning invitation, or `notch_read_it` | Choose, adjust, toss, or dismiss | [O] S:2424-2449, S:19990-19999, S:18085-18124, L:`notch.drawsThisMorningsPaper` |
| **Handoff region select** (`HandoffRegionSelectPanel`, `HandoffRegionSelectCanvasView`, `HandoffRegionSelectDimLayers`, `HandoffPostDragActionBarView`) + `HandoffIndicatorPanel` (`HandoffIndicatorChipView`) + `HandoffVoiceStopPanel` (`HandoffVoiceStopPillView`) | Dims the screen and lets the user drag a rectangle ("Drag to capture screenshot • Esc or right-click to cancel"). An action bar follows ("Pick an action below"). A chip shows "Handoff → {app}". A voice-stop pill shows while voice capture for the handoff runs. The result is delivered to the frontmost agent app (Terminal, Claude, Codex…) by paste and Return. | The handoff gesture (`optionClickPublisher`, `shiftOptionTapPublisher` [O names], [I] semantics) | Esc or right-click, a completed delivery | [O] S:26085-26120, L:`app.dragToCaptureScreenshot`, `app.pickAnActionBelow`, `notch.handoff` |
| **PermissionGuidePanel** (`PermissionGuideAssistant`, `PermissionGuideDragSourceView/Overlay`, `PermissionGuideStripView`, `PermissionFlowCoordinator`) | A floating helper next to System Settings with a draggable HeyClicky icon ("Drag me into Screen Recording"). The cursor overlay is borrowed for coaching poses (`permissionGuidePoint/Drag/Wait/Success/Recover`). | Onboarding or a recovery permission step opens System Settings | The permission is granted, or the step changes | [O] S:27151-27175, ivar `hasBorrowedOverlayForPermissionCoaching`, L:`permissions.dragMeIntoScreen` |
| **Onboarding / tour panels** (`OnboardingTutorialPanel` = `OnboardingTutorialWindow`, `PreSignInIntroPanel`, `IntroHatchFlightPanel`, `OnboardingSkipWinBackPanel`, `ClickyTourJobCards`/`ClickyTourJobCardView`, `DrawnOnboardingTour`, `OnboardingClickyDriveStepContent`) | A tutorial window with steps (mic check, dictation, "show me how you'd help", drive demo), an intro hatch flight, a win-back bubble on skip, and the drawn welcome tour on the real screen (lane A with `tourJob`/`tuckJobs`/`showNotch`/`fadeAway`/`nextQuestions`) | First run | Each step's completion. `fadeAway()` ends the drawn tour. The tour checks occlusion (`[tour-visibility] … buried`). | [O] S:26990-27010, S:18028-18070, P:504-522 |
| **Clicky ink note window** (`ClickyInkNoteStore`, `ClickyInkNotePages`, `ClickyInkLive`, `ClickyInkDeskView`, `ClickyInkSheetView`, `ClickyNoteWindowTitleBarHeightKey`, `ClickyInkEdgeNotes`) | Each agent ("Clicky") keeps a `note.md` that the app renders as hand-inked paper: title, pages, `{now}` step marker, objects such as sticky, ticket, receipt, chart and photo. It is shown on edge-deck ink cards and in a note window with its own title bar. Live patches stream in while the agent writes (`ClickyLiveNotesStreamPatches`). | An agent writes or updates its note, the user opens a job card, or "Show me" on a finished job | Closing the window, or the red button on an edge card | [O] S:9840-9876, S:7394; [I] window chrome |
| **Drawing replay window** (`ClickyDrawingWindowPanel`, `ClickyDrawingWindowView`, `ClickyDrawingSpokenCaption`, `ClickyDrawingVideoRecorder`, `ClickyDrawingSaveOfferView`) | Replays a saved drawing ("Play it in a window", "Play it full screen over your screen", "Play on a white board") and records it to video in Downloads | The user plays a lesson or drawing from Home or the chat | Closed | [O] S:2588-2604, L:`drawing.*` |
| **Take-over overlay** (`ClickyTakeOverOverlay`, `ClickyTakeOverController`, `ClickyTakeOverConsentCard/View`, `ClickyComputerMark`) | Visual frame while HeyClicky drives the Mac (§5) | A take-over starts | It ends, Esc, or the user takes over | [O] S:3082-3092, S:17860 |
| `ScreenAnnotationPanel` / `ScreenAnnotationOverlay` / `ScreenAnnotationCanvasView` (`ScreenAnnotationManager`) | The **user's own** ink while they hold the talk keys: circling, underlining or scribbling on the screen. It is summarised for the model, for example "the user circled the … area". | The pointer is dragged while the talk shortcut is held | Release, at the end of the turn | [O] S:28185-28203, S:16117, S:25633 |
| `PointerCursorView` / `PointerCursorNSView` / `IBeamCursorNSView` | **Not an overlay.** A design-system helper that sets the pointing-hand or I-beam NSCursor over HeyClicky's own buttons and fields. | n/a | n/a | [D] S:4779-4784 (sits among `DS*ButtonStyle` types) |
| Other panels | `PowerUpPanel`, `CreateSkillPanel`, `DictationAnnouncementPanel`, `AccountDeletionPanel`, `ClickyBillingPanel`, `AgentPaywallHUDWindow`, `CardHandlePanel`/`HandlePanel`/`ButtonPanel` (drag handles and buttons for drawing cards), `HeyClickyWindow` (the main chat and home window) | Their own flows | | [O] T: |

### 1.1 Window level, type and mouse behaviour

Recovered by static disassembly of the thin arm64 binary. It was built unoptimised, so constants are written out in full. Every `setLevel:`/`setStyleMask`-option/`setIgnoresMouseEvents:`/`setCollectionBehavior:` call site was found through its objc_msgSend selector stub and tied to a class through the class lookup or the source-file string nearby. Scripts are in `spec/b/levels/`. Values are those set **at creation**, plus the re-apply sites listed. Abbreviations: **NA** = styleMask 0x80 `[.borderless, .nonactivatingPanel]`. Collection bits: CJAS 1, moveToActive 2, transient 8, stationary 16, ignoresCycle 64, fullScreenPrimary 128, FSA 256. Every panel sets `hidesOnDeactivate=false` and `isOpaque=false` unless noted. Confidence **H** or **M** shows how firm the attribution is. Every row is [O] at the address level; the rows marked M are [D].

| Surface | Class | Level | Mask | ignoresMouse | Collection | Other | Conf |
|---|---|---|---|---|---|---|---|
| Cursor overlay | `OverlayWindow` (NSPanel subclass) | **1000** screenSaver | NA | **true** | 0x109 CJAS+transient+FSA | floating, no shadow, can't key or main | H |
| Detached-cursor click catcher | `DetachedCursorClickPanel` | 1000 | NA | false | 0x109 | can't key | H |
| User's own ink (talk-key gesture) | `ScreenAnnotationPanel` | 1000 | NA | true | 0x111 | can't key | H |
| **Screen-drawing canvas** | plain `NSPanel` | **999** (screenSaver−1). Later toggled to 25 or 999 by `ScreenDrawingCanvas` | NA | **true** (click-through; buttons live in their own panels) | 0x151 CJAS+stationary+FSA+ignoresCycle | `sharingType=.readOnly`, so the drawing shows up in screen captures | H values / M ownership |
| Drawing buttons (Clear, pills, `button()`) | `ButtonPanel` | copies the canvas's level, falls back to 999 | NA | not set (clickable) | 0x151 | can't key | H |
| Card drag handles | `HandlePanel` (×2, owned by the `CardHandlePanel` controller) | 999, or the host window's level | NA | false | 0x151 | acceptsMouseMoved | H |
| Pinned card flight | plain `NSPanel` | 999 | NA | true | — | | H |
| Pinned cards stack | `PinnedCardsPanel` | **3** floating | NA | not set | 0x141 CJAS+FSA+ignoresCycle | acceptsMouseMoved, can't key | H |
| Pinned card viewer | `ViewerPanel` | 4 | NA | not set | 0x151 | | H |
| Tour job cards | plain `NSPanel` | 999 | | | | | H |
| Drawing replay | `ClickyDrawingWindowPanel` | 4 | NA | not set | 0x111 | can key | H |
| Notch | `NotchPanel` (`NotchWindowManager`) | Not set at creation. `NotchSystemOverlayCoordinator` sets min(26, lowest registered surface − 1), default **26** (statusBar+1) | NA | not set | CJAS+(stationary or transient)+FSA+ignoresCycle | not movable; canKey follows an ivar; overrides `constrainFrameRect` | H creation / M level |
| Notch keyboard-focus helper | `NotchKeyboardFocusReleasePanel` | 25 (notch) or 3 (edge shelf) | NA | true | 0x151 | can key | H |
| Edge shelf (rail) | `ClickyEdgeShelfPanel` | **27** (statusBar+2) | NA | true at creation (toggled by hover logic [I]) | 0x149 CJAS+transient+FSA+ignoresCycle | canKey only for text entry | H |
| Edge shelf secondary | plain `NSPanel` | 25 | NA | set, value unresolved | 0x149 | | H |
| Edge deck | `ClickyEdgeDeck` | no window of its own: it is drawn inside the shelf panels [I] | | | | | L |
| Morning deck | plain `NSPanel` (`MorningDeckPanels`) | 25 | NA | not set | 0x151 | no shadow | H level / M owner |
| Response card | `ResponseCardPanel` | **25** statusBar | NA | false | 0x10A moveToActive+transient+FSA | shadow, movable by background, can key | H |
| Place detail | `PlaceDetailPanel` | 25 | NA | false | 0x10A | shadow, movable, can key | H |
| Handoff region select | `HandoffRegionSelectPanel` | **8** modalPanel | 0 borderless (activating) | false | 0x111 | no shadow, can key | H / M mask |
| Handoff chip, voice-stop pill | `HandoffIndicatorPanel`, `HandoffVoiceStopPanel` | 3 | NA | not set | 0x111 | floating, can key | H |
| Permission guide | `PermissionGuidePanel` | 3 | NA | false | 0x102 | floating, can't key | H / M collection |
| Onboarding tutorial window | `OnboardingTutorialPanel` | 0 normal | borderless (activating) | not set | 0x100 FSA | shadow, movable by background, key and main | M |
| Pre-sign-in intro | `PreSignInIntroPanel` | 0 | borderless | not set | 0x100 | key and main | H mask / M level |
| Intro hatch flight | `IntroHatchFlightPanel` | **102** overlay | NA | true | 0x141 | | H |
| Skip win-back bubble | `OnboardingSkipWinBackPanel` | copies another window's level | NA | not set | 0x100 | becomesKeyOnlyIfNeeded | H |
| Power-ups, create skill | `PowerUpPanel` | 0 | borderless | not set | 0x100 | key and main | M |
| Dictation announcement | `DictationAnnouncementPanel` | 0 | titled+fullSizeContentView | not set | 0x100 | transparent titlebar | M |
| **Take-over overlay** | plain `NSPanel` | `CGWindowLevelForKey(kCGOverlayWindowLevelKey)` = **102** | NA | **true** | 0x151 | no shadow | H |
| Main window | `HeyClickyWindow` (NSWindow) | normal | titled, closable, miniaturizable, resizable, fullSizeContent | — | fullScreenPrimary | | H |
| Clicky ink note window | none found: no panel creation or `setLevel` in the Ink files. Probably a SwiftUI window or the main window at normal level [I] | | | | | | L |
| Others | `OneBrainStatsHUD` 25, click-through, **sharingType .none** (hidden from capture). `ClickyUsageCardPopover` 28. `HeyClickyWindowOpeningFlight` 102, click-through. `CodexLaunchFlight` 101. Lesson printer 999, click-through. `SuggestionsTablePanel` 999. Paywall and Billing panels 25, floating. | | | | | | H |

Pattern [D]:
- Pure visual effects (cursor, user ink, flights, take-over frame) are non-activating and click-through, at 1000 or 102.
- The drawing canvas sits at 999, just under the cursor, and is click-through. Its interactive pieces (buttons, handles) are separate tiny non-activating panels at the same level.
- The notch and dock live around statusBar (25–28).
- Cards the user reads or drags (response, place, pinned) are 3–25 and non-activating, but can become key for text entry.
- Onboarding windows are ordinary activating panels at normal level.
- No surface ever calls `setStyleMask:` after init.

---

## 2. The model→visual protocol

### 2.1 What in the model output causes drawing

**Lane A (drawing program)** [O]/[D]
- The one-brain turn (`POST /brain/turn`, S:17679) streams back SSE-like `data:` events (`meta`, `say(`, `tool_call(s)`, `computer_calls`, `search_record`, `turn_token`; S:18508-18533). The answer text holds ```` ```js ```` blocks (S:18614; the prompts ask for "ONE ```js block", S:19999, S:24503).
- The app runs the JS through `clickyCanvas.feed({code, done})` and pulls spoken lines out with the regex `say\(\s*("…")` (S:18370). Speech and drawing therefore come from the **same program**. The `say()` texts go to the "mouth", a separate TTS realtime session (`one_brain_mouth`, `gpt-realtime-2.1-mini`, S:18371; `GeminiMouthProtocol` S:26078). Lines can be written ahead ("wrote N line(s) ahead", S:18555).
- The app also parses program-level directives with regexes: `onScreen(` (choose the display), `\btask\(\s*"…"` (walkthrough name), `\bwaitForUser\s*\(`, `startOver(` (S:25389-25393). Drawing directives that act on the Mac or the app are host actions (`typeText`, `copyText`, `openPage`, `button`, `handOff`, `askNext`, `nextQuestions`, `tourJob`, `tuckJobs`, `showNotch`, `fadeAway`, `pillsOff/On`, `sfx`, `target`/`hover`). The pieces turn them into invisible marks with a `role` (N:582-587). The canvas's `feed()` returns them as `actions[]`, and the app runs each when its beat's line is heard (S:25438-25470 "typeText in beat … skipped", "click target in beat …").
- Each pass returns `analysis` = `{lines, actions[{role,x,y,r,box,label,text,line,i}], marks, inked, picture, firstLine, error, warnings, pointingLines, cardLines}` (N:571-628). `inked==0` means "said only". `picture` means there is a card or a sketch of 3 or more strokes, which is kept in chat and survives scrolls. `pointingLines` and `cardLines` decide what survives a screen change.
- The **voice-only realtime path** can also invoke the drawing lane. The realtime model calls a tool, the canvas then draws and speaks by itself, and the realtime model is told to stay silent ("HeyClicky is drawing this … speaking it line by line itself", S:24876). Results come back as `[clicky drawing] …` context notes for the next turn (S:25410-25423, S:25440-25455). `tutorial_draw_on_screen` is the onboarding variant (S:25078).

**Lane B (inline tags)** [O]
| Tag | Grammar (paraphrased from regexes) | Effect |
|---|---|---|
| `[POINT:x,y:label:screenN]` / `[POINT:none]` | Trailing tag at the end of the answer, x and y as ints, optional label and screen (S:25700; same as OSS:`CompanionManager.swift:786`) | The cursor flies to the point, shows the label bubble, then returns |
| `[HIGHLIGHT:x,y,w,h:label(:screen N)]` | Numbers, then label, then optional screen (S:23533-23551) | A highlight rectangle on the work area |
| `[SHAPE:(line\|arrow\|circle\|curve\|polygon):x,y;x,y…:label(:screen N)]` | Point list separated by `;` (S:23541) | A drawn annotation shape |
| `[TARGET:x,y,r:label]` / `[HOVER:x,y,r:label]` | Centre and radius (S:23584 example `[TARGET:120,210,40:add modifier]`) | Arms a **guided click target** or hover target, then auto-continues (§4.3) |
| `[TYPE:x,y(:label)(:screenN)] <<<\n text \n>>>` | S:25718 | Focuses the field at x,y and inserts the text |
| `[IMAGES:query]` | S:28178 | Brave image search, then a ResponseCard gallery |

Prompt rules (paraphrase, S:23584): emit exactly one visual tag, tag first. Use `TARGET`/`HOVER` only for a single immediate action the app can observe (a click, focus, commit, or hover reveal). Don't fake a target for manual work such as typing, dragging, sliders or trimming: use `HIGHLIGHT` + `POINT` + `SHAPE:arrow/curve` and ask the user to say "continue". Don't re-target an opener or toggle that is already open. With 0 remaining rounds, emit no target.

**Agent-side blocks (not drawn, but they trigger visuals)** [O] S:23006: `<COMPUTER_USE_REQUEST>`, `<WAIT_FOR>{step,page,done_when_url_contains}</WAIT_FOR>`, `<SUMMARY>`, `<NEXT_ACTIONS>`, `<DONE_TITLE>`, `<ARTIFACTS>`, `<ROUTINE>`, `<LEARNED>`, `<ANSWER>`. These come from background Codex agents. COMPUTER_USE_REQUEST leads to the drive consent card (§5). WAIT_FOR shows a "user step" card and watches the browser URL (S:7220).

There is no literal `draw_on_screen` tool in the binary. The only match is `tutorial_draw_on_screen` [O]. The general drawing-lane tool schema is served by the Worker, not bundled [I].

### 2.2 Streaming draw programs (`clickyCanvas`, N:641-939) [O]
- `setPieces(source)` installs Clicky's pieces (P:) once. They are prepended to every program and run in a `with(api)` scope.
- `beginStream({w, h, width, subtitles, ink})` clears the canvas, sets the ink colour (the user's cursor colour) and the scale (§2.3), and opens an engine `live()` session with `pace:'speech', speech:'external'` and screen pacing `{minPace .8, maxSlow 1.4, sequential, maxSpread 1.25, rushPace .1}` (N:360, N:644-657). The app logs `beginStream opened= canvas= display= scale=` (S:19447).
- `feed({code, done})` is called on every streamed chunk. Only **complete statements** run (`statementScanner`). A syntax error in an unfinished tail is treated as "wait for more". Each new statement runs once, incrementally. `done:true` releases all pending buttons.
- `line(k)` is called when spoken line k starts. `lineLength(k, s)` is called once its audio length is known. `finish()` closes the last line. `now()`, `isFinished()` and `timeline()` serve debugging and the HUD.
- `continueStream({subtitles})` is used for a follow-up turn on a drawing that is still on screen. It keeps the drawing, drops marks still waiting for their line (the user interrupted), cuts an unfinished statement, and returns `{firstLine, marks, code}` where code ends in `__turn(n, keep)`. New `feed()` calls then take only the new turn's code. If it fails, the next drawing starts fresh (S:19461).
- `state()` returns the parts list (ids `p1…`, boxes, what was said) for the model's next turn, so the model can edit the existing card (`recolor/move/erase/…`, E:995-1012).
- `renderWhole({w,h,width,code,ink})` draws a whole program at once on the engine's schedule, for lab and self-test use.
- A built-in self-test program draws a circle with rays, a tag, a sticky and an arrow (S:19361-19367).
- Native bridge `__host.*`: `now, schedule, cancel, log, caption, buttonReady, markSound, inkFor, busyFor, lumFor, textWidth, textBox, pathLength, pathPoint, pathBox, shape3d, figuresFloat` (N: grep). After every call the app drains render records (`__drainRender`), meaning element adds, removes and animations, and paints them with Core Animation (N:1-15, N:288-300).

### 2.3 Coordinate mapping
- **Canvas units = screenshot pixels** (about 1280 wide; P:39). `useCanvasScale(w, width)` sets `__canvasUnitPoints = width/w` (display points per canvas unit), N:389-391. Pieces size screen marks in **points** via `__pt(v) = v/__canvasUnitPoints` (pen 3.5pt, glow 12pt, pill text 12pt), so they look the same on every display [O] P:38-55.
- The app maps canvas to the display: display-local x = u·(displayW/shotW), y = displayH − v·(displayH/shotH), plus the display's origin, converted to AppKit global coordinates. Clamp first. [O] OSS:`CompanionManager.swift:647-675`; the same capture labels exist in 1.1.7, S:25799-25800 ("cursor is on this screen (primary focus)" / "secondary screen").
- **Multiple displays:** every display is captured and labelled. The cursor's display is listed first and is the default. In lane B a `:screenN` suffix picks the display. In lane A `onScreen(n)` (first line only) picks it, and the app moves the canvas ("the program drew on display N: moving the drawing there", S:25394-25396). The canvas holds one display at a time [D].
- **ElementLocationDetector** (vision fallback) maps Anthropic computer-use coordinates from the resized image back to display-local AppKit coordinates (§4.2).
- **Scroll following** (`ScreenDrawingScrollFollower`, `ScreenDrawingScrollWatcher`, `ScreenDrawingScrollTracker`, `ScreenDrawingScrollMotion`) [O] S:19615-19660:
  - While a drawing is up, the app watches the display with a ScreenCaptureKit stream ("scroll follow: watching the display at …"). It measures how the page moved between frames by edge matching. It separates "the page" from "a thing over the page" (sticky headers), detects two moving parts, repeating pages, videos ("what differs … keeps changing by itself (a video)"), and drags of whole windows.
  - It reports to the canvas through `scrollScreen({id, x, y, region, lost, sx, sy})` (marks on that area's page move), `scrollShift({x,y})` (how far a screenshot spot moved, used by the app's own click targets and type fields: `followsPageForPointer`, `GuidedClickTargetScroll`), `setTurnScrollBase`, `resetScrollAreas`, and `forgetScrollArea` (N:764-800).
  - Marks scrolled out of reach hide and return when the page is found again (S:19475-19480).
  - It stops watching after a long time with no scroll, and immediately when no mark rides the page ("nothing on screen scrolls with the page: the display is no longer watched").

### 2.4 Sync with speech (caption, say, step)
- **Program structure** [O] E:271-300, E:1405-1430: `step(n)` sets the current step. `say(s)` records a spoken line at the current mark index. Every stroke after a `say()`, up to the next one, belongs to that line. Strokes in a step that come before its first `say()` attach to that `say()`.
- **Pacing** [O] E:1405-1430: a line's strokes wait until the line starts, then spread across its spoken duration. Each line may speed its strokes up by a bounded amount (minPace) or slow them down (maxSlow). A late or crowded line hurries (rushPace). The gaps between strokes stretch at most up to maxSpread, and spare time becomes a rest at the end of the line. Line times come from the host: `line(k)` is the start and `lineLength` the end. `finishNow()` draws everything left at once (barge-in or end).
- **Buttons** appear only after everything their beat draws is on screen (N:430-440 → `__host.buttonReady(markIndex, seconds)`).
- **Captions:** `ScreenDrawingLiveCaption` / `NativeCaption` draw a subtitle or caption chip. In debug mode the subtitle shows `beat k of N · heard s / len s` with per-statement chips (N:555-568 → `__host.caption`). The user settings `ClickyScreenDrawingSubtitles`, `ClickyScreenDrawingVoiceCaptions`, `ClickyScreenDrawingSounds` and `ClickyScreenDrawingPenSounds` control these (S:19563-19566).
- **Sound** (`ScreenDrawingSoundPlayer`): a texture per stroke (felt, pencil, handwriting, eraser) follows the pen speed. There are accent sounds for cards, pills, buttons, targets, typing and 3D parts, plus `sfx()` (`ding, nope, stamp, tada, sparkle, whoosh, boing`) (N:465-475, S:19685-19703, P:537-540).
- **Pen cursor** (`ScreenDrawingPenCursor`, `ScreenDrawingPenFollower`): a visible pen travels to each mark as it is drawn (`penTurn`) [O] S:19322-19325, S:19574.
- **Lane B sync** (`[walkthrough-sync] init beatFractions= drawLead= … release threshold= at playbackFraction=`, S:24895-24898). Guided marks are released as a fraction of TTS playback, with a lead [O]. The realtime voice is told to speak only the instruction after the visual has rendered (S:24943).
- Turn timing metrics: `release_to_transcript_ms, transcript_to_request_ms, request_to_headers_ms, headers_to_first_token_ms, first_token_to_first_line_ms, release_to_first_line_ms` (S:18344-18350).

### 2.5 How a drawing is cleared [O]
- **User:** the Clear button on the canvas, or Esc ("Take the drawing off the screen (or press Escape)", L:`drawing.takeTheDrawingOff`). `EscapeInterrupt` is a CGEvent tap that stops speech, cancels tasks and clears (S:24316-24329).
- **Card controls:** a card window's red button (`closeCard`), full screen (`zoomCard`), drag (`moveCard`), pin, download (S:19500-19530, N:807-850).
- **Model:** `startOver()` un-draws everything already on the card (E:1008-1009). The model's restart clears the screen drawing (S:25397). Edits can erase (`erase(id)`).
- **Screen change** (`ScreenDrawingStaleWatch`). Triggers are logged as: the window closed, the screen changed, another window came in front, the window under it closed or moved, the user switched Spaces, switched apps, scrolled or clicked (S:25476-25485).
  - If the change comes **while the answer is still being told**, `dropPointing()` erases only the screen-pointing marks, and the app continues only with lines that still make sense ("stopping before line …: it points at a screen that changed").
  - If it comes **after** the answer, `keepNotesOnly()` keeps cards (paper, stickies, photos, 3D) and drops pointers; if nothing is kept, the whole canvas clears (N:744-760, S:19463-19470).
  - Scrolls are followed rather than cleared (§2.3).
  - Clicks are ignored while the macOS screenshot UI is up (S:19711).
- **End of answer** with nothing left on a changed screen: clear (S:19481). An answer that inked nothing gets no Clear button ("not a drawing, no Clear", S:19459).
- **Tour:** `fadeAway()` fades the whole drawing and closes the notch (P:516).
- **New turn:** `continueStream` keeps the drawing and earlier next-question buttons, or `beginStream` clears (S:19463-19466).
- **Default persistence:** a finished drawing stays until it is cleared or the screen changes. The model is told this in a context note (S:25413-25414).

---

## 3. Drawing API reference (signatures only)

### 3.1 Engine core (`clicky-draw-engine.js` 1.6, `api` object E:271-1015)
- Math: `W, H, PI, sin…cbrt, floor, ceil, …, range(n), lerp(a,b,t), polar(cx,cy,r,a), add(a,b), sub(a,b), mul(a,k), mid(a,b), along(a,b,t), dist(a,b), angle(a,b), perp(a,b), rotate(p,c,a)`. `random` is seeded, so the same program always draws the same picture.
- Speech and structure: `step(n)`, `say(text)`, `seen(text)` and `noted(text)` (memory hints that draw nothing), `__turn(n, keep)` (host-written).
- Marks (each takes options `o`): `line(pts,o)`, `curve(pts,o)`, `circle(x,y,r,o)`, `ellipse(x,y,rx,ry,o)`, `rect(x,y,w,h,o)`, `poly(pts,o)`, `path(d,o)`, `text(x,y,text,o)` (markdown links become clickable), `arrow(pts,o)`, `highlight(x,y,w,h,o)` or `highlight(id,color)`, `dot(x,y,r,o)`, `image(x,y,w,h,{query})` (real photo found by the app), `__window(x,y,w,h,o)` (app-painted mini window), `molecule(smiles,x,y,w,h,o)`.
- Common options [D]: `tone` (named palette `ink, white, grey, butter, sun, orange, peach, coral, red, pink, lilac, violet, sky, blue, mint, leaf, brown, tan, cream` or a hex), `size`, `fill`, `fillAlpha`, `dash`, `dashGap`, `taper`, `glow`, `wobble`, `smooth`, `outline`, `head`, `headAngle`, `anchor`, `fit`, `role`, `label`.
- Pieces with anchors: `graph(x,y,w,h,{x:[lo,hi], y:[lo,hi], xTicks, yTicks, ticks, grid, tone})` returns an object with `at(u)` and similar helpers. `timeline(x,y,w,events,o)` takes events as `[date,label,show]` or `{date,label,show}` and returns `{marks, events, at, slot(i), start, end}`.
- 3D: `scene3d(x,y,w,h,build,o)`, `figure(x,y,w,h,o)` (or `figure({…})` placed with defaults). Builder parts: `sphere, box, cylinder, cone, torus, ring, capsule (op), tube(points,op), lathe(profile,op), extrude(d,op), surface(fn,op), group(fn,op), camera(op), label(point,text,op), build(fn,op), part(id)`. Motion: `tick((t,dt)=>…)`, `readout({…})`, `move(part,{to,rot,secs})`, `view({turn,tilt,zoom,spin})`. Geometry is built by `clicky-three-parts.js` (`clickyThreeBuild(kind, recipeJSON)` → typed arrays) on three.js 0.186.1 in a separate JSContext and drawn by a Metal stage (`ScreenDrawing3DStage`). 3D is disabled on Macs that can't run it ("never call figure() or scene3d()", S:18374).
- Live edits (1.6): `erase(id)`, `recolor(id,c)`, `restyle(id,o)`, `move(id,dx,dy)`, `moveTo(id,x,y)`, `scale(id,k)`, `highlight(id,color)`, `startOver()`. Each edit is paced like a stroke under its `say()`. Session-level calls (host-side): `L.edit({op})`, `L.pause()`, `L.resume()`, `L.settle()`, `L.finishNow()`, `L.state()`, `L.placed`.
- Exports: `ClickyDraw = {render, live, runCode, statementEnds, statementScanner, Stream, Pacer, Layout, layoutMarks, setPen, Session, describe, stateText, markBox, pointsAtScreen, isCardMark, onCardTest, TONES, …}` (E:3578).

### 3.2 Clicky's pieces (`clicky-draw-pieces.js`, P:)
Screen-marking look: the user's cursor colour (`__clickyInk`, default blue) with a soft glow, pills with white words, numbered badges, dashed frames.
- Metadata (draw nothing): `lessonTitle(text)`, `plan(text)`, `task(label)`, `waitForUser()`, `onScreen(n)`.
- Pointing at real things: `label(x,y,text)` / `tag(x,y,text)`, `point(x,y,label)`, `target(x,y,w,h,label)` / `target(x,y,r,label)`, `hover(…)` (same forms; with `__hostDrawsPointers` the app draws the click-wait ring and waits), `frame(x,y,w,h,label,{r})` (the app drags it open like a marquee), `ring(x,y,w,h,label,{r})`, `ink(pts,{arrow,curve,label})`, `inkCircle(x,y,r,o)`, `spotlight(x,y,w,h)`.
- Teaching on content: `write(x,y,text)`, `num(x,y,n)`, `underline(x,y,w)`, `connect(a,b,{label})`, `trace(pts,{straight,fill,label})`, `check(x,y)`, `cross(x,y)`, `strike(x,y,w)`, `scroll(x,y,dir,label)`, `cheer(x,y,face)`.
- Pictures and cards: `photo(x,y,w,h,query,caption,{tilt,web,from,subtitle})`, `tie(from,to,{bend})`, `source(x,y,domain,words,{size})`, `sources(x,y,list,{size,maxWidth})`, `sticky(x,y,text,color,{size,tilt})`, `receipt(x,y,title,items)`, `clipping(x,y,w,title,body,source)`, `legend(x,y,items,{size})`, `paper(x,y,w,h,{title,heading,subtitle,board})` → writing area, `jobTicket(x,y,{title,steps,time,photo,web,icon,color,button,handOff})`, `dreamMedal(x,y,big,{caption})`.
- Host actions (run when their line is heard): `typeText(x,y,text)` (never presses Return; falls back to the clipboard for secure fields), `copyText(text)`, `openPage(url)` (last beat only), `button(x,y,text,action)` / `button(photoOrBox,text,action)` where action is `{open}|{copy}|{ask}|{handOff}`, `handOff({task,label,clicky|newClicky})`, `askNext([[text,ask],[text,task,'job']])` (up to 3 pills under Clear), `pillsOff()`, `pillsOn()`, `sfx(name)`.
- Tour only: `tourJob({…})`, `tuckJobs()`, `showNotch({apps})`, `fadeAway()`, `nextQuestions([[text,plan]…])`.

### 3.3 Canvas host API: see §2.2 (`clickyCanvas.*`).

---

## 4. Element-location pipeline

### 4.1 Primary: the model looks at the screenshot [D]
Both lanes get one JPEG per display with its pixel size in the label. The model writes coordinates in screenshot pixels (lane B tags, lane A piece arguments). This is the main grounding path. No separate detector call happens for a normal turn [D] (S:25797-25800; OSS).

### 4.2 `ElementLocationDetector`: vision fallback through Anthropic computer use [O] S:26029-26060
1. Choose the computer-use resolution closest to the display's aspect ratio (1024×768, 1280×800 or 1366×768 in OSS) and resize the screenshot ("display is … (ratio …) using Computer Use resolution …").
2. Send a Messages request with the `computer_20251124` tool, `anthropic-beta: computer-use-2025-11-24`, `display_width_px` and `display_height_px`, and the user's question. The instruction (paraphrase): if a specific UI element answers the question, click it; if the question is conceptual, reply "no specific element".
3. Read the `tool_use` `coordinate`, scale it back to display points, flip y, and offset to AppKit global coordinates ("mapped (…) in … display-local AppKit coords").
4. "no specific element detected (conceptual question)" means no pointing.
In 1.1.7 it is still compiled in. The analytics `element_pointed` and `point_none` (S:20916, S:25769) show it, or the POINT tag, drives the cursor flight [I: probably legacy or fallback].

### 4.3 `GuidedClickTarget`: arming, snapping and following [O] S:23520-23600, S:151004-151024
- A `[TARGET]`/`[HOVER]` tag (lane B) or a `target()`/`hover()` action (lane A) becomes a GuidedClickTarget: centre, radius or box, label, display.
- **Snapping to a real control** uses AX. The app hit-tests near the model's point for an actionable element (roles `AXButton, AXMenuItem, AXPopUpButton, AXSearchField, AXLink, AXMenuButton, AXRadioButton, AXTab, AXDisclosureTriangle, AXToolbarButton, AXSwitch, AXMenuBarItem…`, S:17733-17744, S:19713-19725). It logs either "snapped to the control … from the model's …" or "kept the model's box, no control found (N ms)".
- **Visuals:** a pulsing ring (`GuidedTargetPulseLayers`, `RenderServerGuidedTargetPulse`). The blue cursor parks at the mark (`isParkedAtAnnotationMark`). A name pill appears (the same gel pill as `label()`).
- **Following:** `guidedClickTargetPagePositionsAtItsSpot`, `GuidedClickTargetScroll` and `GuidedClickTargetFollowingItsPage` keep the ring on its page through scrolls by way of the scroll follower.
- **Completion:** a mouse-down inside the target ("clicked inside the active target"), or a hover rest within a dwell radius ("rested/hovered on the active hover target"). The app then waits for the screen to settle (samples, with a cap), recaptures, and sends a `guided_click_follow_up` request with `session_goal`, `prior_instruction`, `target_label`, `completed_steps`, `user_acted_while_waiting`, and remaining rounds (`guidedMaxRounds`). A click elsewhere ends the guide quietly and the cursor stays parked. Ignoring the target leads to an idle timeout. Analytics: `annotation_target_armed/completed/missed/idle_timeout` (S:21038-21044).

### 4.4 `AnnotationAccessibilityHarvester` (AX tree for user-marked regions) [O] S:3921-3923, S:20263-20283
When the user circles or highlights part of the screen while talking (§1 `ScreenAnnotation*`), the harvester walks AX (`AXWindows`, `AXChildren`, `AXParent`, `AXFrame`, text ranges `AXRangeForPosition`, `AXStringForRange`, `AXURL`) for elements inside that region. It returns `HarvestedElement`s: role words (button, menu item, table cell, heading, checkbox, text field…), values and link URLs. These go to the model as "Accessibility data inside the highlighted region (use these exact strings/URLs…)" plus `annotation_elements` and `annotation_gesture` fields (S:25154-25158). This is **AX for reading what the user meant**, not for locating the model's targets.

### 4.5 Summary
**Vision** (the screenshot read by the main model, with the computer-use detector as fallback) finds what to point at. **AX** then snaps targets onto real controls, reads user-circled regions, finds focused text fields for typing and dictation, and supports the drive (`ClickyDriveAX`) [D].

---

## 5. "Computer driving": HeyClicky controls the Mac

### 5.1 What it is [O]
- **Take-over:** the one-brain model drives the user's screen with a `computer` tool in OpenAI Responses computer-use style. Actions are `click`, `double_click`, `triple_click`, `drag`, `keypress`, `type`, `scroll` (`scroll_y`), `mouse_move`, `mouse_down`, `mouse_up`, `hold_key`, `wait`, `cursor_position`, and `zoom` with region `[x1,y1,x2,y2]`. Results come back as `computer_call_output` with screenshots, and `pending_safety_checks` is honoured (S:17793-17830, S:18580-18625). Control tools are `offer_screen_takeover`, `start_screen_takeover` and `end_screen_takeover` (S:17745-17747).
- **`mac_step`:** a local-MCP tool for background Codex agents. It covers one on-screen step that only the Mac's UI can do. Its fields are `step` (1-2 sentences), a short label of 3-8 words for the card, and a purpose phrase (S:21287-21292). The agent ends its turn with `<COMPUTER_USE_REQUEST>…</COMPUTER_USE_REQUEST>` and waits. HeyClicky continues the agent's thread with the outcome, using `/continue-after-computer-use-consent` (S:23942) and `ClickyMacStepWaiters`.
- **`CodexComputerUseActivity`:** tracks Codex tool calls whose names match a computer-use MCP server (`mcp__computer-use__…`, `computer_use.` and similar; tools `check_permissions, get_agent_cursor_state, get_screen_size, get_window_state, launch_app, list_apps, list_windows, press_key, right_click, scroll, set_agent_cursor_enabled/motion/style, set_value, type_text`, S:22942-22978). It feeds `used_computer_use` and `computer_use_tool_names` analytics and the activity UI [O]. That it shows an "agent cursor" is [I].

### 5.2 Consent flow [O]
1. The model must offer first. `start_screen_takeover` without a yes is refused, and a consent card is shown instead ("Offer first … take over only after their yes", S:17764, S:17767-17770). For `mac_step`, a Clicky's request is relayed by voice ("… needs HeyClicky to drive the Mac for one step") and shown as a card (`ClickyDriveConsentNotchSurface` / `ClickyTakeOverConsentCard`). The user can say yes or press the card's button: `drive_approved` / `drive_declined`, `sessions_answer_request … computer_use approve|decline` (S:24160-24175, S:6957-6958).
2. On yes, the model is told it is now driving. It speaks one short line before each group of actions. The first line asks the user to keep hands off the mouse and to press **the escape key** to stop (S:17792; L:`drive.handsOffTheMouse`).
3. **Stopping or handing back:** Esc (the `EscapeInterrupt` tap; reason `driving_the_mac`). The user starts talking ("handing back"). The user moves the mouse: the app waits for it to rest ("You moved the mouse. I'm still driving."), and a decisive move counts as taking over (`user_took_over`, `taken_back_by`). Other endings are a safety check ("something on screen needs your decision"), running out of agent messages or credits, loss of connection, the work moving to another screen, or `end_screen_takeover` with a summary (S:17752-17760, S:17836-17850, L:`drive.*`).
4. The outcome goes back to the requester. The outcome texts are enumerated in S:24186-24197: finished, user took the screen back, safety check, no screen, lost connection, out of messages, and "looked but didn't need to act".
5. Billing and leases: `drive_lease_id`, `drive_billing`, early-stop refund (`/refund-early-stop`, S:24304-24315).

### 5.3 Visual feedback while driving [O]/[D]
- A notch drive surface with the status "HeyClicky is driving", the current action label (step texts like "Opening Trim", "Exporting in 720p"), "esc to stop / to take over", and a nudge shake when the user touches the mouse (`ClickyDriveNudgeShake`) [O] L:`drive.*`, T:.
- The take-over overlay (`ClickyTakeOverOverlay`, fade-in) frames the screen and shows the Clicky computer mark [O] S:17855-17860; framing details [I].
- The cursor actor performs at the action point (`OverlayCursorPerformanceController`, poses such as `guide_point`, `guide_drag`, `point_*`) [I for driving specifically].
- Background cursor control: WindowServer `CGSSetConnectionProperty(… "SetsCursorInBackground")` lets HeyClicky move or click without stealing focus (S:21182-21184) [O].
- Actions wait until the drawing has been told ("action(s) wait until the drawing is told: the screen stays as it is meanwhile", S:18620) [O].
- Onboarding demo: `OnboardingClickyDriveStepContent` plays `clicky-drive-sample.mp4` with "driving… press esc to take it back" [O].

---

## 6. Timeline of a typical voice turn (lane A, push-to-talk)

| t | Event | Visual | Tag |
|---|---|---|---|
| key-down (hold ctrl+option by default) | Global PTT tap fires. Ears open: a warm Gemini transcription socket (`/brain/ears/token`). Prompt-cache prewarm (`/brain/prewarm`, "cache warming at key-down"). The mic starts. | Notch: `NotchActivitySurface` "Listening". The cursor actor switches to listening with a waveform (`RenderServerCursorWaveform`). If the user drags, `ScreenAnnotationOverlay` shows their ink. | [O] S:18485-18506, S:18571, S:25726 ("hold control + option") |
| hold | Live partial transcript | Waveform follows the mic level | [O] |
| key-up | Finalise the transcript (`release_to_words_ms`). Capture screenshots of all displays (cursor display first). Summarise any user gesture and harvest AX for it. | Thinking dots by the cursor. The notch shows "Thinking". | [O] S:18500-18506, S:25633-25636; capture timing [D] |
| request | `POST /brain/turn` (gzip body: transcript, screenshots, `drawing_on_screen`/`live_state`/`canvas` state from `clickyCanvas.state()`, user context) | none | [O] S:18595-18610 |
| first token | Stream `data:` events. The app extracts ```` ```js ```` code and calls `beginStream` (or `continueStream` if a drawing is up and this is a follow-up), then `feed()` per chunk. | The canvas window opens on the target display | [O] |
| first line | `say()` line 1 goes to the mouth (realtime TTS). Audio start triggers `line(0)`, and the audio length triggers `lineLength(0,s)`. | Strokes owned by line 0 are drawn by the pen cursor across the line's duration. Pills, rings and cards pop in with sounds. Host actions (`typeText`, `openPage`, `target`) fire on their beat. Buttons appear after their beat is drawn. | [O] N:699-727 |
| later lines | Repeat per beat. The scroll follower and stale watch run throughout. | Marks follow scrolls. A screen change drops the pointers (§2.5). | [O] |
| end | `finish()` and `feed({done:true})` | Clear button plus up to 3 `askNext` pills under it. A `target()` leaves a click-wait ring armed. If that target is clicked, the app auto-continues with a new turn on the changed screen. | [O] S:17643-17650, S:24890 |
| cleanup | Clear, Esc, a screen change, or the next turn | Fade out. A context note goes to the model ("[clicky drawing] You just drew … stays until cleared or the screen changes") so the next turn knows what is on screen. A save offer is shown (`ClickyDrawingSaveOfferView`, "Keep … in Home → Drawings"). | [O] S:25413, L:`drawing.keepInHomeDrawings` |

**Lane B variant** (realtime full voice): PTT end → 400 ms tail → screen capture → realtime model → `send_to_higher_model` → `/chat-tool-call` returns answer text, `visuals` (tags), `widgets`, `pointed`, `typed` → speech → the cursor flies to `[POINT]`, or a guided `[TARGET]` is armed → a click leads to a follow-up round [O] S:25100-25113, S:25627-25650.
