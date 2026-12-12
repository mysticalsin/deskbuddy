//
//  AgentEdgeShelfWindowManager.swift
//  leanring-buddy
//
//  The jobs shelf on the right edge of the screen the pointer is on. One
//  borderless, non-activating panel at level 27 (just above the notch at 26)
//  joins every Space. Collapsed, it shows a slim rail of job status dots;
//  hovering the rail fans it out into job cards. It is hidden while there are
//  no jobs.
//
//  Mouse: the panel is a transparent canvas taller and wider than what is
//  drawn, so it stays click-through (`ignoresMouseEvents`) except while the
//  pointer is over the visible surface, like the notch. Keyboard: the panel
//  may become key only while it is expanded, and then only when a text field
//  is clicked (`becomesKeyOnlyIfNeeded`), so buttons never take focus; when
//  the answer field loses focus, focus goes back to the previous app.
//

import AppKit
import Combine
import SwiftUI

/// Shared between the window manager and the SwiftUI shelf view.
@MainActor
final class AgentEdgeShelfPresentation: ObservableObject {
    @Published var isExpanded = false
    /// Set by the view while a question's answer field has keyboard focus.
    @Published var isAnswerFieldFocused = false

    var onRenderedSurfaceSizeChange: ((CGSize) -> Void)?
    var onOpenJobDetailRequested: ((String) -> Void)?

    private(set) var renderedSurfaceSize: CGSize = .zero

    func reportRenderedSurfaceSize(_ newRenderedSurfaceSize: CGSize) {
        guard renderedSurfaceSize != newRenderedSurfaceSize else { return }
        renderedSurfaceSize = newRenderedSurfaceSize
        onRenderedSurfaceSizeChange?(newRenderedSurfaceSize)
    }
}

/// Non-activating panel that can take typing only on request.
private final class AgentEdgeShelfPanel: NSPanel {
    var allowsKeyboardFocus = false

    override var canBecomeKey: Bool { allowsKeyboardFocus }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AgentEdgeShelfWindowManager {
    /// statusBar (25) + 2: above the notch (26) so cards can pass over the
    /// menu bar, below the drawing canvas (999) and cursor overlay (1000).
    static let edgeShelfWindowLevel = NSWindow.Level(rawValue: 27)
    /// Wide enough for the expanded deck plus its shadow.
    static let canvasWidth: CGFloat = 360
    /// Extra hover slop to the left of the rail, so the thin rail is easy to hit.
    static let railHoverSlop: CGFloat = 8
    /// How long the pointer may leave the deck before it folds back.
    static let collapseDelayAfterPointerLeaves: Duration = .milliseconds(350)

    private let jobsController: AgentJobsController
    private let presentation = AgentEdgeShelfPresentation()
    private let noteWindowManager: AgentJobNoteWindowManager

    private var shelfPanel: AgentEdgeShelfPanel?
    private var currentScreenDisplayIdentifier: CGDirectDisplayID?
    private var isShelfEnabled = false

    private var globalPointerMovementMonitor: Any?
    private var localPointerMovementMonitor: Any?
    private var globalClickOutsideMonitor: Any?
    private var screenParametersObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()
    private var pendingCollapseTask: Task<Void, Never>?

    /// The app that had keyboard focus before an answer field took it.
    private var previouslyFrontmostApplication: NSRunningApplication?

    init(jobsController: AgentJobsController) {
        self.jobsController = jobsController
        self.noteWindowManager = AgentJobNoteWindowManager(jobsController: jobsController)

        presentation.onOpenJobDetailRequested = { [weak self] jobID in
            self?.noteWindowManager.showNote(forJobID: jobID)
        }
        presentation.onRenderedSurfaceSizeChange = { [weak self] _ in
            self?.refreshPointerHitTesting()
            self?.shelfPanel?.invalidateShadow()
        }
        observeState()
    }

    // MARK: - Public API

    /// Shows the shelf whenever jobs exist, until `stop()`.
    func start() {
        isShelfEnabled = true
        installPointerMonitors()
        if screenParametersObserver == nil {
            screenParametersObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.positionPanelOnScreen(self?.screenUnderPointer(), forceReposition: true)
                }
            }
        }
        refreshShelfVisibility()
    }

    func stop() {
        isShelfEnabled = false
        collapse()
        removePointerMonitors()
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
        shelfPanel?.orderOut(nil)
    }

    /// Opens the note window for a job (for example from a notch "Show me").
    func showNote(forJobID jobID: String) {
        noteWindowManager.showNote(forJobID: jobID)
    }

    // MARK: - State observation

    private func observeState() {
        // Published values arrive at willSet time; hopping to the main queue
        // lets the controller finish updating first.
        jobsController.$jobs
            .map(\.isEmpty)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshShelfVisibility()
            }
            .store(in: &cancellables)

        presentation.$isAnswerFieldFocused
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isAnswerFieldFocused in
                guard let self else { return }
                if isAnswerFieldFocused {
                    self.rememberFrontmostApplicationForFocusReturn()
                } else {
                    self.releaseKeyboardFocus()
                }
            }
            .store(in: &cancellables)

        presentation.$isExpanded
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isExpanded in
                guard let self else { return }
                self.shelfPanel?.allowsKeyboardFocus = isExpanded
                if !isExpanded {
                    self.releaseKeyboardFocus()
                }
            }
            .store(in: &cancellables)
    }

    private func refreshShelfVisibility() {
        let shouldShowShelf = isShelfEnabled && !jobsController.jobs.isEmpty
        if shouldShowShelf {
            let shelfPanel = shelfPanel ?? makeShelfPanel()
            if !shelfPanel.isVisible {
                positionPanelOnScreen(screenUnderPointer(), forceReposition: true)
                shelfPanel.orderFrontRegardless()
            }
        } else {
            collapse()
            shelfPanel?.orderOut(nil)
        }
        refreshPointerHitTesting()
    }

    // MARK: - Panel

    private func makeShelfPanel() -> AgentEdgeShelfPanel {
        let newShelfPanel = AgentEdgeShelfPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.canvasWidth, height: 400),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Follows "Show in screen recordings" (Settings → General).
        HomeSettingsStore.shared.registerWindowForScreenRecordingVisibility(newShelfPanel)
        newShelfPanel.level = Self.edgeShelfWindowLevel
        newShelfPanel.isFloatingPanel = true
        newShelfPanel.becomesKeyOnlyIfNeeded = true
        newShelfPanel.isOpaque = false
        newShelfPanel.backgroundColor = .clear
        newShelfPanel.hasShadow = true
        newShelfPanel.hidesOnDeactivate = false
        newShelfPanel.isReleasedWhenClosed = false
        newShelfPanel.isExcludedFromWindowsMenu = true
        newShelfPanel.isMovable = false
        newShelfPanel.isMovableByWindowBackground = false
        newShelfPanel.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary, .ignoresCycle]
        newShelfPanel.ignoresMouseEvents = true

        let hostingView = NSHostingView(rootView: AgentEdgeShelfView(jobsController: jobsController, presentation: presentation))
        // The canvas size belongs to this manager, not to the SwiftUI content.
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear
        newShelfPanel.contentView = hostingView

        shelfPanel = newShelfPanel
        return newShelfPanel
    }

    /// Hugs the right edge of `screen`, spanning its usable height (menu bar
    /// and Dock excluded). Only moves to another screen while collapsed, so
    /// an open deck never jumps away from the pointer.
    private func positionPanelOnScreen(_ screen: NSScreen?, forceReposition: Bool) {
        guard let shelfPanel, let screen else { return }
        let screenDisplayIdentifier = screen.edgeShelfDisplayIdentifier
        if !forceReposition {
            guard !presentation.isExpanded, screenDisplayIdentifier != currentScreenDisplayIdentifier else { return }
        }
        currentScreenDisplayIdentifier = screenDisplayIdentifier

        let visibleFrame = screen.visibleFrame
        let verticalMargin: CGFloat = 24
        let canvasFrame = NSRect(
            x: visibleFrame.maxX - Self.canvasWidth,
            y: visibleFrame.minY + verticalMargin,
            width: Self.canvasWidth,
            height: max(visibleFrame.height - verticalMargin * 2, 200)
        )
        shelfPanel.setFrame(canvasFrame, display: true)
        shelfPanel.contentView?.frame = NSRect(origin: .zero, size: canvasFrame.size)
    }

    private func screenUnderPointer() -> NSScreen? {
        let pointerLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { $0.frame.contains(pointerLocation) }) ?? NSScreen.main
    }

    // MARK: - Expand and collapse

    private func expand() {
        pendingCollapseTask?.cancel()
        pendingCollapseTask = nil
        guard !presentation.isExpanded else { return }
        presentation.isExpanded = true
    }

    private func scheduleCollapse() {
        guard presentation.isExpanded, pendingCollapseTask == nil else { return }
        pendingCollapseTask = Task { [weak self] in
            try? await Task.sleep(for: Self.collapseDelayAfterPointerLeaves)
            guard let self, !Task.isCancelled else { return }
            self.pendingCollapseTask = nil
            // Typing an answer keeps the deck open even if the pointer drifts.
            guard !self.presentation.isAnswerFieldFocused else { return }
            self.collapse()
        }
    }

    private func collapse() {
        pendingCollapseTask?.cancel()
        pendingCollapseTask = nil
        if presentation.isAnswerFieldFocused {
            presentation.isAnswerFieldFocused = false
        }
        if presentation.isExpanded {
            presentation.isExpanded = false
        }
    }

    // MARK: - Keyboard focus

    private func rememberFrontmostApplicationForFocusReturn() {
        let frontmostApplication = NSWorkspace.shared.frontmostApplication
        if frontmostApplication != NSRunningApplication.current {
            previouslyFrontmostApplication = frontmostApplication
        }
    }

    private func releaseKeyboardFocus() {
        guard let shelfPanel, shelfPanel.isKeyWindow else {
            previouslyFrontmostApplication = nil
            return
        }
        // A key non-activating panel keeps receiving keystrokes even though
        // another app is frontmost. Ordering out drops key status; ordering
        // back in keeps the shelf on screen.
        shelfPanel.orderOut(nil)
        if isShelfEnabled && !jobsController.jobs.isEmpty {
            shelfPanel.orderFrontRegardless()
        }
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

        // Global events arrive while the pointer is over other apps (the
        // panel is click-through there); local ones while it is over the
        // panel itself.
        globalPointerMovementMonitor = NSEvent.addGlobalMonitorForEvents(matching: pointerMovementEventMask) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handlePointerMoved()
            }
        }
        localPointerMovementMonitor = NSEvent.addLocalMonitorForEvents(matching: pointerMovementEventMask) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePointerMoved()
            }
            return event
        }
        // A click in another app folds the deck (and ends any answer typing).
        globalClickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.collapse()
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

    private func handlePointerMoved() {
        guard isShelfEnabled, shelfPanel?.isVisible == true else { return }
        if !presentation.isExpanded {
            positionPanelOnScreen(screenUnderPointer(), forceReposition: false)
        }
        refreshPointerHitTesting()
    }

    /// The visible surface is right-aligned and vertically centred in the
    /// canvas (see AgentEdgeShelfView).
    private func visibleSurfaceFrameInScreenCoordinates() -> NSRect? {
        guard let shelfPanel else { return nil }
        let renderedSurfaceSize = presentation.renderedSurfaceSize
        guard renderedSurfaceSize.width > 0, renderedSurfaceSize.height > 0 else { return nil }
        let panelFrame = shelfPanel.frame
        let surfaceFrame = NSRect(
            x: panelFrame.maxX - renderedSurfaceSize.width,
            y: panelFrame.midY - renderedSurfaceSize.height / 2,
            width: renderedSurfaceSize.width,
            height: renderedSurfaceSize.height
        )
        // The collapsed rail is thin, so give it a little slop to the left.
        return presentation.isExpanded
            ? surfaceFrame
            : surfaceFrame.insetBy(dx: -Self.railHoverSlop, dy: -Self.railHoverSlop)
    }

    private func refreshPointerHitTesting() {
        guard let shelfPanel else { return }
        let isPointerOverSurface = shelfPanel.isVisible
            && (visibleSurfaceFrameInScreenCoordinates()?.contains(NSEvent.mouseLocation) ?? false)

        let shouldIgnoreMouseEvents = !isPointerOverSurface
        if shelfPanel.ignoresMouseEvents != shouldIgnoreMouseEvents {
            shelfPanel.ignoresMouseEvents = shouldIgnoreMouseEvents
        }

        if isPointerOverSurface {
            expand()
        } else {
            scheduleCollapse()
        }
    }
}

private extension NSScreen {
    var edgeShelfDisplayIdentifier: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
