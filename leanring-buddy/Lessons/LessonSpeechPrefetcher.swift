//
//  LessonSpeechPrefetcher.swift
//  leanring-buddy
//
//  Foundation-only. Keeps the audio for the next lesson line ready so it can
//  start right after the current one ends (no network wait between steps).
//  `prefetch(text:)` starts the download, `audio(forText:)` returns the clip
//  (waiting for an in-flight download, or fetching when nothing was
//  prefetched). At most `maximumClipCount` clips are kept, keyed by text.
//

import Foundation

/// A tiny insertion-ordered cache: storing a text again refreshes it, and the
/// oldest text is evicted when there are more than `maximumClipCount`.
struct LessonAudioClipCache {
    let maximumClipCount: Int
    private var clipsByText: [String: Data] = [:]
    private var textsOldestFirst: [String] = []

    // `nonisolated` because the app target isolates types to the main actor by default,
    // and the prefetcher's own nonisolated init builds this value.
    nonisolated init(maximumClipCount: Int) {
        self.maximumClipCount = maximumClipCount
    }

    var count: Int { clipsByText.count }

    func clip(forText text: String) -> Data? {
        clipsByText[text]
    }

    mutating func store(_ clip: Data, forText text: String) {
        textsOldestFirst.removeAll { $0 == text }
        textsOldestFirst.append(text)
        clipsByText[text] = clip
        while textsOldestFirst.count > maximumClipCount {
            let evictedText = textsOldestFirst.removeFirst()
            clipsByText[evictedText] = nil
        }
    }

    mutating func removeAll() {
        clipsByText.removeAll()
        textsOldestFirst.removeAll()
    }
}

@MainActor
final class LessonSpeechPrefetcher {
    private let fetchAudio: @Sendable (String) async throws -> Data
    private var clipCache: LessonAudioClipCache
    private var inFlightFetchesByText: [String: Task<Data, Error>] = [:]

    /// `fetchAudio` does the network work (for the app: ElevenLabs through the worker).
    nonisolated init(maximumClipCount: Int, fetchAudio: @escaping @Sendable (String) async throws -> Data) {
        self.clipCache = LessonAudioClipCache(maximumClipCount: maximumClipCount)
        self.fetchAudio = fetchAudio
    }

    /// Starts downloading `text`'s audio unless it is cached or already coming.
    /// Failures are swallowed here; `audio(forText:)` fetches again and throws.
    func prefetch(text: String) {
        guard clipCache.clip(forText: text) == nil, inFlightFetchesByText[text] == nil else { return }
        let fetchTask = makeFetchTask(forText: text)
        // Nobody awaits a pure prefetch, so mark any failure as handled.
        Task { _ = try? await fetchTask.value }
    }

    func audio(forText text: String) async throws -> Data {
        if let cachedClip = clipCache.clip(forText: text) { return cachedClip }
        if let inFlightFetch = inFlightFetchesByText[text] { return try await inFlightFetch.value }
        return try await makeFetchTask(forText: text).value
    }

    /// Drops every cached clip and cancels downloads still running (lesson closed).
    func reset() {
        for inFlightFetch in inFlightFetchesByText.values { inFlightFetch.cancel() }
        inFlightFetchesByText.removeAll()
        clipCache.removeAll()
    }

    private func makeFetchTask(forText text: String) -> Task<Data, Error> {
        let fetchTask = Task { [fetchAudio] () throws -> Data in
            let fetchedClip = try await fetchAudio(text)
            self.clipCache.store(fetchedClip, forText: text)
            self.inFlightFetchesByText[text] = nil
            return fetchedClip
        }
        inFlightFetchesByText[text] = fetchTask
        // A failed fetch must not stay registered as in flight.
        Task {
            if case .failure = await fetchTask.result {
                self.inFlightFetchesByText[text] = nil
            }
        }
        return fetchTask
    }
}
