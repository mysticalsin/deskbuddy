//
//  LessonNavigationPolicy.swift
//  leanring-buddy
//
//  Pure (Foundation-only). Decides what to do with every URL the lesson web
//  view tries to load. A lesson is one file; it has no business navigating
//  anywhere else. Only that file and about:blank load inside the web view. A
//  link the user clicked (http or https) opens in their default browser, and
//  everything else, including script-driven loads, is cancelled.
//

import Foundation

enum LessonNavigationDecision: Equatable {
    case allow
    /// Cancel in the web view and open the address in the default browser.
    case openInDefaultBrowser
    case cancel
}

enum LessonNavigationPolicy {
    static func decision(for requestedURL: URL?, isUserClickedLink: Bool, lessonFileURL: URL) -> LessonNavigationDecision {
        guard let requestedURL else { return .cancel }

        if requestedURL.absoluteString == "about:blank" { return .allow }

        if requestedURL.isFileURL {
            // Compare the path only, so an in-page "#fragment" still counts as the lesson itself.
            let isLessonFile = requestedURL.standardizedFileURL.path == lessonFileURL.standardizedFileURL.path
            return isLessonFile ? .allow : .cancel
        }

        let scheme = requestedURL.scheme?.lowercased()
        if (scheme == "http" || scheme == "https") && isUserClickedLink {
            return .openInDefaultBrowser
        }
        return .cancel
    }
}
