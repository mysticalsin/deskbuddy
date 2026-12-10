//
//  IntegrationsWindowManager.swift
//  leanring-buddy
//
//  Shows `IntegrationsSettingsView` in a normal titled "Integrations" window.
//  One window at most: asking again brings the existing one to the front.
//

import AppKit
import SwiftUI

@MainActor
final class IntegrationsWindowManager: NSObject, NSWindowDelegate {
    private let integrationsController: IntegrationsController
    private let leadingSectionProvider: (() -> AnyView)?
    private var integrationsWindow: NSWindow?

    init(integrationsController: IntegrationsController, leadingSectionProvider: (() -> AnyView)? = nil) {
        self.integrationsController = integrationsController
        self.leadingSectionProvider = leadingSectionProvider
    }

    func showIntegrationsWindow() {
        let windowToShow = integrationsWindow ?? makeIntegrationsWindow()
        integrationsWindow = windowToShow

        // Deskbuddy is a menu bar app; a regular window has to activate it to
        // come to the front and take typing.
        NSApp.activate()
        windowToShow.makeKeyAndOrderFront(nil)

        Task { await integrationsController.refresh() }
    }

    private func makeIntegrationsWindow() -> NSWindow {
        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Integrations"
        newWindow.isReleasedWhenClosed = false
        newWindow.minSize = NSSize(width: 460, height: 420)
        newWindow.level = .normal
        newWindow.appearance = NSAppearance(named: .darkAqua)
        newWindow.backgroundColor = NSColor(DS.Colors.background)
        newWindow.delegate = self
        newWindow.contentView = NSHostingView(rootView: IntegrationsSettingsView(
            integrationsController: integrationsController,
            leadingSection: leadingSectionProvider?()
        ))
        newWindow.center()
        return newWindow
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow, closingWindow === integrationsWindow else { return }
        integrationsWindow = nil
    }
}
