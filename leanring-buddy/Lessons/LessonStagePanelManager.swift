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
//  scroll-zoom work, and closing it hands focus back to the app that was in front.
//
//  It appears the instant a lesson opens, so the spoken intro can start at
//  once; the page fades in when it reports ready. Default size is about 55% of
//  the pointer's screen width, centred just under the notch. A close "x" and a
//  drag handle fade in at the top-right corner only while the pointer is over
//  the lesson.
//
//  Esc: closes the lesson when the panel is the key window or the pointer is
//  over it; otherwise (another app in front) it only pauses the narration, so
//  an Esc meant for another app cannot tear down a lesson. With no text box,
//  muted narration and failures are shown in the notch (`onNarrationNotice`).
//

import AppKit
import SwiftUI

/// Borderless non-activating panel that can still become key, so a click on
/// the lesson reaches the page and Esc works while it is focused.
private final class LessonStagePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class LessonStagePanelManager {
    /// One below the notch panel (26) and two below the consent card (27); the same level as the picture card.
    static let lessonStageWindowLevel = NSWindow.Level(rawValue: 25)
    private static let escapeKeyCode: UInt16 = 53
    /// The object is about this wide: a share of the pointer's screen width.
    private static let panelScreenWidthFraction: CGFloat = 0.55
    /// Height as a share of the width (the lessons are landscape).
    private static let panelHeightToWidthRatio: CGFloat = 0.62
    private static let gapBelowTopInset: CGFloat = 10
    private static let pointerPollInterval: TimeInterval = 0.1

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
    private var previouslyFrontmostApplication: NSRunningApplication?
    private var localEscapeKeyMonitor: Any?
    private var globalEscapeKeyMonitor: Any?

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
        narrator.onNarrationNotice = { [weak self] noticeText, noticeDuration in
            self?.onNarrationNotice?(noticeText, noticeDuration)
        }
        narrator.onLessonFailed = { [weak self] in
            self?.dismiss()
        }
        webViewController.onPageMessage = { [weak narrator] pageMessage in
            narrator?.handlePageMessage(pageMessage)
        }

        pointerHover.isPointerOverLesson = false
        let lessonStageView = LessonStagePanelView(
            narrator: narrator,
            pointerHover: pointerHover,
            webView: webViewController.webView,
            onClose: { [weak self] in self?.dismiss() }
        )
        let hostingView = NSHostingView(rootView: lessonStageView)

        let panelFrame = Self.defaultPanelFrame()
        let lessonPanel = LessonStagePanel(
            contentRect: panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        lessonPanel.level = Self.lessonStageWindowLevel
        lessonPanel.isFloatingPanel = true
        lessonPanel.isOpaque = false
        lessonPanel.backgroundColor = .clear
        // No box, so no window shadow either: the page draws its own soft drop shadow under the object.
        lessonPanel.hasShadow = false
        lessonPanel.hidesOnDeactivate = false
        lessonPanel.isReleasedWhenClosed = false
        lessonPanel.isExcludedFromWindowsMenu = true
        lessonPanel.isMovable = true
        // The header is the drag handle; dragging the page itself must orbit the model.
        lessonPanel.isMovableByWindowBackground = false
        lessonPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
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
        startPointerPolling()

        // The intro is spoken while the web view loads.
        narrator.start()
        Task { @MainActor in
            await webViewController.load(lessonFileURL: lessonFileURL)
        }
        return true
    }

    /// Push-to-talk (or any other "the user is talking now") stops the voice
    /// but keeps the lesson open.
    func pauseNarration() {
        activeNarrator?.pause()
    }

    func dismiss() {
        removeEscapeKeyMonitors()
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
            }
        }
    }

    private func stopPointerPolling() {
        pointerPollTimer?.invalidate()
        pointerPollTimer = nil
        pointerHover.isPointerOverLesson = false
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
