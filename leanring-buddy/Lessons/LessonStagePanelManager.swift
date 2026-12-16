//
//  LessonStagePanelManager.swift
//  leanring-buddy
//
//  The floating lesson panel, in hologram mode (the only presentation): fully
//  transparent, no box, no shadow, no text. Only the lesson's object floats over
//  the user's real screen while the voice explains. A borderless panel at window
//  level 25 (under the notch at 26 and the consent card at 27) that joins every
//  Space and shows over full-screen apps. It is non-activating, so showing it
//  never steals focus; a click on the object makes it key so orbit and
//  orbit work (there is no zoom), and closing it hands focus back to the app that was in front.
//
//  It appears the instant a lesson opens, so the spoken intro can start at
//  once; the page fades in when it reports ready. Default size is about 55% of
//  the pointer's screen width, centred just under the notch. A close "x" (top-right)
//  and a pill-shaped grab bar (centred on the top edge) fade in only while the
//  pointer is over the lesson.
//
//  Only the object and the empty space just around it are interactive: farther
//  out the panel ignores mouse events (see `updateClickThrough`), so a scroll
//  or click there reaches the app underneath.
//
//  Moving it: a plain left-drag on the empty space around the object, a drag on
//  the grab bar, or Option + left-drag anywhere moves the whole panel
//  (`LessonPointerGesture` maps the gestures; `performDrag(with:)` does the
//  move, then `LessonPanelPlacement` keeps at least 80 pt of it on a display).
//  A left-drag on the object itself orbits it (the page), right-drag pans it
//  inside the panel. The moved position, on any display, is kept for the rest
//  of that lesson. The page tells the app whether the pointer is over the
//  object (`pointerOverObject`), so a press is decided without asking the page.
//  The first click on the inactive panel reaches the page too
//  (`LessonWebView.acceptsFirstMouse`).
//
//  Live lessons (L2) open through `presentLive`: the same panel, with the
//  page `lesson-live.html` and a `LiveLessonAuthor` stream feeding beats to
//  the narrator while it talks.
//
//  Esc: closes the lesson when the panel is the key window or the pointer is
//  over it; otherwise (another app in front) it only pauses the narration, so
//  an Esc meant for another app cannot tear down a lesson. With no text box,
//  muted narration and failures are shown in the notch (`onNarrationNotice`).
//

import AppKit
import SwiftUI
import WebKit

@MainActor
final class LessonStagePanelManager {
    private static let escapeKeyCode: UInt16 = 53
    /// The object is about this wide: a share of the pointer's screen width.
    private static let panelScreenWidthFraction: CGFloat = 0.55
    /// Height as a share of the width (the lessons are landscape).
    private static let panelHeightToWidthRatio: CGFloat = 0.62
    private static let gapBelowTopInset: CGFloat = 10
    private static let pointerPollInterval: TimeInterval = 0.1
    /// However far it is dragged, this much of the panel (each way) stays on a visible display.
    private static let minimumVisiblePanelLength: CGFloat = 80

    /// Called whenever the panel goes away for any reason.
    var onDismissed: (() -> Void)?
    /// A line of text and how long to keep it up. The integrator shows it in
    /// the notch: it is the narration when the Mac is muted, or a failure message.
    var onNarrationNotice: ((String, TimeInterval) -> Void)?

    private var lessonPanel: LessonStagePanel?
    private var activeNarrator: LessonNarrator?
    private var activeWebViewController: LessonWebViewController?
    private let pointerHover = LessonPointerHoverModel()
    private var pointerPollTimer: Timer?
    private var isObjectHitTestInFlight = false
    /// Whether a solid part was last reported under the pointer, by the page (`pointerOverObject`) or the poll. Unknown
    /// (a page that never says) counts as over the object, so a drag never moves the panel by mistake.
    private var isPointerOverObjectCached = true
    private var previouslyFrontmostApplication: NSRunningApplication?
    private var localEscapeKeyMonitor: Any?
    private var globalEscapeKeyMonitor: Any?
    private var localMouseDownMonitor: Any?
    /// Live lessons: the task reading the model's stream into the narrator.
    private var liveAuthoringTask: Task<Void, Never>?

    var isPresented: Bool { lessonPanel != nil }

    /// Opens `sample` in a new panel (replacing any lesson already open) and
    /// starts narrating at once. Returns false when the bundled lesson file is missing.
    @discardableResult
    func present(sample: LessonSample, textToSpeechClient: ElevenLabsTTSClient) -> Bool {
        dismiss()

        guard let lessonFileURL = Self.prepareSampleLessonFile(for: sample) else {
            print("⚠️ Lesson: could not find or copy the bundled sample \(sample.bundledFileName)")
            return false
        }

        let webViewController = LessonWebViewController()
        let narrator = LessonNarrator(
            lessonTitle: sample.displayTitle,
            introText: LessonNarrationPlan.introSentence(forTopic: sample.spokenTopic),
            webViewController: webViewController,
            textToSpeechClient: textToSpeechClient,
            imageManifest: Self.imageManifest(for: sample),
            imageProvider: { query in await LessonStepImageLoader.loadFirstImage(forQuery: query) }
        )
        showLessonPanel(narrator: narrator, webViewController: webViewController, lessonFileURL: lessonFileURL)
        return true
    }

    /// Opens a live lesson (L2) on `topic`: the panel and the intro appear at
    /// once, `author` streams beats from the model (or a bundled fixture) and
    /// beat 1 is spoken as soon as it closes while later beats keep streaming.
    /// Returns false when the live page files are missing from the app.
    @discardableResult
    func presentLive(
        topic: String,
        displayTitle: String,
        author: LiveLessonAuthor,
        textToSpeechClient: ElevenLabsTTSClient
    ) -> Bool {
        dismiss()

        guard let lessonFileURL = Self.prepareLiveLessonFolder() else {
            print("⚠️ Live lesson: could not find or copy the live lesson page files")
            return false
        }

        let webViewController = LessonWebViewController()
        let narrator = LessonNarrator(
            lessonTitle: displayTitle,
            introText: LessonNarrationPlan.introSentence(forLiveTopic: topic),
            webViewController: webViewController,
            textToSpeechClient: textToSpeechClient,
            imageProvider: { query in await LessonStepImageLoader.loadFirstImage(forQuery: query) },
            isStreamingLesson: true
        )
        showLessonPanel(narrator: narrator, webViewController: webViewController, lessonFileURL: lessonFileURL)

        liveAuthoringTask = Task { @MainActor [weak narrator] in
            do {
                for try await authorEvent in author.author(topic: topic) {
                    switch authorEvent {
                    case .textDelta(let programText):
                        // The page scans the text into statements and runs them; a bad statement is skipped there.
                        narrator?.appendLiveText(programText)
                    case .finished:
                        narrator?.finishLiveText()
                    }
                }
            } catch is CancellationError {
                // The lesson was closed.
            } catch {
                if !Task.isCancelled { narrator?.failLiveLesson(error.localizedDescription) }
            }
        }
        return true
    }

    /// Builds the transparent panel around `narrator`'s page, shows it without
    /// taking focus, starts the intro and loads the page.
    private func showLessonPanel(narrator: LessonNarrator, webViewController: LessonWebViewController, lessonFileURL: URL) {
        narrator.onNarrationNotice = { [weak self] noticeText, noticeDuration in
            self?.onNarrationNotice?(noticeText, noticeDuration)
        }
        narrator.onLessonFailed = { [weak self] in
            self?.dismiss()
        }
        webViewController.onPageMessage = { [weak self, weak narrator] pageMessage in
            if case .pointerOverObject(let isOver) = pageMessage {
                self?.isPointerOverObjectCached = isOver
                return
            }
            narrator?.handlePageMessage(pageMessage)
        }

        pointerHover.isPointerOverLesson = false
        isPointerOverObjectCached = true
        let lessonStageView = LessonStagePanelView(
            narrator: narrator,
            pointerHover: pointerHover,
            webView: webViewController.webView,
            onClose: { [weak self] in self?.dismiss() }
        )
        let hostingView = NSHostingView(rootView: lessonStageView)

        let panelFrame = Self.defaultPanelFrame()
        let lessonPanel = LessonStagePanel.makeHologramPanel(contentRect: panelFrame)
        hostingView.frame = NSRect(origin: .zero, size: panelFrame.size)
        lessonPanel.contentView = hostingView
        HomeSettingsStore.shared.registerWindowForScreenRecordingVisibility(lessonPanel)

        previouslyFrontmostApplication = NSWorkspace.shared.frontmostApplication
        activeWebViewController = webViewController
        activeNarrator = narrator
        self.lessonPanel = lessonPanel

        // On screen right away without taking focus (it is empty until the page is ready).
        lessonPanel.orderFrontRegardless()

        installEscapeKeyMonitors()
        installMouseDownMonitor()
        startPointerPolling()

        // The intro is spoken while the web view loads.
        narrator.start()
        Task { @MainActor in
            await webViewController.load(lessonFileURL: lessonFileURL)
        }
    }

    /// Push-to-talk (or any other "the user is talking now") stops the voice
    /// but keeps the lesson open.
    func pauseNarration() {
        activeNarrator?.pause()
    }

    func dismiss() {
        liveAuthoringTask?.cancel()
        liveAuthoringTask = nil
        removeEscapeKeyMonitors()
        removeMouseDownMonitor()
        stopPointerPolling()
        activeNarrator?.close()
        activeNarrator = nil
        activeWebViewController?.tearDown()
        activeWebViewController = nil

        guard let lessonPanel else { return }
        self.lessonPanel = nil
        lessonPanel.orderOut(nil)
        lessonPanel.close()
        // Give keyboard focus back to the app the user was in, if a click made us active.
        if NSApp.isActive,
           let previouslyFrontmostApplication, !previouslyFrontmostApplication.isTerminated,
           previouslyFrontmostApplication != NSRunningApplication.current {
            previouslyFrontmostApplication.activate()
        }
        previouslyFrontmostApplication = nil
        onDismissed?()
    }

    // MARK: - Sample files

    /// The optional `<slug>.images.json` next to the sample; no file means no photos.
    private static func imageManifest(for sample: LessonSample) -> LessonImageManifest {
        guard let manifestURL = Bundle.main.url(forResource: "\(sample.slug).images", withExtension: "json"),
              let manifestData = try? Data(contentsOf: manifestURL) else { return .empty }
        return LessonImageManifest.decode(from: manifestData) ?? .empty
    }

    /// Copies the bundled sample into its own folder under Application Support
    /// and returns the copy. The web view is given read access to that folder
    /// only, never to the app bundle's whole Resources directory.
    private static func prepareSampleLessonFile(for sample: LessonSample) -> URL? {
        let bundledFileURL = Bundle.main.url(forResource: sample.bundledFileName, withExtension: "html")
            ?? Bundle.main.url(forResource: sample.bundledFileName, withExtension: "html", subdirectory: "Samples")
            ?? Bundle.main.url(forResource: sample.bundledFileName, withExtension: "html", subdirectory: "Lessons/Samples")
        guard let bundledFileURL,
              let applicationSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }

        let sampleFolderURL = applicationSupportURL
            .appendingPathComponent("Deskbuddy", isDirectory: true)
            .appendingPathComponent("Lessons", isDirectory: true)
            .appendingPathComponent("samples", isDirectory: true)
            .appendingPathComponent(sample.slug, isDirectory: true)
        let lessonFileURL = sampleFolderURL.appendingPathComponent("lesson.html")
        do {
            try FileManager.default.createDirectory(at: sampleFolderURL, withIntermediateDirectories: true)
            // Always refresh the copy so an app update's newer sample is the one that opens.
            if FileManager.default.fileExists(atPath: lessonFileURL.path) {
                try FileManager.default.removeItem(at: lessonFileURL)
            }
            try FileManager.default.copyItem(at: bundledFileURL, to: lessonFileURL)
            return lessonFileURL
        } catch {
            print("⚠️ Lesson: copying the sample failed: \(error)")
            return nil
        }
    }

    /// Copies the live page (`lesson-live.html`, `lesson-live.js`, `three.min.js`)
    /// into its own folder under Application Support and returns the page. The
    /// scripts are local files beside the page; the web view reads that folder only.
    private static func prepareLiveLessonFolder() -> URL? {
        guard let applicationSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let liveFolderURL = applicationSupportURL
            .appendingPathComponent("Deskbuddy", isDirectory: true)
            .appendingPathComponent("Lessons", isDirectory: true)
            .appendingPathComponent("live", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: liveFolderURL, withIntermediateDirectories: true)
            for (resourceName, resourceExtension) in [("lesson-live", "html"), ("lesson-live", "js"), ("three.min", "js")] {
                guard let bundledURL = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension) else { return nil }
                let copyURL = liveFolderURL.appendingPathComponent("\(resourceName).\(resourceExtension)")
                if FileManager.default.fileExists(atPath: copyURL.path) { try FileManager.default.removeItem(at: copyURL) }
                try FileManager.default.copyItem(at: bundledURL, to: copyURL)
            }
            return liveFolderURL.appendingPathComponent("lesson-live.html")
        } catch {
            print("⚠️ Live lesson: copying the page files failed: \(error)")
            return nil
        }
    }

    // MARK: - Placement

    /// About 55% of the pointer's screen width, centred horizontally, just under the notch / menu bar.
    private static func defaultPanelFrame() -> NSRect {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return NSRect(x: 0, y: 0, width: 900, height: 560) }

        let usableFrame = targetScreen.visibleFrame
        let panelWidth = (targetScreen.frame.width * panelScreenWidthFraction).rounded()
        // Never taller than the space under the menu bar.
        let panelHeight = min((panelWidth * panelHeightToWidthRatio).rounded(), usableFrame.height - gapBelowTopInset)
        let panelOriginX = (usableFrame.midX - panelWidth / 2).rounded()
        let panelOriginY = (usableFrame.maxY - gapBelowTopInset - panelHeight).rounded()
        return NSRect(x: panelOriginX, y: panelOriginY, width: panelWidth, height: panelHeight)
    }

    // MARK: - Pointer hover

    /// Polls the pointer position instead of using SwiftUI hover: this panel
    /// never activates the app, and SwiftUI hover only fires in an active app.
    private func startPointerPolling() {
        stopPointerPolling()
        pointerPollTimer = Timer.scheduledTimer(withTimeInterval: Self.pointerPollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let lessonPanel = self.lessonPanel else { return }
                self.pointerHover.isPointerOverLesson = lessonPanel.frame.contains(NSEvent.mouseLocation)
                self.updateClickThrough(for: lessonPanel)
            }
        }
    }

    /// Makes the transparent parts of the panel click-through. The page says whether a part of the object is under
    /// the pointer (`__live.isObjectAt`); over the object, or over the close / move controls, the panel takes mouse
    /// events, anywhere else it ignores them so the app underneath gets the scroll and the click. A page without
    /// that function (the sample lessons) counts as "over the object", the old behaviour. Runs from the 0.1 s
    /// pointer poll, so the first 100 ms after the pointer moves onto or off the object still use the old state.
    private func updateClickThrough(for lessonPanel: LessonStagePanel) {
        guard !isObjectHitTestInFlight, let webView = activeWebViewController?.webView else { return }
        let pointerInWindow = lessonPanel.convertPoint(fromScreen: NSEvent.mouseLocation)
        guard lessonPanel.frame.contains(NSEvent.mouseLocation) else { return }
        let pagePoint = LessonPanelHitTesting.pagePoint(
            fromViewPoint: webView.convert(pointerInWindow, from: nil),
            viewHeight: webView.bounds.height,
            isViewFlipped: webView.isFlipped
        )
        let moveHandleFrameInWindow = pointerHover.moveHandleView.map { $0.convert($0.bounds, to: nil) }
        let isOverControls = moveHandleFrameInWindow.map { moveHandleFrame in
            LessonPanelHitTesting.controlsRegions(moveHandleFrame: moveHandleFrame, panelSize: lessonPanel.frame.size).contains { $0.contains(pointerInWindow) }
        } ?? false
        isObjectHitTestInFlight = true
        let hitTestScript = "window.__live && window.__live.pointerZone ? window.__live.pointerZone(\(pagePoint.x), \(pagePoint.y)) : (window.__live && window.__live.isObjectAt ? window.__live.isObjectAt(\(pagePoint.x), \(pagePoint.y)) : true)"
        webView.evaluateJavaScript(hitTestScript) { [weak self, weak lessonPanel] result, _ in
            MainActor.assumeIsolated {
                self?.isObjectHitTestInFlight = false
                guard let lessonPanel, self?.lessonPanel === lessonPanel else { return }
                let pointerZone = LessonPointerZone(pageResult: result)
                self?.isPointerOverObjectCached = pointerZone == .object
                lessonPanel.ignoresMouseEvents = LessonPanelHitTesting.shouldIgnoreMouseEvents(
                    isPointerInsidePanel: lessonPanel.frame.contains(NSEvent.mouseLocation),
                    isPointerOverObject: pointerZone == .object,
                    isPointerNearObject: pointerZone == .near,
                    isPointerOverControls: isOverControls,
                    isMouseButtonHeld: NSEvent.pressedMouseButtons != 0,
                    isCurrentlyIgnoring: lessonPanel.ignoresMouseEvents
                )
            }
        }
    }

    private func stopPointerPolling() {
        pointerPollTimer?.invalidate()
        pointerPollTimer = nil
        pointerHover.isPointerOverLesson = false
    }

    // MARK: - Moving the panel

    /// A left-drag on the empty space around the object, on the grab bar, or
    /// with Option anywhere moves the panel. The monitor sees the mouse-down
    /// before the web view does, asks `LessonPointerGesture` what the gesture
    /// means (using the cached "is the pointer over the object" answer) and, for
    /// a move, hands the drag to AppKit (`performDrag`), which keeps tracking
    /// until the button is released; the closed hand shows while it does. Every
    /// other gesture (orbit, pan) is left to the page.
    private func installMouseDownMonitor() {
        removeMouseDownMonitor()
        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self, let lessonPanel = self.lessonPanel, event.window === lessonPanel else { return event }
            let moveHandleFrameInWindow = self.pointerHover.moveHandleView.map { moveHandleView in
                moveHandleView.convert(moveHandleView.bounds, to: nil)
            }
            let isOverMoveHandle = LessonPointerGesture.isPointOverMoveHandle(
                event.locationInWindow,
                moveHandleFrameInWindow: moveHandleFrameInWindow,
                isMoveHandleVisible: self.pointerHover.isPointerOverLesson
            )
            let gestureAction = LessonPointerGesture.action(
                forButton: .left,
                optionKeyHeld: event.modifierFlags.contains(.option),
                isOverMoveHandle: isOverMoveHandle,
                isOverObject: self.isPointerOverObjectCached
            )
            guard LessonPointerGesture.shouldHandleNatively(gestureAction) else { return event }
            NSCursor.closedHand.push()
            lessonPanel.performDrag(with: event)
            NSCursor.pop()
            self.keepPanelReachable(lessonPanel)
            return nil
        }
    }

    /// After a move: pulls the panel back if less than 80 pt of it is left on a display. Moving it to another
    /// display, or half way between two, is fine.
    private func keepPanelReachable(_ lessonPanel: LessonStagePanel) {
        let reachableFrame = LessonPanelPlacement.clampedFrame(
            lessonPanel.frame,
            visibleScreenFrames: NSScreen.screens.map(\.visibleFrame),
            minimumVisibleLength: Self.minimumVisiblePanelLength
        )
        guard reachableFrame != lessonPanel.frame else { return }
        lessonPanel.setFrame(reachableFrame, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func removeMouseDownMonitor() {
        if let localMouseDownMonitor { NSEvent.removeMonitor(localMouseDownMonitor) }
        localMouseDownMonitor = nil
    }

    // MARK: - Escape key

    private func installEscapeKeyMonitors() {
        removeEscapeKeyMonitors()
        // Local: the lesson panel (or another Deskbuddy window) is focused.
        localEscapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == Self.escapeKeyCode, let self else { return event }
            guard let lessonPanel = self.lessonPanel, NSApp.keyWindow === lessonPanel else { return event }
            self.dismiss()
            return nil
        }
        // Global: another app is in front. Esc closes the lesson only when the
        // pointer is over it; otherwise it just quiets the voice.
        globalEscapeKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == Self.escapeKeyCode else { return }
            Task { @MainActor in
                guard let self else { return }
                if self.pointerHover.isPointerOverLesson { self.dismiss() } else { self.pauseNarration() }
            }
        }
    }

    private func removeEscapeKeyMonitors() {
        if let localEscapeKeyMonitor { NSEvent.removeMonitor(localEscapeKeyMonitor) }
        if let globalEscapeKeyMonitor { NSEvent.removeMonitor(globalEscapeKeyMonitor) }
        localEscapeKeyMonitor = nil
        globalEscapeKeyMonitor = nil
    }
}
