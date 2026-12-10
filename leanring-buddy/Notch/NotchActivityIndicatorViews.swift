//
//  NotchActivityIndicatorViews.swift
//  leanring-buddy
//
//  Small animated pieces of the notch: collapsed status glyphs, the live
//  listening waveform, the thinking dots and the streamed reply text whose
//  words fade in as they arrive. Every animation has a Reduce Motion variant
//  that drops movement and keeps only level or opacity changes.
//

import SwiftUI

// MARK: - Collapsed status glyphs

enum NotchCollapsedStatusGlyph {
    case idlePresence
    case listening
    case thinking
    case speaking
    case muted
    case error
    case composerOpenElsewhere
}

struct NotchCollapsedStatusGlyphView: View {
    let statusGlyph: NotchCollapsedStatusGlyph

    var body: some View {
        switch statusGlyph {
        case .idlePresence:
            Circle()
                .fill(DS.Colors.overlayCursorBlue)
                .frame(width: 6, height: 6)
        case .listening:
            glyphImage(systemName: "waveform", tintColor: DS.Colors.overlayCursorBlue)
        case .thinking:
            glyphImage(systemName: "ellipsis", tintColor: DS.Colors.accentText)
        case .speaking:
            glyphImage(systemName: "speaker.wave.2.fill", tintColor: DS.Colors.textSecondary)
        case .muted:
            glyphImage(systemName: "speaker.slash.fill", tintColor: DS.Colors.warningText)
        case .error:
            glyphImage(systemName: "exclamationmark.triangle.fill", tintColor: DS.Colors.destructiveText)
        case .composerOpenElsewhere:
            glyphImage(systemName: "text.cursor", tintColor: DS.Colors.textSecondary)
        }
    }

    private func glyphImage(systemName: String, tintColor: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(tintColor)
    }
}

// MARK: - Listening waveform

/// Scrolling bar waveform of the recent microphone level. The level is
/// sampled on a fixed clock so the waveform keeps moving even while the
/// published level holds still.
struct NotchListeningWaveformView: View {
    let inputAudioLevel: Float

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionEnabled
    @State private var recentLevelSamples: [CGFloat] = Array(repeating: 0, count: Self.barCount)
    /// Mirror of `inputAudioLevel` in State storage. The sampling task
    /// captures this view's value when it starts, so it must read the level
    /// through State to see updates.
    @State private var latestInputAudioLevel: CGFloat = 0

    private static let barCount = 36
    private static let sampleInterval: Duration = .milliseconds(50)
    private let minimumBarHeight: CGFloat = 3

    var body: some View {
        GeometryReader { geometryProxy in
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<Self.barCount, id: \.self) { barIndex in
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    BuddyComposerVisualStyle.waveformLeadingColor,
                                    BuddyComposerVisualStyle.waveformTrailingColor,
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(height: barHeight(at: barIndex, availableHeight: geometryProxy.size.height))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            .shadow(color: BuddyComposerVisualStyle.waveformGlowColor.opacity(0.35), radius: 4)
        }
        .task(id: isReduceMotionEnabled) {
            guard !isReduceMotionEnabled else { return }
            while !Task.isCancelled {
                recentLevelSamples.removeFirst()
                recentLevelSamples.append(latestInputAudioLevel)
                try? await Task.sleep(for: Self.sampleInterval)
            }
        }
        .onChange(of: inputAudioLevel, initial: true) { _, newInputAudioLevel in
            latestInputAudioLevel = CGFloat(max(0, min(1, newInputAudioLevel)))
        }
        .animation(.linear(duration: 0.05), value: recentLevelSamples)
        .animation(.easeOut(duration: 0.12), value: inputAudioLevel)
        .accessibilityLabel("Listening")
    }

    private func barHeight(at barIndex: Int, availableHeight: CGFloat) -> CGFloat {
        let normalisedLevel: CGFloat
        if isReduceMotionEnabled {
            // No scrolling: a still, centred envelope whose height follows the
            // current level only.
            let distanceFromCentre = abs(CGFloat(barIndex) - CGFloat(Self.barCount - 1) / 2) / (CGFloat(Self.barCount) / 2)
            normalisedLevel = CGFloat(max(0, min(1, inputAudioLevel))) * (1 - distanceFromCentre * 0.7)
        } else {
            normalisedLevel = recentLevelSamples[barIndex]
        }
        return minimumBarHeight + (availableHeight - minimumBarHeight) * normalisedLevel
    }
}

// MARK: - Thinking dots

struct NotchThinkingDotsView: View {
    @Environment(\.accessibilityReduceMotion) private var isReduceMotionEnabled

    private let dotCount = 3
    private let cycleDuration: Double = 1.1

    var body: some View {
        TimelineView(.animation) { timelineContext in
            let elapsedSeconds = timelineContext.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<dotCount, id: \.self) { dotIndex in
                    let dotPhase = wavePhase(elapsedSeconds: elapsedSeconds, dotIndex: dotIndex)
                    Circle()
                        .fill(DS.Colors.textSecondary)
                        .frame(width: 5, height: 5)
                        .opacity(0.35 + 0.65 * dotPhase)
                        // Reduce Motion keeps the opacity pulse but not the hop.
                        .offset(y: isReduceMotionEnabled ? 0 : -3 * dotPhase)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .accessibilityLabel("Thinking")
    }

    /// 0...1 bump that travels across the dots once per cycle.
    private func wavePhase(elapsedSeconds: TimeInterval, dotIndex: Int) -> CGFloat {
        let cycleProgress = (elapsedSeconds / cycleDuration).truncatingRemainder(dividingBy: 1)
        let dotProgress = cycleProgress - Double(dotIndex) * 0.18
        let wrappedDotProgress = dotProgress < 0 ? dotProgress + 1 : dotProgress
        guard wrappedDotProgress < 0.5 else { return 0 }
        return CGFloat(sin(wrappedDotProgress * 2 * .pi))
    }
}

// MARK: - Streaming response text

/// The assistant's reply as it streams in. Each newly arrived word fades in;
/// the block grows to about six lines and then scrolls, pinned to the end.
struct NotchStreamingResponseTextView: View {
    let responseText: String

    @Environment(\.accessibilityReduceMotion) private var isReduceMotionEnabled
    @State private var wordArrivalTimes: [TimeInterval] = []
    @State private var previouslyRenderedResponseText = ""
    @State private var measuredTextHeight: CGFloat = 18
    /// Drives the fade clock only while the newest word is still fading, so
    /// the timeline is not redrawing a finished reply at 30 fps.
    @State private var isWordFadeAnimationRunning = false

    private static let wordFadeInDuration: TimeInterval = 0.35
    private static let fontSize: CGFloat = 13
    private static let lineSpacing: CGFloat = 3
    /// About six lines of 13 pt text with the extra line spacing.
    private static let maximumVisibleTextHeight: CGFloat = 6 * (16 + lineSpacing)
    private static let bottomScrollAnchorIdentifier = "notch-response-bottom"

    var body: some View {
        ScrollViewReader { scrollViewProxy in
            ScrollView(.vertical, showsIndicators: measuredTextHeight > Self.maximumVisibleTextHeight) {
                VStack(spacing: 0) {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isWordFadeAnimationRunning)) { timelineContext in
                        Text(fadingAttributedText(at: timelineContext.date.timeIntervalSinceReferenceDate))
                            .font(.system(size: Self.fontSize, weight: .regular))
                            .lineSpacing(Self.lineSpacing)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .onGeometryChange(for: CGFloat.self) { geometryProxy in
                        geometryProxy.size.height
                    } action: { newTextHeight in
                        measuredTextHeight = newTextHeight
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomScrollAnchorIdentifier)
                }
            }
            .frame(height: min(measuredTextHeight, Self.maximumVisibleTextHeight))
            .onChange(of: responseText, initial: true) { _, newResponseText in
                recordWordArrivals(for: newResponseText)
                scrollViewProxy.scrollTo(Self.bottomScrollAnchorIdentifier, anchor: .bottom)
            }
        }
        .task(id: wordArrivalTimes.last) {
            guard !isReduceMotionEnabled, wordArrivalTimes.last != nil else {
                isWordFadeAnimationRunning = false
                return
            }
            isWordFadeAnimationRunning = true
            try? await Task.sleep(for: .seconds(Self.wordFadeInDuration + 0.05))
            if !Task.isCancelled {
                isWordFadeAnimationRunning = false
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(responseText)
    }

    /// Stamps the arrival time of words that were not in the previous text.
    /// A text that does not extend the previous one is a new reply.
    private func recordWordArrivals(for newResponseText: String) {
        let now = Date.timeIntervalSinceReferenceDate
        let newWordSegmentCount = Self.wordSegments(of: newResponseText).count

        if newResponseText.hasPrefix(previouslyRenderedResponseText) && wordArrivalTimes.count <= newWordSegmentCount {
            let addedWordSegmentCount = newWordSegmentCount - wordArrivalTimes.count
            wordArrivalTimes.append(contentsOf: Array(repeating: now, count: addedWordSegmentCount))
        } else {
            wordArrivalTimes = Array(repeating: now, count: newWordSegmentCount)
        }
        previouslyRenderedResponseText = newResponseText
    }

    private func fadingAttributedText(at currentTime: TimeInterval) -> AttributedString {
        var fadingAttributedText = AttributedString()
        for (wordSegmentIndex, wordSegment) in Self.wordSegments(of: responseText).enumerated() {
            var wordSegmentAttributedText = AttributedString(wordSegment)
            wordSegmentAttributedText.foregroundColor = DS.Colors.textPrimary.opacity(
                wordOpacity(at: wordSegmentIndex, currentTime: currentTime)
            )
            fadingAttributedText.append(wordSegmentAttributedText)
        }
        return fadingAttributedText
    }

    private func wordOpacity(at wordSegmentIndex: Int, currentTime: TimeInterval) -> Double {
        guard !isReduceMotionEnabled, wordSegmentIndex < wordArrivalTimes.count else { return 1 }
        let secondsSinceArrival = currentTime - wordArrivalTimes[wordSegmentIndex]
        return max(0.1, min(1, secondsSinceArrival / Self.wordFadeInDuration))
    }

    /// Splits text into words, each carrying the whitespace that follows it,
    /// so joining the segments reproduces the text exactly.
    private static func wordSegments(of text: String) -> [Substring] {
        var wordSegments: [Substring] = []
        var segmentStartIndex = text.startIndex
        var isInsideTrailingWhitespace = false

        for characterIndex in text.indices {
            let isWhitespaceCharacter = text[characterIndex].isWhitespace
            if isInsideTrailingWhitespace && !isWhitespaceCharacter {
                wordSegments.append(text[segmentStartIndex..<characterIndex])
                segmentStartIndex = characterIndex
            }
            isInsideTrailingWhitespace = isWhitespaceCharacter
        }
        if segmentStartIndex < text.endIndex {
            wordSegments.append(text[segmentStartIndex..<text.endIndex])
        }
        return wordSegments
    }
}
