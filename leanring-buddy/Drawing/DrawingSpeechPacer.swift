//
//  DrawingSpeechPacer.swift
//  leanring-buddy
//
//  Decides when each mark is drawn so the drawing keeps pace with the voice.
//  Beats are spoken back to back. Within a beat, marks are spread evenly
//  across that beat's speech and start a little before their slot (the lead)
//  so the pen is already moving when the words arrive. Pure scheduling: no
//  timers, no AppKit.
//

import Foundation

nonisolated struct ScheduledMarkReveal: Equatable, Sendable {
    let beatIndex: Int
    let markIndexInBeat: Int
    /// Seconds after speech starts at which this mark begins to draw.
    let startTime: TimeInterval
    /// How long the stroke reveal takes.
    let duration: TimeInterval
}

nonisolated struct DrawingSpeechPacer {
    /// Typical TTS speaking rate, used when a beat's audio length is unknown.
    static let estimatedSpokenWordsPerSecond: Double = 2.6
    /// Marks start this much before their slot in the speech.
    static let revealLeadTime: TimeInterval = 0.12
    /// A reveal never animates faster or slower than these bounds, so a long
    /// sentence does not turn one circle into a slow crawl.
    static let minimumRevealDuration: TimeInterval = 0.25
    static let maximumRevealDuration: TimeInterval = 0.9
    /// A silent beat (no text, no known audio) still gets this long per mark.
    static let silentBeatSecondsPerMark: TimeInterval = 0.5

    /// - Parameter beatSpeechDurations: Measured audio length of each beat. Pass
    ///   nil, or a shorter array, or a non-positive value for a beat, to fall
    ///   back to the words-per-second estimate for those beats.
    func schedule(beats: [DrawingBeat], beatSpeechDurations: [TimeInterval]?) -> [ScheduledMarkReveal] {
        var scheduledReveals: [ScheduledMarkReveal] = []
        var beatStartTime: TimeInterval = 0

        for (beatIndex, beat) in beats.enumerated() {
            let beatDuration = speechDuration(forBeatAt: beatIndex, beat: beat, beatSpeechDurations: beatSpeechDurations)
            let markCount = beat.marks.count
            if markCount > 0 {
                let slotDuration = beatDuration / Double(markCount)
                let revealDuration = min(max(slotDuration * 0.85, Self.minimumRevealDuration), Self.maximumRevealDuration)
                for markIndex in 0..<markCount {
                    let slotStartTime = beatStartTime + slotDuration * Double(markIndex)
                    scheduledReveals.append(ScheduledMarkReveal(
                        beatIndex: beatIndex,
                        markIndexInBeat: markIndex,
                        startTime: max(0, slotStartTime - Self.revealLeadTime),
                        duration: revealDuration
                    ))
                }
            }
            beatStartTime += beatDuration
        }
        return scheduledReveals
    }

    func speechDuration(forBeatAt beatIndex: Int, beat: DrawingBeat, beatSpeechDurations: [TimeInterval]?) -> TimeInterval {
        if let beatSpeechDurations, beatIndex < beatSpeechDurations.count, beatSpeechDurations[beatIndex] > 0 {
            return beatSpeechDurations[beatIndex]
        }
        let estimatedDuration = Self.estimatedSpeechDuration(for: beat.text)
        if estimatedDuration > 0 {
            return estimatedDuration
        }
        return Self.silentBeatSecondsPerMark * Double(beat.marks.count)
    }

    static func estimatedSpeechDuration(for text: String) -> TimeInterval {
        Double(spokenWordCount(in: text)) / estimatedSpokenWordsPerSecond
    }

    /// When the whole reply is spoken as one audio clip, this splits its
    /// measured length across the beats in proportion to their word counts.
    static func beatSpeechDurations(distributingTotalDuration totalDuration: TimeInterval, across beats: [DrawingBeat]) -> [TimeInterval] {
        let wordCounts = beats.map { spokenWordCount(in: $0.text) }
        let totalWordCount = wordCounts.reduce(0, +)
        guard totalDuration > 0, totalWordCount > 0 else {
            return beats.map { _ in 0 }
        }
        return wordCounts.map { totalDuration * Double($0) / Double(totalWordCount) }
    }

    static func spokenWordCount(in text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }
}
