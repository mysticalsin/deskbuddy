//
//  LessonContract.swift
//  leanring-buddy
//
//  Pure (Foundation-only). The Deskbuddy Lesson Contract: what a lesson page
//  tells the app. Every lesson, bundled or generated, exposes Visualize's
//  `window.__studio` (`steps`, `seekStep(k)`, `pause()`); the injected script
//  reads it and posts exactly three message types to the `deskbuddyLesson`
//  handler: `ready {steps, title, variant}`, `stepChanged {index}` and
//  `error {message}`. Nothing else crosses the bridge.
//

import Foundation

/// A part label the director attaches to a step ("Rear power turbine").
/// `target` is the director's part key (`rear_turbine`); `label` is the text
/// shown on the pill.
struct LessonCallout: Equatable {
    let target: String
    let label: String
}

/// One step of a lesson, with the narration already resolved for the
/// variant the page is showing.
struct LessonStep: Equatable {
    let index: Int
    let title: String
    /// The line spoken (or shown as a subtitle) for this step.
    let narration: String
    /// The part labels for this step (the director allows at most two).
    var callouts: [LessonCallout] = []

    /// Decodes the `window.__studio.steps` array the page reports.
    /// Visualize keeps an optional per-variant line in `narrationByVariant`;
    /// the current variant's line wins, then the plain `narration`. When both
    /// are blank the title is used, which is what the page's own subtitle does.
    static func decodeSteps(fromJSONArray rawSteps: [Any], currentVariant: String?) -> [LessonStep] {
        rawSteps.enumerated().map { arrayPosition, rawStep in
            let stepFields = rawStep as? [String: Any] ?? [:]
            let stepTitle = (stepFields["title"] as? String) ?? ""
            let plainNarration = (stepFields["narration"] as? String) ?? ""

            var chosenNarration = plainNarration
            if let currentVariant,
               let narrationByVariant = stepFields["narrationByVariant"] as? [String: Any],
               let variantNarration = narrationByVariant[currentVariant] as? String,
               !variantNarration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chosenNarration = variantNarration
            }
            if chosenNarration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chosenNarration = stepTitle
            }

            // The director numbers steps itself, but fall back to the array
            // position so a page that leaves `step` out still works.
            let reportedIndex = (stepFields["step"] as? NSNumber)?.intValue
            let stepCallouts: [LessonCallout] = ((stepFields["callouts"] as? [Any]) ?? []).compactMap { rawCallout in
                guard let calloutFields = rawCallout as? [String: Any],
                      let calloutLabel = calloutFields["label"] as? String,
                      !calloutLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return LessonCallout(target: (calloutFields["target"] as? String) ?? "", label: calloutLabel)
            }
            return LessonStep(index: reportedIndex ?? arrayPosition, title: stepTitle, narration: chosenNarration, callouts: stepCallouts)
        }
    }
}

/// A message from the lesson page.
enum LessonPageMessage: Equatable {
    case ready(steps: [LessonStep], title: String)
    case stepChanged(index: Int)
    case error(message: String)
    /// Live lessons: the page ran a `say()`; `index` is the beat number (0-based, in order).
    case liveBeat(index: Int, say: String)
    /// Live lessons: the page ran `photo("query")` in beat `beatIndex`.
    case livePhoto(beatIndex: Int, query: String)
    /// Live lessons: the page scanned the last of the model's text; every beat it will ever make has been reported.
    case liveFinished
    /// The pointer moved on to or off a solid part of the object. The panel manager caches it so a mouse-down can be
    /// told apart (orbit the object, or move the panel) without asking the page and waiting for the answer.
    case pointerOverObject(isOver: Bool)

    /// Parses the body of a `deskbuddyLesson` script message. Anything that
    /// is not one of the known shapes returns nil and is dropped.
    static func parse(body: Any) -> LessonPageMessage? {
        guard let fields = body as? [String: Any], let messageType = fields["type"] as? String else { return nil }
        switch messageType {
        case "ready":
            guard let rawSteps = fields["steps"] as? [Any] else { return nil }
            let steps = LessonStep.decodeSteps(fromJSONArray: rawSteps, currentVariant: fields["variant"] as? String)
            return .ready(steps: steps, title: (fields["title"] as? String) ?? "")
        case "stepChanged":
            guard let stepIndex = (fields["index"] as? NSNumber)?.intValue else { return nil }
            return .stepChanged(index: stepIndex)
        case "error":
            return .error(message: (fields["message"] as? String) ?? "The lesson reported an error.")
        case "liveBeat":
            guard let beatIndex = (fields["index"] as? NSNumber)?.intValue, beatIndex >= 0,
                  let spokenText = fields["say"] as? String,
                  !spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return .liveBeat(index: beatIndex, say: spokenText)
        case "livePhoto":
            guard let beatIndex = (fields["beatIndex"] as? NSNumber)?.intValue, beatIndex >= 0,
                  let query = fields["query"] as? String,
                  !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return .livePhoto(beatIndex: beatIndex, query: query)
        case "liveFinished":
            return .liveFinished
        case "pointerOverObject":
            guard let isOver = (fields["isOver"] as? NSNumber)?.boolValue else { return nil }
            return .pointerOverObject(isOver: isOver)
        default:
            return nil
        }
    }
}
