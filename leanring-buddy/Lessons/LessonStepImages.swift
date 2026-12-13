//
//  LessonStepImages.swift
//  leanring-buddy
//
//  Pure (Foundation-only). Real photos beside a lesson's object. A lesson can
//  ship a manifest (`Lessons/Samples/<slug>.images.json`) that maps a step
//  index to an image query:
//
//      {"steps": {"0": "turbofan engine cutaway", "5": "turbine blades"}}
//
//  While that step is spoken the narrator shows the first search result as a
//  borderless floating photo; it fades out when the step ends. The search is
//  the existing worker `/images/search` (via `ImageSearchClient`), never a new
//  one, and the photo is downloaded by the app and drawn natively, so the web
//  view's network block stays in place.
//
//  `LessonStepImageTimeline` decides when to search and when to show or hide:
//  inputs in, commands out, like `LessonNarrationPlan`.
//

import Foundation

struct LessonImageManifest: Equatable {
    let queriesByStepIndex: [Int: String]

    // `nonisolated` because it is a default argument of a main-actor initializer.
    nonisolated static let empty = LessonImageManifest(queriesByStepIndex: [:])

    /// Reads `{"steps": {"<index>": "<query>"}}`. Keys that are not
    /// non-negative integers, and blank queries, are dropped. Returns nil when
    /// the data is not JSON or has no `steps` object.
    static func decode(from data: Data) -> LessonImageManifest? {
        guard let rootObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawQueriesByKey = rootObject["steps"] as? [String: Any] else { return nil }

        var queriesByStepIndex: [Int: String] = [:]
        for (rawKey, rawQuery) in rawQueriesByKey {
            guard let stepIndex = Int(rawKey), stepIndex >= 0,
                  let query = (rawQuery as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !query.isEmpty else { continue }
            queriesByStepIndex[stepIndex] = query
        }
        return LessonImageManifest(queriesByStepIndex: queriesByStepIndex)
    }

    func query(forStep stepIndex: Int) -> String? {
        queriesByStepIndex[stepIndex]
    }
}

enum LessonStepImageTimelineInput: Equatable {
    /// The scene moved to this step (the narrator's `seekStep`).
    case stepBegan(Int)
    /// The next step is known; search for its photo early.
    case prefetchStep(Int)
    case imageReady(stepIndex: Int)
    case imageFailed(stepIndex: Int)
    /// Live lessons: a streamed beat carried a `photo` op with this query.
    case queryAvailable(stepIndex: Int, query: String)
    /// Speech stopped for any reason: paused, finished, skipped or closed.
    case speechStopped
}

enum LessonStepImageTimelineCommand: Equatable {
    case fetchImage(query: String, stepIndex: Int)
    case showImage(stepIndex: Int)
    case hideImage
}

struct LessonStepImageTimeline {
    private let manifest: LessonImageManifest
    /// Steps already searched (or being searched). A step is searched once per lesson.
    private var requestedSteps: Set<Int> = []
    /// Queries that arrived while a live lesson streamed (the manifest is empty then).
    private var streamedQueriesByStepIndex: [Int: String] = [:]
    private var readySteps: Set<Int> = []
    /// The step being spoken; nil once speech stopped, so a late image never pops up.
    private var currentStepIndex: Int?
    private var visibleStepIndex: Int?

    init(manifest: LessonImageManifest) {
        self.manifest = manifest
    }

    mutating func handle(_ input: LessonStepImageTimelineInput) -> [LessonStepImageTimelineCommand] {
        switch input {
        case .stepBegan(let stepIndex):
            currentStepIndex = stepIndex
            if readySteps.contains(stepIndex) {
                visibleStepIndex = stepIndex
                return [.showImage(stepIndex: stepIndex)]
            }
            var commands: [LessonStepImageTimelineCommand] = []
            if visibleStepIndex != nil {
                visibleStepIndex = nil
                commands.append(.hideImage)
            }
            commands.append(contentsOf: fetchCommandIfNeeded(forStep: stepIndex))
            return commands

        case .prefetchStep(let stepIndex):
            return fetchCommandIfNeeded(forStep: stepIndex)

        case .imageReady(let stepIndex):
            readySteps.insert(stepIndex)
            guard currentStepIndex == stepIndex else { return [] }
            visibleStepIndex = stepIndex
            return [.showImage(stepIndex: stepIndex)]

        case .queryAvailable(let stepIndex, let rawQuery):
            let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, streamedQueriesByStepIndex[stepIndex] == nil else { return [] }
            streamedQueriesByStepIndex[stepIndex] = query
            return fetchCommandIfNeeded(forStep: stepIndex)

        case .imageFailed:
            // Stays "requested": a failed search is not retried within the lesson.
            return []

        case .speechStopped:
            currentStepIndex = nil
            guard visibleStepIndex != nil else { return [] }
            visibleStepIndex = nil
            return [.hideImage]
        }
    }

    private mutating func fetchCommandIfNeeded(forStep stepIndex: Int) -> [LessonStepImageTimelineCommand] {
        guard let query = manifest.query(forStep: stepIndex) ?? streamedQueriesByStepIndex[stepIndex], !requestedSteps.contains(stepIndex) else { return [] }
        requestedSteps.insert(stepIndex)
        return [.fetchImage(query: query, stepIndex: stepIndex)]
    }
}
