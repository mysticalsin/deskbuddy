//
//  PaywallWindowManager.swift
//  leanring-buddy
//
//  Owns the single floating paywall window for `PlanController`: created on
//  first `show()`, reused (and brought to front) while open, released on close.
//  Closing by any route (button or title bar) reports back through
//  `PlanController.paywallWindowDidClose()`.
//

import AppKit
import SwiftUI

@MainActor
final class PaywallWindowManager: NSObject, NSWindowDelegate {
    private unowned let planController: PlanController
    private var paywallWindow: NSWindow?

    init(planController: PlanController) {
        self.planController = planController
        super.init()
    }

    func show() {
        if let existingWindow = paywallWindow {
            existingWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hostingView = NSHostingView(rootView: PaywallView(
            planController: planController,
            authManager: AuthManager.shared,
            onDismiss: { [weak self] in self?.close() }
        ))
        let newWindow = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 320),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.title = String(localized: "Upgrade Deskbuddy")
        newWindow.titlebarAppearsTransparent = true
        newWindow.isReleasedWhenClosed = false
        newWindow.isFloatingPanel = true
        newWindow.level = .floating
        newWindow.hidesOnDeactivate = false
        newWindow.appearance = NSAppearance(named: .darkAqua)
        newWindow.contentView = hostingView
        newWindow.setContentSize(hostingView.fittingSize)
        newWindow.delegate = self
        newWindow.center()
        paywallWindow = newWindow

        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        paywallWindow?.close()
    }

    func windowWillClose(_ notification: Notification) {
        paywallWindow?.delegate = nil
        paywallWindow = nil
        planController.paywallWindowDidClose()
    }
}
