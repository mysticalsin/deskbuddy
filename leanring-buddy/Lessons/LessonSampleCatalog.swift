//
//  LessonSampleCatalog.swift
//  leanring-buddy
//
//  Pure (Foundation-only). The two Visualize lessons bundled with the app
//  (`Lessons/Samples/<bundledFileName>.html`) and the
//  `deskbuddy://lesson/sample/<slug>` link that opens one.
//

import Foundation

struct LessonSample: Equatable {
    /// The last path component of the deep link.
    let slug: String
    /// The vendored HTML file's name without extension.
    let bundledFileName: String
    /// Shown in the panel header until the page reports its own title.
    let displayTitle: String
    /// Reads after "Let's look at how ...", e.g. "a jet engine".
    let spokenTopic: String
}

enum LessonSampleCatalog {
    static let samples: [LessonSample] = [
        LessonSample(slug: "turbofan", bundledFileName: "turbofan-studio", displayTitle: "How a Jet Engine Works", spokenTopic: "a jet engine"),
        LessonSample(slug: "lru", bundledFileName: "lru-studio", displayTitle: "How an LRU Cache Works", spokenTopic: "an LRU cache"),
    ]

    /// The sample a `deskbuddy://lesson/sample/<slug>` link points at, or nil
    /// for any other URL (including settings links, which share the scheme).
    static func sample(forDeepLink deepLinkURL: URL) -> LessonSample? {
        guard deepLinkURL.scheme?.lowercased() == "deskbuddy", deepLinkURL.host?.lowercased() == "lesson" else { return nil }
        // `deskbuddy://lesson/sample/lru` has host "lesson" and path "/sample/lru".
        let pathComponents = deepLinkURL.path.split(separator: "/").map { $0.lowercased() }
        guard pathComponents.count == 2, pathComponents[0] == "sample" else { return nil }
        return samples.first { $0.slug == pathComponents[1] }
    }
}
