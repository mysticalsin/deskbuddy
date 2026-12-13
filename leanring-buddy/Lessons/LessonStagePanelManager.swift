//
//  LessonStagePanelManager.swift
//  leanring-buddy
//
//  The floating lesson panel. A borderless panel at window level 25 (under the
//  notch at 26 and the consent card at 27) that joins every Space and shows
//  over full-screen apps. It is non-activating, so showing it never steals
//  focus; clicking it makes it key so the user can orbit the model and use
//  the sliders, and closing it hands focus back to the app that was in front.
//
//  It appears the instant a lesson opens (at 0.92 alpha, with a quiet
//  placeholder) so the spoken intro can start at once. When the page reports
//  ready, the page fades in and the panel goes to full alpha.
//
//  Default size is 60% of the pointer's screen, centred just under the notch.
//  It is movable by its header and resizable.
//
//  Esc: when the panel is the key window it closes the lesson; when another
//  app is in front, Esc only pauses the narration (it is a global key, so it
//  must not tear down a lesson the user is not looking at).
//

import AppKit
import Combine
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
    private static let panelScreenFraction: CGFloat = 0.6
    private static let minimumPanelSize = CGSize(width: 560, height: 400)
    private static let gapBelowTopInset: CGFloat = 10
    private static let pageFadeInDuration: TimeInterval = 0.25
    /// Shown before the page is ready: the panel is present but visibly "not done yet".
    private static let loadingPanelAlpha: CGFloat = 0.92

    /// Called whenever the panel goes away for any reason.
    var onDismissed: (() -> Void)?

    private var lessonPanel: LessonStagePanel?
    private var activeNarrator: LessonNarrator?
    private var activeWebViewController: LessonWebViewController?
    private var activeLessonFileURL: URL?
    private var pageReadyCancellable: AnyCancellable?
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
            textToSpeechClient: textToSpeechClient
        )
        webViewController.onPageMessage = { [weak narrator] pageMessage in
            narrator?.handlePageMessage(pageMessage)
        }

        let lessonStageView = LessonStagePanelView(
            narrator: narrator,
            webView: webViewController.webView,
            onOpenInBrowser: { [weak self] in self?.openActiveLessonInBrowser() },
            onClose: { [weak self] in self?.dismiss() }
        )
        let hostingView = NSHostingView(rootView: lessonStageView)

        let panelFrame = Self.defaultPanelFrame()
        let lessonPanel = LessonStagePanel(
            contentRect: panelFrame,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        lessonPanel.level = Self.lessonStageWindowLevel
        lessonPanel.isFloatingPanel = true
        lessonPanel.isOpaque = false
        lessonPanel.backgroundColor = .clear
        lessonPanel.hasShadow = true
        lessonPanel.hidesOnDeactivate = false
        lessonPanel.isReleasedWhenClosed = false
        lessonPanel.isExcludedFromWindowsMenu = true
        lessonPanel.isMovable = true
        // The header is the drag handle; dragging the page itself must orbit the model.
        lessonPanel.isMovableByWindowBackground = false
        lessonPanel.minSize = Self.minimumPanelSize
        lessonPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        hostingView.frame = NSRect(origin: .zero, size: panelFrame.size)
        lessonPanel.contentView = hostingView
        HomeSettingsStore.shared.registerWindowForScreenRecordingVisibility(lessonPanel)

        previouslyFrontmostApplication = NSWorkspace.shared.frontmostApplication
        activeWebViewController = webViewController
        activeNarrator = narrator
        activeLessonFileURL = lessonFileURL
        self.lessonPanel = lessonPanel

        // Visible right away, without taking focus.
        lessonPanel.alphaValue = Self.loadingPanelAlpha
        lessonPanel.orderFrontRegardless()

        // When the page is ready the panel goes to full alpha with the page's fade-in.
        pageReadyCancellable = narrator.$isPageReady
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak lessonPanel] _ in
                guard let lessonPanel else { return }
                NSAnimationContext.runAnimationGroup { animationContext in
                    animationContext.duration = Self.pageFadeInDuration
                    lessonPanel.animator().alphaValue = 1
                }
            }

        installEscapeKeyMonitors()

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
        pageReadyCancellable = nil
        activeNarrator?.close()
        activeNarrator = nil
        activeWebViewController?.tearDown()
        activeWebViewController = nil
        activeLessonFileURL = nil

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

    private func openActiveLessonInBrowser() {
        guard let activeLessonFileURL else { return }
        // The browser plays it silently with its own controls; Deskbuddy stops talking.
        activeNarrator?.pause()
        NSWorkspace.shared.open(activeLessonFileURL)
    }

    // MARK: - Sample files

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

    /// 60% of the pointer's screen, centred horizontally, just under the notch / menu bar.
    private static func defaultPanelFrame() -> NSRect {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return NSRect(origin: .zero, size: minimumPanelSize) }

        let usableFrame = targetScreen.visibleFrame
        let panelWidth = max(minimumPanelSize.width, (targetScreen.frame.width * panelScreenFraction).rounded())
        let panelHeight = max(minimumPanelSize.height, (targetScreen.frame.height * panelScreenFraction).rounded())
        let panelOriginX = (usableFrame.midX - panelWidth / 2).rounded()
        let panelOriginY = (usableFrame.maxY - gapBelowTopInset - panelHeight).rounded()
        return NSRect(x: panelOriginX, y: panelOriginY, width: panelWidth, height: panelHeight)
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
        // Global: another app is in front. Esc there only quiets the voice.
        globalEscapeKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == Self.escapeKeyCode else { return }
            Task { @MainActor in self?.pauseNarration() }
        }
    }

    private func removeEscapeKeyMonitors() {
        if let localEscapeKeyMonitor { NSEvent.removeMonitor(localEscapeKeyMonitor) }
        if let globalEscapeKeyMonitor { NSEvent.removeMonitor(globalEscapeKeyMonitor) }
        localEscapeKeyMonitor = nil
        globalEscapeKeyMonitor = nil
    }
}
