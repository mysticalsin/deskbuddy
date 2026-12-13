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

/// A hand-written live lesson (a scene-code program) bundled with the app. It is
/// streamed through the same path as a model-authored lesson, so the whole
/// live pipeline can be run with no API key.
struct LiveLessonSample: Equatable {
    /// The last path component of `deskbuddy://lesson/sample/<slug>`.
    let slug: String
    /// The bundled `<fixtureFileName>.js`.
    let fixtureFileName: String
    let topic: String
}

/// Everything a `deskbuddy://lesson/...` link can open.
enum LessonDeepLink: Equatable {
    case staticSample(LessonSample)
    case liveSample(LiveLessonSample)
    case liveTopic(String)

    static let maximumTopicLength = 200
    static let liveSamples = [
        LiveLessonSample(slug: "bicycle", fixtureFileName: "bicycle.live", topic: "how a bicycle drivetrain works"),
    ]

    /// `deskbuddy://lesson/sample/<slug>` (a Visualize sample or a live fixture)
    /// or `deskbuddy://lesson/live?topic=<topic>`. Any other URL returns nil.
    static func parse(_ deepLinkURL: URL) -> LessonDeepLink? {
        guard deepLinkURL.scheme?.lowercased() == "deskbuddy", deepLinkURL.host?.lowercased() == "lesson" else { return nil }
        let pathComponents = deepLinkURL.path.split(separator: "/").map { $0.lowercased() }

        if pathComponents == ["live"] {
            guard let queryItems = URLComponents(url: deepLinkURL, resolvingAgainstBaseURL: false)?.queryItems,
                  let rawTopic = queryItems.first(where: { $0.name == "topic" })?.value else { return nil }
            // "+" is a space in a query string; URLComponents leaves it as is.
            let topic = rawTopic.replacingOccurrences(of: "+", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !topic.isEmpty else { return nil }
            return .liveTopic(String(topic.prefix(maximumTopicLength)))
        }

        guard pathComponents.count == 2, pathComponents[0] == "sample" else { return nil }
        if let staticSample = LessonSampleCatalog.samples.first(where: { $0.slug == pathComponents[1] }) {
            return .staticSample(staticSample)
        }
        if let liveSample = liveSamples.first(where: { $0.slug == pathComponents[1] }) {
            return .liveSample(liveSample)
        }
        return nil
    }
}
