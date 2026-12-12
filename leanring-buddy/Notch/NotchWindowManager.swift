//
//  NotchWindowManager.swift
//  leanring-buddy
//
//  Owns one borderless, non-activating notch panel per screen. Each panel is a
//  transparent canvas at the top centre of its screen; the visible surface is
//  drawn by NotchRootView at the canvas's top centre and grows out of the
//  notch. Only one screen shows the expanded surface at a time (the one the
//  pointer was on when it opened); the others keep the collapsed pill.
//
//  Mouse: the canvas is far larger than the visible surface, so the panel
//  stays click-through (`ignoresMouseEvents`) except while the pointer is over
//  the visible surface. Keyboard: the panel can become key only while the chat
//  composer is open, and hands focus back to the previous app on close.
//

import AppKit
import Combine
import SwiftUI

/// Per-screen presentation state shared between the window manager and the
/// SwiftUI root view of that screen's panel.
@MainActor
final class NotchScreenPresentation: ObservableObject {
    let notchSize: CGSize
    let hasHardwareNotch: Bool
    /// True on the one screen that shows the expanded surface.
    @Published var isSelectedForExpandedSurface = false

    /// Called when the user clicks the collapsed pill on this screen.
    var onCollapsedPillClicked: (() -> Void)?
    /// Called by the view whenever the visible surface's laid-out size changes.
    var onRenderedSurfaceSizeChange: ((CGSize) -> Void)?

    /// The latest laid-out size of the visible surface. Zero until the first
    /// layout pass, which keeps the panel fully click-through until then.
    private(set) var renderedSurfaceSize: CGSize = .zero

    init(notchSize: CGSize, hasHardwareNotch: Bool) {
        self.notchSize = notchSize
        self.hasHardwareNotch = hasHardwareNotch
    }

    func reportRenderedSurfaceSize(_ newRenderedSurfaceSize: CGSize) {
        guard renderedSurfaceSize != newRenderedSurfaceSize else { return }
        renderedSurfaceSize = newRenderedSurfaceSize
        onRenderedSurfaceSizeChange?(newRenderedSurfaceSize)
    }
}

/// Borderless non-activating panel that may become key only on request, so
/// the chat composer can take typing without activating Deskbuddy.
private final class NotchPanel: NSPanel {
    var allowsKeyboardFocus = false

    override var canBecomeKey: Bool { allowsKeyboardFocus }
    override var canBecomeMain: Bool { false }

    /// AppKit normally pushes windows below the menu bar. The notch surface
    /// must sit flush with the top edge of the screen, around the camera.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class NotchWindowManager {
    /// statusBar (25) + 1: above the menu bar so the surface can cover it
    /// around the notch, below the cursor overlay (screenSaver, 1000).
    static let notchWindowLevel = NSWindow.Level(rawValue: 26)

    private struct NotchScreenInstance {
        let displayIdentifier: CGDirectDisplayID
        let panel: NotchPanel
        let screenPresentation: NotchScreenPresentation
    }

    private let viewModel: NotchViewModel
    private var notchScreenInstances: [NotchScreenInstance] = []
    private var isShowingPanels = false

    private var globalPointerMovementMonitor: Any?
    private var localPointerMovementMonitor: Any?
    private var globalClickOutsideMonitor: Any?
    private var screenParametersObserver: NSObjectProtocol?
    private var viewModelCancellables = Set<AnyCancellable>()

    /// The app that had keyboard focus before the composer took it.
    private var previouslyFrontmostApplication: NSRunningApplication?

    init(viewModel: NotchViewModel) {
        self.viewModel = viewModel
        observeViewModel()
    }

    // MARK: - Public API

    func showOnAllScreens() {
        isShowingPanels = true
        rebuildPanelsForCurrentScreens()
        installPointerMonitors()

        if screenParametersObserver == nil {
            // Displays plugged in, removed or rearranged: rebuild so every
            // screen gets a panel at its current notch.
            screenParametersObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isShowingPanels else { return }
                    self.rebuildPanelsForCurrentScreens()
                }
            }
        }
    }

    func hide() {
        isShowingPanels = false
        if viewModel.isChatComposerOpen {
            viewModel.closeChatComposer()
        }
        releaseKeyboardFocusFromNotchPanels()
        tearDownAllPanels()
        removePointerMonitors()

        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
    }

    // MARK: - View model observation

    private func observeViewModel() {
        // Published values are delivered at willSet time; hopping to the main
        // queue lets the view model finish updating before panels react.
        viewModel.$isExpanded
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isExpanded in
                guard let self else { return }
                if isExpanded {
                    self.selectScreenForExpandedSurfaceIfNeeded(preferredDisplayIdentifier: nil)
                } else {
                    // The next expansion picks the screen under the pointer again.
                    self.clearExpandedScreenSelection()
                }
                self.refreshPointerHitTesting()
            }
            .store(in: &viewModelCancellables)

        viewModel.$isChatComposerOpen
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isChatComposerOpen in
                guard let self else { return }
                if isChatComposerOpen {
                    self.giveKeyboardFocusToSelectedPanel()
                } else {
                    self.releaseKeyboardFocusFromNotchPanels()
                }
            }
            .store(in: &viewModelCancellables)
    }

    // MARK: - Panels

    private func rebuildPanelsForCurrentScreens() {
        let selectedDisplayIdentifier = notchScreenInstances
            .first(where: { $0.screenPresentation.isSelectedForExpandedSurface })?
            .displayIdentifier

        releaseKeyboardFocusFromNotchPanels()
        tearDownAllPanels()

        for screen in NSScreen.screens {
            guard let displayIdentifier = screen.notchDisplayIdentifier else { continue }
            let notchLayout = NotchGeometry.layout(for: screen.notchScreenMetrics)
            notchScreenInstances.append(makeNotchScreenInstance(
                displayIdentifier: displayIdentifier,
                notchLayout: notchLayout
            ))
        }

        if viewModel.isExpanded {
            selectScreenForExpandedSurfaceIfNeeded(preferredDisplayIdentifier: selectedDisplayIdentifier)
        }
        if viewModel.isChatComposerOpen {
            giveKeyboardFocusToSelectedPanel()
        }
        refreshPointerHitTesting()
    }

    private func makeNotchScreenInstance(
        displayIdentifier: CGDirectDisplayID,
        notchLayout: NotchLayout
    ) -> NotchScreenInstance {
        let screenPresentation = NotchScreenPresentation(
            notchSize: notchLayout.notchRect.size,
            hasHardwareNotch: notchLayout.hasHardwareNotch
        )

        let notchPanel = NotchPanel(
            contentRect: notchLayout.panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Follows "Show in screen recordings" (Settings → General).
        HomeSettingsStore.shared.registerWindowForScreenRecordingVisibility(notchPanel)
        notchPanel.level = Self.notchWindowLevel
        notchPanel.isFloatingPanel = true
        notchPanel.isOpaque = false
        notchPanel.backgroundColor = .clear
        // The shadow is derived from the surface's alpha, so it follows the
        // notch shape rather than the transparent canvas.
        notchPanel.hasShadow = true
        notchPanel.hidesOnDeactivate = false
        notchPanel.isReleasedWhenClosed = false
        notchPanel.isExcludedFromWindowsMenu = true
        notchPanel.isMovable = false
        notchPanel.isMovableByWindowBackground = false
        notchPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        // Click-through until the pointer is over the visible surface.
        notchPanel.ignoresMouseEvents = true

        let notchRootView = NotchRootView(viewModel: viewModel, screenPresentation: screenPresentation)
        let hostingView = NSHostingView(rootView: notchRootView)
        // Without this the hosting view would resize the panel to its SwiftUI
        // content; the canvas size is owned by NotchGeometry instead.
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: notchLayout.panelFrame.size)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear
        notchPanel.contentView = hostingView

        notchPanel.setFrame(notchLayout.panelFrame, display: false)
        notchPanel.orderFrontRegardless()

        screenPresentation.onCollapsedPillClicked = { [weak self] in
            guard let self else { return }
            self.selectScreenForExpandedSurfaceIfNeeded(preferredDisplayIdentifier: displayIdentifier, forceSelection: true)
            self.viewModel.openChatComposer()
        }
        screenPresentation.onRenderedSurfaceSizeChange = { [weak self, weak notchPanel] _ in
            guard let self else { return }
            self.refreshPointerHitTesting()
            self.invalidateShadowAfterSurfaceAnimation(of: notchPanel)
        }

        return NotchScreenInstance(
            displayIdentifier: displayIdentifier,
            panel: notchPanel,
            screenPresentation: screenPresentation
        )
    }

    private func tearDownAllPanels() {
        for notchScreenInstance in notchScreenInstances {
            notchScreenInstance.panel.orderOut(nil)
            notchScreenInstance.panel.contentView = nil
        }
        notchScreenInstances.removeAll()
    }

    /// The window server caches a non-opaque window's shadow, so it must be
    /// recomputed when the surface changes shape: once now and once after the
    /// grow/shrink animation has settled.
    private func invalidateShadowAfterSurfaceAnimation(of notchPanel: NSPanel?) {
        notchPanel?.invalidateShadow()
        Task { [weak notchPanel] in
            try? await Task.sleep(for: .milliseconds(450))
            notchPanel?.invalidateShadow()
        }
    }

    // MARK: - Expanded screen selection

    /// Picks the screen that shows the expanded surface: the requested one,
    /// else the screen under the pointer, else the main screen. An existing
    /// selection is kept unless `forceSelection` is set, so a reply does not
    /// jump between displays mid-turn.
    private func selectScreenForExpandedSurfaceIfNeeded(
        preferredDisplayIdentifier: CGDirectDisplayID?,
        forceSelection: Bool = false
    ) {
        let hasExistingSelection = notchScreenInstances.contains { $0.screenPresentation.isSelectedForExpandedSurface }
        if hasExistingSelection && !forceSelection { return }

        let pointerLocation = NSEvent.mouseLocation
        let displayIdentifierUnderPointer = NSScreen.screens
            .first(where: { $0.frame.contains(pointerLocation) })?
            .notchDisplayIdentifier
        let chosenDisplayIdentifier = preferredDisplayIdentifier
            ?? displayIdentifierUnderPointer
            ?? NSScreen.main?.notchDisplayIdentifier

        for notchScreenInstance in notchScreenInstances {
            let isChosenScreen = notchScreenInstance.displayIdentifier == chosenDisplayIdentifier
            if notchScreenInstance.screenPresentation.isSelectedForExpandedSurface != isChosenScreen {
                notchScreenInstance.screenPresentation.isSelectedForExpandedSurface = isChosenScreen
            }
        }
    }

    private func clearExpandedScreenSelection() {
        for notchScreenInstance in notchScreenInstances where notchScreenInstance.screenPresentation.isSelectedForExpandedSurface {
            notchScreenInstance.screenPresentation.isSelectedForExpandedSurface = false
        }
    }

    private var selectedNotchScreenInstance: NotchScreenInstance? {
        notchScreenInstances.first { $0.screenPresentation.isSelectedForExpandedSurface }
    }

    // MARK: - Keyboard focus

    private func giveKeyboardFocusToSelectedPanel() {
        selectScreenForExpandedSurfaceIfNeeded(preferredDisplayIdentifier: nil)
        guard let selectedPanel = selectedNotchScreenInstance?.panel else { return }

        let frontmostApplication = NSWorkspace.shared.frontmostApplication
        if frontmostApplication != NSRunningApplication.current {
            previouslyFrontmostApplication = frontmostApplication
        }

        // A non-activating panel that can become key receives typing while the
        // user's app stays frontmost, so Deskbuddy never steals activation.
        selectedPanel.allowsKeyboardFocus = true
        selectedPanel.makeKeyAndOrderFront(nil)
    }

    private func releaseKeyboardFocusFromNotchPanels() {
        var didReleaseKeyboardFocus = false
        for notchScreenInstance in notchScreenInstances {
            let notchPanel = notchScreenInstance.panel
            notchPanel.allowsKeyboardFocus = false
            if notchPanel.isKeyWindow {
                // A key non-activating panel keeps receiving keystrokes even
                // though another app is frontmost. Ordering it out drops key
                // status; ordering it back in (it can no longer become key)
                // keeps the notch visible.
                notchPanel.orderOut(nil)
                notchPanel.orderFrontRegardless()
                didReleaseKeyboardFocus = true
            }
        }

        guard didReleaseKeyboardFocus else { return }
        if let previouslyFrontmostApplication, !previouslyFrontmostApplication.isTerminated {
            // macOS 14 cooperative activation: an active app has to yield
            // before another app's activate() request is honoured.
            if NSApp.isActive {
                NSApp.yieldActivation(to: previouslyFrontmostApplication)
            }
            previouslyFrontmostApplication.activate()
        }
        previouslyFrontmostApplication = nil
    }

    // MARK: - Pointer handling

    private func installPointerMonitors() {
        removePointerMonitors()

        let pointerMovementEventMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]

        // Global events arrive while the pointer is over other apps (our
        // panels are click-through there); local events arrive while the
        // pointer is over a notch panel that is currently hit-testable.
        globalPointerMovementMonitor = NSEvent.addGlobalMonitorForEvents(matching: pointerMovementEventMask) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPointerHitTesting()
            }
        }
        localPointerMovementMonitor = NSEvent.addLocalMonitorForEvents(matching: pointerMovementEventMask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.refreshPointerHitTesting()
            }
            return event
        }

        // A click in another app means "click elsewhere": the composer folds.
        globalClickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.viewModel.isChatComposerOpen else { return }
                self.viewModel.closeChatComposer()
            }
        }
    }

    private func removePointerMonitors() {
        for eventMonitor in [globalPointerMovementMonitor, localPointerMovementMonitor, globalClickOutsideMonitor] {
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
            }
        }
        globalPointerMovementMonitor = nil
        localPointerMovementMonitor = nil
        globalClickOutsideMonitor = nil
    }

    /// Makes each panel hit-testable only while the pointer is over its
    /// visible surface, and tells the view model when the pointer rests on
    /// the expanded surface (which holds off auto-collapse).
    private func refreshPointerHitTesting() {
        let pointerLocation = NSEvent.mouseLocation
        var isPointerOverExpandedSurface = false

        for notchScreenInstance in notchScreenInstances {
            let visibleSurfaceFrame = NotchGeometry.surfaceFrameInScreenCoordinates(
                surfaceSize: notchScreenInstance.screenPresentation.renderedSurfaceSize,
                panelFrame: notchScreenInstance.panel.frame
            )
            let isPointerOverSurface = visibleSurfaceFrame.contains(pointerLocation)
            let shouldIgnoreMouseEvents = !isPointerOverSurface
            if notchScreenInstance.panel.ignoresMouseEvents != shouldIgnoreMouseEvents {
                notchScreenInstance.panel.ignoresMouseEvents = shouldIgnoreMouseEvents
            }

            if isPointerOverSurface
                && viewModel.isExpanded
                && notchScreenInstance.screenPresentation.isSelectedForExpandedSurface {
                isPointerOverExpandedSurface = true
            }
        }

        if viewModel.isPointerHoveringExpandedSurface != isPointerOverExpandedSurface {
            viewModel.isPointerHoveringExpandedSurface = isPointerOverExpandedSurface
        }
    }
}

// MARK: - NSScreen bridging

private extension NSScreen {
    /// Stable per-display identifier, used to keep the expanded surface on the
    /// same display across panel rebuilds.
    var notchDisplayIdentifier: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// Plain values for the AppKit-free NotchGeometry.
    var notchScreenMetrics: NotchScreenMetrics {
        NotchScreenMetrics(
            screenFrame: frame,
            safeAreaTopInset: safeAreaInsets.top,
            auxiliaryTopLeftArea: auxiliaryTopLeftArea,
            auxiliaryTopRightArea: auxiliaryTopRightArea
        )
    }
}
