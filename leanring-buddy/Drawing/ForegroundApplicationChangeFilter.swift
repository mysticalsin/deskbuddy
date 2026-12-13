//
//  ForegroundApplicationChangeFilter.swift
//  leanring-buddy
//
//  Pure (Foundation-only). Decides whether an app activation really changed
//  what is on screen under a drawing. Deskbuddy's own panel, notch composer
//  and consent cards hand focus back to the app that was already in front
//  when they close; that re-activation must not clear the drawing. Only a
//  different app coming forward, or a Space change, counts.
//

import Foundation

struct ForegroundApplicationChangeFilter {
    let ownProcessIdentifier: pid_t
    /// The last app other than Deskbuddy that was in front.
    private(set) var lastForeignForegroundProcessIdentifier: pid_t?

    init(ownProcessIdentifier: pid_t, initialForegroundProcessIdentifier: pid_t?) {
        self.ownProcessIdentifier = ownProcessIdentifier
        self.lastForeignForegroundProcessIdentifier =
            initialForegroundProcessIdentifier == ownProcessIdentifier ? nil : initialForegroundProcessIdentifier
    }

    /// `activatedProcessIdentifier` is nil for a Space change, which always counts.
    mutating func isScreenContentChange(activatedProcessIdentifier: pid_t?) -> Bool {
        guard let activatedProcessIdentifier else { return true }
        if activatedProcessIdentifier == ownProcessIdentifier { return false }
        if activatedProcessIdentifier == lastForeignForegroundProcessIdentifier { return false }
        lastForeignForegroundProcessIdentifier = activatedProcessIdentifier
        return true
    }
}
