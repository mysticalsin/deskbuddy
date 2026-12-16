// Lesson preview: renders live lessons through the REAL lesson-live.html / lesson-live.js
// in the app's own web view (LessonWebViewController: same content rules, hologram script and
// bridge), one web view per topic, in parallel. No Xcode build.
//
// Usage (run through run.sh, which compiles this with the app sources it needs):
//   tools/lesson-preview/run.sh --fixtures [fixture.js ...] [--out DIR] [--settle SECONDS]
//   (--author-only with --worker only asks the model and saves <slug>.js, no rendering; the programs can then be
//    checked on the CPU with bun: tools/lesson-preview/headless.ts)
//   tools/lesson-preview/run.sh --worker http://localhost:8788 --topic "how a heart pumps blood" [--topic ...]
//                               [--model claude-sonnet-4-6] [--out DIR]
// The tool refuses to run on a locked screen (exit 3) unless --allow-locked is given.
// Add --serial to render one topic at a time (frame timings are only honest when one web view
// owns the GPU), --paced SECONDS to hold each beat like the voice does (the object is checked against the
// panel while the build-up and the camera move, as in the app) and --size WxH for the panel size (default 1000x640, like the app's panel).
// Output in DIR (default tools/lesson-preview/out): <slug>-beat<N>.png per beat, sheet.png (contact
// sheet, one row per topic), <slug>.json (time to first statement, statements run/skipped, corner
// alpha, cutaways = "inside visible" count, framePercentileMs p50/p95, maxFrameMs, cutawayMs per CSG op,
// triangles, objectFitsPanel (object inside the central 90% on every beat), floatingParts) and, with
// --worker, <slug>.js (the program the model wrote). metrics.js is injected into the page to measure it.

import AppKit
import CoreGraphics
import WebKit

struct Options {
    var fixturePaths: [String] = []
    var useFixtures = false
    var workerURL: URL?
    var topics: [String] = []
    var model: String?
    var outputDirectory = ""
    var settleSeconds = 0.9
    var runSerially = false
    var pacedSeconds = 0.0
    var simulateWheel = false
    var authorOnly = false
    var allowLockedScreen = false
    var captureThreePoses = false
    var evaluateAfterFirstBeat = ""
    var panelWidth = 1000.0
    var panelHeight = 640.0
}

func parseOptions() -> Options {
    var options = Options()
    let arguments = Array(CommandLine.arguments.dropFirst())
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        func next() -> String { index += 1; return index < arguments.count ? arguments[index] : "" }
        switch argument {
        case "--fixtures": options.useFixtures = true
        case "--worker": options.workerURL = URL(string: next())
        case "--topic": options.topics.append(next())
        case "--model": options.model = next()
        case "--out": options.outputDirectory = next()
        case "--settle": options.settleSeconds = Double(next()) ?? 0.9
        case "--serial": options.runSerially = true
        case "--wheel": options.simulateWheel = true
        case "--author-only": options.authorOnly = true
        case "--allow-locked": options.allowLockedScreen = true
        case "--poses": options.captureThreePoses = true
        case "--eval": options.evaluateAfterFirstBeat = next()
        case "--paced": options.pacedSeconds = Double(next()) ?? 3
        case "--size":
            let parts = next().split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { options.panelWidth = parts[0]; options.panelHeight = parts[1] }
        default: options.fixturePaths.append(argument)
        }
        index += 1
    }
    return options
}

let options = parseOptions()
let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let lessonsDirectory = repositoryRoot.appendingPathComponent("leanring-buddy/Lessons")
let outputDirectory = URL(fileURLWithPath: options.outputDirectory.isEmpty ? repositoryRoot.appendingPathComponent("tools/lesson-preview/out").path : options.outputDirectory)
try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

struct PreviewJob {
    let slug: String
    let title: String
    let fixtureText: String?
    let topic: String?
}

func slug(from text: String) -> String {
    let lowered = text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
    return String(lowered).split(separator: "-").joined(separator: "-").prefix(40).description
}

var jobs: [PreviewJob] = []
if options.workerURL != nil {
    for topic in options.topics { jobs.append(PreviewJob(slug: slug(from: topic), title: topic, fixtureText: nil, topic: topic)) }
} else {
    var paths = options.fixturePaths
    if paths.isEmpty {
        let fixturesDirectory = repositoryRoot.appendingPathComponent("tools/lesson-preview/fixtures")
        paths = ((try? FileManager.default.contentsOfDirectory(atPath: fixturesDirectory.path)) ?? []).filter { $0.hasSuffix(".js") }.sorted().map { fixturesDirectory.appendingPathComponent($0).path }
    }
    for path in paths {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { print("cannot read \(path)"); continue }
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        jobs.append(PreviewJob(slug: slug(from: name), title: name, fixtureText: text, topic: nil))
    }
}
if jobs.isEmpty { print("nothing to render: pass --fixtures or --worker URL --topic ..."); exit(1) }

final class MessageLog {
    var beatCount = 0
    var finished = false
    var firstBeatAt: Date?
    var errors: [String] = []
}

@MainActor func evaluate(_ webView: WKWebView, _ script: String) async -> String {
    await withCheckedContinuation { continuation in
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let value): continuation.resume(returning: "\(value)")
            case .failure(let error): continuation.resume(returning: "JSERROR \(error.localizedDescription)")
            }
        }
    }
}

/// Snapshots in which no pixel at all is drawn: the page was not being displayed (screen locked or asleep, window
/// covered), so the picture says nothing about the lesson. They fail the run (exit 4) instead of passing as "empty".
var blankSnapshotFileNames: [String] = []

/// Returns the snapshot and the alpha of the four corner pixels (a transparent page keeps all four at 0).
@MainActor func snapshot(_ webView: WKWebView, to url: URL) async -> [Int] {
    await withCheckedContinuation { continuation in
        webView.takeSnapshot(with: nil) { image, _ in
            guard let image, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { continuation.resume(returning: []); return }
            if let png = bitmap.representation(using: .png, properties: [:]) { try? png.write(to: url) }
            let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
            var drawnPixelCount = 0
            for rowIndex in stride(from: 0, to: height, by: max(1, height / 40)) {
                for columnIndex in stride(from: 0, to: width, by: max(1, width / 40)) where (bitmap.colorAt(x: columnIndex, y: rowIndex)?.alphaComponent ?? 0) > 0 { drawnPixelCount += 1 }
            }
            if drawnPixelCount == 0 { blankSnapshotFileNames.append(url.lastPathComponent) }
            func alpha(_ x: Int, _ y: Int) -> Int { Int((bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1) * 255) }
            continuation.resume(returning: [alpha(0, 0), alpha(width - 1, 0), alpha(0, height - 1), alpha(width - 1, height - 1)])
        }
    }
}

@MainActor func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

struct JobResult {
    let job: PreviewJob
    let beatPaths: [URL]
}

@MainActor func authorOnly(_ job: PreviewJob) async -> JobResult {
    guard let workerURL = options.workerURL, let topic = job.topic else { return JobResult(job: job, beatPaths: []) }
    let startedAt = Date()
    var programText = ""
    var firstTextSeconds: Double?
    let author = LiveLessonAuthor(
        provider: WorkerAnthropicLessonProvider(workerBaseURL: workerURL, configureRequest: { _ in }, onNonSuccessResponse: { status, body in print("HTTP \(status): \(String(decoding: body, as: UTF8.self))") }),
        model: options.model ?? LiveLessonAuthor.defaultModel)
    do {
        for try await event in author.author(topic: topic) {
            if case .textDelta(let text) = event {
                programText += text
                if firstTextSeconds == nil { firstTextSeconds = Date().timeIntervalSince(startedAt) }
            }
        }
    } catch { print("\(job.slug): request failed: \(error)") }
    try? programText.write(to: outputDirectory.appendingPathComponent("\(job.slug).js"), atomically: true, encoding: .utf8)
    print("\(job.slug): first text \(String(format: "%.1f", firstTextSeconds ?? -1)) s, finished \(String(format: "%.1f", Date().timeIntervalSince(startedAt))) s, \(programText.count) characters")
    return JobResult(job: job, beatPaths: [])
}

@MainActor func render(_ job: PreviewJob, windowOrigin: CGFloat) async -> JobResult {
    if options.authorOnly { return await authorOnly(job) }
    let hologramSource = try? String(contentsOf: lessonsDirectory.appendingPathComponent("lesson-hologram.js"), encoding: .utf8)
    let controller = LessonWebViewController(hologramScriptSource: hologramSource)
    let log = MessageLog()
    controller.onPageMessage = { message in
        switch message {
        case .liveBeat:
            log.beatCount += 1
            if log.firstBeatAt == nil { log.firstBeatAt = Date() }
        case .liveFinished: log.finished = true
        case .error(let description): log.errors.append(description)
        default: break
        }
    }
    let webView = controller.webView
    if let metricsSource = try? String(contentsOf: repositoryRoot.appendingPathComponent("tools/lesson-preview/metrics.js"), encoding: .utf8) {
        webView.configuration.userContentController.addUserScript(WKUserScript(source: metricsSource, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    // LESSON_AO=0 renders with the baked contact darkening switched off (the A/B captures of the review).
    if ProcessInfo.processInfo.environment["LESSON_AO"] == "0" {
        webView.configuration.userContentController.addUserScript(WKUserScript(source: "window.LESSON_AO = false;", injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }
    // Dev harness only: do not treat the view as hidden when the Mac's screen is locked or another window covers it,
    // or requestAnimationFrame stops and every frame metric reads zero.
    if ProcessInfo.processInfo.environment["LESSON_PREVIEW_IGNORE_OCCLUSION"] != nil, webView.responds(to: Selector(("_setWindowOcclusionDetectionEnabled:"))) { webView.setValue(false, forKey: "_windowOcclusionDetectionEnabled") }
    webView.frame = NSRect(x: 0, y: 0, width: options.panelWidth, height: options.panelHeight)
    let window = NSWindow(contentRect: NSRect(x: windowOrigin, y: 100, width: options.panelWidth, height: options.panelHeight), styleMask: [.borderless], backing: .buffered, defer: false)
    // Swift owns this window. The AppKit default (isReleasedWhenClosed = true) makes close() release it a second
    // time, and the extra release crashes in the autorelease pool pop on the next main-queue job.
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentView = webView
    // Self-test of the blank-snapshot check: LESSON_PREVIEW_SELFTEST_NEVER_SHOW=1 keeps the window off screen.
    if ProcessInfo.processInfo.environment["LESSON_PREVIEW_SELFTEST_NEVER_SHOW"] == nil { window.orderFrontRegardless() }
    await controller.load(lessonFileURL: lessonsDirectory.appendingPathComponent("lesson-live.html"))
    for _ in 0..<100 {
        if await evaluate(webView, "return typeof window.__live;") == "object" { break }
        await pause(0.05)
    }

    let startedAt = Date()
    var programText = ""
    var requestFailure: String?
    var firstTextDeltaSeconds: Double?
    func feed(_ text: String) {
        if firstTextDeltaSeconds == nil { firstTextDeltaSeconds = Date().timeIntervalSince(startedAt) }
        programText += text
        controller.feedLiveText(text)
    }
    if let fixtureText = job.fixtureText {
        var cursor = fixtureText.startIndex
        while cursor < fixtureText.endIndex {
            let end = fixtureText.index(cursor, offsetBy: 200, limitedBy: fixtureText.endIndex) ?? fixtureText.endIndex
            feed(String(fixtureText[cursor..<end]))
            cursor = end
        }
        controller.finishLiveText()
    } else if let workerURL = options.workerURL, let topic = job.topic {
        let author = LiveLessonAuthor(
            provider: WorkerAnthropicLessonProvider(workerBaseURL: workerURL, configureRequest: { _ in }, onNonSuccessResponse: { status, body in print("HTTP \(status): \(String(decoding: body, as: UTF8.self))") }),
            model: options.model ?? LiveLessonAuthor.defaultModel)
        do {
            for try await event in author.author(topic: topic) {
                switch event {
                case .textDelta(let text): feed(text)
                case .finished: controller.finishLiveText()
                }
            }
        } catch { requestFailure = "\(error)"; controller.finishLiveText() }
        try? programText.write(to: outputDirectory.appendingPathComponent("\(job.slug).js"), atomically: true, encoding: .utf8)
    }
    let streamEndedSeconds = Date().timeIntervalSince(startedAt)
    for _ in 0..<60 where !log.finished { await pause(0.05) }

    var beatPaths: [URL] = []
    var corners: [Int] = []
    var fitPerBeat: [[String: Any]] = []
    var floatingPerBeat: [Int] = []
    var finalFloatingNames: [String] = []
    var fitSamples: [[String: Any]] = []
    var designPerBeat: [[String: Any]] = []
    for beatIndex in 0..<log.beatCount {
        controller.seekStep(beatIndex)
        if options.pacedSeconds > 0 {
            // Like the voice: stay on this beat for a few seconds and watch the framing the whole time.
            let beatStart = Date()
            var scrolledThisBeat = false
            while Date().timeIntervalSince(beatStart) < options.pacedSeconds {
                await pause(0.25)
                if options.simulateWheel && !scrolledThisBeat && Date().timeIntervalSince(beatStart) > 1.0 {
                    scrolledThisBeat = true
                    _ = await evaluate(webView, "for (var i = 0; i < 4; i++) { document.getElementById('studio-canvas').dispatchEvent(new WheelEvent('wheel', { deltaY: -120, bubbles: true, cancelable: true })); } return 1;")
                }
                let sampleText = await evaluate(webView, "return JSON.stringify(window.__metrics.fit());")
                if let sample = (try? JSONSerialization.jsonObject(with: Data(sampleText.utf8))) as? [String: Any] { fitSamples.append(sample) }
            }
        }
        // The camera eases to its new framing after the build-up; wait for it to stop, not for a fixed time.
        await pause(0.45)
        for _ in 0..<100 {
            if let stable = Int(await evaluate(webView, "return window.__metrics ? window.__metrics.stableFrames() : 99;")), stable >= 10 { break }
            await pause(0.05)
        }
        await pause(options.settleSeconds > 0.9 ? options.settleSeconds - 0.9 : 0)
        if beatIndex == 0 && !options.evaluateAfterFirstBeat.isEmpty { print("eval:", await evaluate(webView, options.evaluateAfterFirstBeat)) }
        _ = await evaluate(webView, "window.__metrics && window.__metrics.pause(); return 1;")
        let fitText = await evaluate(webView, "return JSON.stringify(window.__metrics.fit());")
        let fit = (try? JSONSerialization.jsonObject(with: Data(fitText.utf8))) as? [String: Any] ?? [:]
        fitPerBeat.append(fit)
        let designText = await evaluate(webView, "return JSON.stringify(window.__metrics.design());")
        designPerBeat.append((try? JSONSerialization.jsonObject(with: Data(designText.utf8))) as? [String: Any] ?? [:])
        let floatingText = await evaluate(webView, "return JSON.stringify(window.__metrics.floating());")
        finalFloatingNames = (try? JSONSerialization.jsonObject(with: Data(floatingText.utf8))) as? [String] ?? []
        floatingPerBeat.append(finalFloatingNames.count)
        let url = outputDirectory.appendingPathComponent("\(job.slug)-beat\(beatIndex + 1).png")
        corners = await snapshot(webView, to: url)
        beatPaths.append(url)
        _ = await evaluate(webView, "window.__metrics && window.__metrics.resume(); return 1;")
    }
    // Three fixed camera poses of the finished lesson (--poses), for the quality metrics and the before/after sheets.
    if options.captureThreePoses {
        for poseIndex in 0..<3 {
            print("pose \(poseIndex + 1):", await evaluate(webView, "return window.__live.setPose(\(poseIndex));"))
            await pause(0.6)
            _ = await snapshot(webView, to: outputDirectory.appendingPathComponent("\(job.slug)-pose\(poseIndex + 1).png"))
        }
        _ = await evaluate(webView, "return window.__live.setPose(0);")
    }
    // Motion strip: two snapshots of the finished lesson 0.35 s apart, side by side, so moving parts show as differences.
    await pause(0.3)
    let motionFirstURL = outputDirectory.appendingPathComponent("\(job.slug)-motion1.png"), motionSecondURL = outputDirectory.appendingPathComponent("\(job.slug)-motion2.png")
    _ = await snapshot(webView, to: motionFirstURL)
    await pause(0.35)
    _ = await snapshot(webView, to: motionSecondURL)
    if let firstImage = NSImage(contentsOf: motionFirstURL), let secondImage = NSImage(contentsOf: motionSecondURL) {
        let stripSize = NSSize(width: firstImage.size.width * 2 + 8, height: firstImage.size.height)
        let strip = NSImage(size: stripSize)
        strip.lockFocus()
        NSColor(white: 0.93, alpha: 1).setFill()
        NSRect(origin: .zero, size: stripSize).fill()
        firstImage.draw(in: NSRect(x: 0, y: 0, width: firstImage.size.width, height: firstImage.size.height))
        secondImage.draw(in: NSRect(x: firstImage.size.width + 8, y: 0, width: secondImage.size.width, height: secondImage.size.height))
        strip.unlockFocus()
        if let tiff = strip.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
            try? png.write(to: outputDirectory.appendingPathComponent("\(job.slug)-motion.png"))
        }
        try? FileManager.default.removeItem(at: motionFirstURL)
        try? FileManager.default.removeItem(at: motionSecondURL)
    }
    // Three seconds of the finished object spinning, for the frame-time statistics.
    await pause(1.0)
    // Self-test of the hidden-page handling: LESSON_PREVIEW_SELFTEST_HIDE_SECONDS=2.5 hides the window for that long.
    // The gap must land in visibility.hiddenGapsMs, not in maxFrameMs.
    if let hideSecondsText = ProcessInfo.processInfo.environment["LESSON_PREVIEW_SELFTEST_HIDE_SECONDS"], let hideSeconds = Double(hideSecondsText) {
        window.orderOut(nil)
        await pause(hideSeconds)
        window.orderFrontRegardless()
    }
    await pause(2.0)
    let frameText = await evaluate(webView, "return JSON.stringify(window.__metrics.frameStatistics());")
    let frameStatistics = (try? JSONSerialization.jsonObject(with: Data(frameText.utf8))) as? [String: Any] ?? [:]
    let callbackText = await evaluate(webView, "return JSON.stringify(window.__metrics.callbackStatistics());")
    let callbackStatistics = (try? JSONSerialization.jsonObject(with: Data(callbackText.utf8))) as? [String: Any] ?? [:]
    let visibilityText = await evaluate(webView, "return JSON.stringify(window.__metrics.visibility());")
    let visibility = (try? JSONSerialization.jsonObject(with: Data(visibilityText.utf8))) as? [String: Any] ?? [:]
    let renderText = await evaluate(webView, "return JSON.stringify(window.__metrics.renderStatistics());")
    let renderStatistics = (try? JSONSerialization.jsonObject(with: Data(renderText.utf8))) as? [String: Any] ?? [:]
    let outlierText = await evaluate(webView, "return JSON.stringify(window.__metrics.outliers());")
    let outlierFrames = (try? JSONSerialization.jsonObject(with: Data(outlierText.utf8))) as? [[String: Any]] ?? []
    let cutawayText = await evaluate(webView, "return JSON.stringify(window.__metrics.cutawayMilliseconds());")
    let cutawayMilliseconds = (try? JSONSerialization.jsonObject(with: Data(cutawayText.utf8))) as? [Double] ?? []
    let triangleCount = Int(await evaluate(webView, "return window.__metrics.triangles();")) ?? -1
    if (frameStatistics["count"] as? Int ?? 0) < 60 { print("WARNING: \(job.slug): fewer than 60 frames were delivered (display asleep or window hidden); frame metrics AND objectFitsPanel are not valid (the camera move is frame driven)") }
    let escapingText = await evaluate(webView, "return JSON.stringify(window.__metrics.escaping());")
    let escapingPartNames = (try? JSONSerialization.jsonObject(with: Data(escapingText.utf8))) as? [String] ?? []
    // Motion: a snapshot of every part's transforms, 0.4 s of real frames later, which parts differ.
    _ = await evaluate(webView, "window.__motionBefore = window.__metrics.motionSnapshot(); return 'ok';")
    try? await Task.sleep(nanoseconds: 400_000_000)
    let motionText = await evaluate(webView, "return JSON.stringify(window.__metrics.motionChanged(window.__motionBefore));")
    let motionPartNames = (try? JSONSerialization.jsonObject(with: Data(motionText.utf8))) as? [String] ?? []
    let glassText = await evaluate(webView, "return JSON.stringify(window.__metrics.glassEnclosures());")
    let glassEnclosureNames = (try? JSONSerialization.jsonObject(with: Data(glassText.utf8))) as? [String] ?? []
    let sculptText = await evaluate(webView, "return JSON.stringify(window.__metrics.sculptMilliseconds());")
    let sculptMilliseconds = (try? JSONSerialization.jsonObject(with: Data(sculptText.utf8))) as? [Double] ?? []
    let slowFramesText = await evaluate(webView, "return JSON.stringify(window.__live.slowFrames());")
    let slowFrameBreakdown = (try? JSONSerialization.jsonObject(with: Data(slowFramesText.utf8))) as? [[String: Any]] ?? []
    // Fill: the larger of the object's projected width and height as a share of the panel's width and height.
    let fillPerBeat: [Double] = fitPerBeat.map { fit in
        let width = ((fit["maxX"] as? Double) ?? 0) - ((fit["minX"] as? Double) ?? 0)
        let height = ((fit["maxY"] as? Double) ?? 0) - ((fit["minY"] as? Double) ?? 0)
        return (max(width, height) / 2 * 1000).rounded() / 1000
    }
    // Round 5 measures per beat (solid fill on both axes, dark-pixel share, label dots on their own part).
    let solidFillPerBeat: [[String: Double]] = designPerBeat.map { design in
        let solid = design["solidFill"] as? [String: Any] ?? [:]
        return ["limiting": (((solid["limiting"] as? Double) ?? 0) * 1000).rounded() / 1000, "other": (((solid["other"] as? Double) ?? 0) * 1000).rounded() / 1000]
    }
    let lastDesign = designPerBeat.last ?? [:]
    let labelDotsOnLastBeat = lastDesign["labelDots"] as? [[String: Any]] ?? []
    let labelDotsOffTheirPart = designPerBeat.flatMap { ($0["labelDots"] as? [[String: Any]] ?? []).filter { ($0["owned"] as? Bool) != true } }.map { "\($0["text"] ?? "?") -> \($0["hitKind"] ?? "nothing")" }
    let objectFitsPanel = !fitPerBeat.isEmpty && fitPerBeat.allSatisfy { ($0["fits"] as? Bool) == true }

    let statsText = await evaluate(webView, "return JSON.stringify(window.__live.stats());")
    let stats = (try? JSONSerialization.jsonObject(with: Data(statsText.utf8))) as? [String: Any] ?? [:]
    var timelineSeconds: [String: Double] = [:]
    if let firstTextDeltaSeconds { timelineSeconds["firstTextDelta"] = (firstTextDeltaSeconds * 1000).rounded() / 1000 }
    if let pageTimeline = stats["timelineEpochMs"] as? [String: Any] {
        for (name, value) in pageTimeline { if let epochMilliseconds = value as? Double { timelineSeconds[name] = ((epochMilliseconds / 1000 - startedAt.timeIntervalSince1970) * 1000).rounded() / 1000 } }
    }
    let cutawayCount = ["cutawaysCsg", "cutawaysGhost"].reduce(0) { $0 + ((stats[$1] as? Int) ?? 0) }
    var summary: [String: Any] = [
        "topic": job.title,
        "beats": log.beatCount,
        "finished": log.finished,
        "timeToFirstStatementSeconds": log.firstBeatAt.map { ($0.timeIntervalSince(startedAt) * 1000).rounded() / 1000 } ?? -1,
        "streamEndedSeconds": (streamEndedSeconds * 1000).rounded() / 1000,
        "statementsRun": stats["statementsRun"] ?? -1,
        "statementsSkipped": stats["statementsSkipped"] ?? -1,
        "skippedReasons": stats["skippedReasons"] ?? [],
        "slowestStatements": stats["slowestStatements"] ?? [],
        // Seconds after the request: model text reached the preview, the page was fed, the first statement was
        // scanned, the first statement ran. The gaps between them say where a delay is.
        "timelineSeconds": timelineSeconds,
        "parts": stats["parts"] ?? -1,
        "cornerAlpha": corners,
        "cornersTransparent": corners.count == 4 && corners.allSatisfy { $0 == 0 },
        "insideVisibleCutaways": cutawayCount,
        "autoCutaways": stats["autoCutaways"] ?? 0,
        "framePercentileMs": ["p50": ((frameStatistics["p50"] as? Double) ?? 0).rounded(), "p95": (((frameStatistics["p95"] as? Double) ?? 0) * 10).rounded() / 10, "p95Smoothed4": (((frameStatistics["p95Smoothed"] as? Double) ?? 0) * 10).rounded() / 10],
        "maxFrameMs": (((frameStatistics["max"] as? Double) ?? 0) * 10).rounded() / 10,
        "framesMeasured": frameStatistics["count"] ?? 0,
        "meanFrameMs": (((frameStatistics["mean"] as? Double) ?? 0) * 100).rounded() / 100,
        "pageCallbackMs": ["mean": (((callbackStatistics["mean"] as? Double) ?? 0) * 100).rounded() / 100, "p95": ((callbackStatistics["p95"] as? Double) ?? 0).rounded(), "max": ((callbackStatistics["max"] as? Double) ?? 0).rounded()],
        "visibility": visibility,
        "outlierFrames": outlierFrames,
        "renderCallMs": ["mean": (((renderStatistics["mean"] as? Double) ?? 0) * 100).rounded() / 100, "p95": (((renderStatistics["p95"] as? Double) ?? 0) * 10).rounded() / 10, "max": (((renderStatistics["max"] as? Double) ?? 0) * 10).rounded() / 10],
        "slowFrameBreakdown": slowFrameBreakdown,
        "slowRenderFrames": renderStatistics["slowFrames"] ?? [],
        "frameHistogram": frameStatistics["histogram"] ?? [:],
        "cutawayMs": cutawayMilliseconds,
        "triangles": triangleCount,
        "objectFitsPanel": objectFitsPanel,
        "fitPerBeat": fitPerBeat,
        "fillFraction": fillPerBeat.last ?? 0,
        "fillPerBeat": fillPerBeat,
        "solidFillPerBeat": solidFillPerBeat,
        "flowSphereMarkers": lastDesign["flowSphereMarkers"] ?? -1,
        "contrast": lastDesign["contrast"] ?? [:],
        "darkPixelShare": lastDesign["darkPixelShare"] ?? -1,
        "darkPixelSharePerBeat": designPerBeat.map { $0["darkPixelShare"] ?? -1 },
        "labelDotsOnLastBeat": labelDotsOnLastBeat.count,
        "labelDotsOffTheirPart": labelDotsOffTheirPart,
        "motionParts": motionPartNames.count,
        "motionPartNames": motionPartNames,
        "glassEnclosures": glassEnclosureNames.count,
        "glassEnclosureNames": glassEnclosureNames,
        "sculptMs": sculptMilliseconds,
        "escapingParts": escapingPartNames.count,
        "escapingPartNames": escapingPartNames,
        "floatingParts": finalFloatingNames.count,
        "floatingPartNames": finalFloatingNames,
        "floatingPerBeat": floatingPerBeat,
        "blankSnapshots": blankSnapshotFileNames.filter { $0.hasPrefix(job.slug + "-") },
        "frameMetricsValid": (frameStatistics["count"] as? Int ?? 0) >= 60,
        "serial": options.runSerially,
        "pacedSeconds": options.pacedSeconds,
        "fitSamples": fitSamples,
        "worstFitWhilePlaying": fitSamples.map { max(abs(($0["minX"] as? Double) ?? 0), abs(($0["maxX"] as? Double) ?? 0), abs(($0["minY"] as? Double) ?? 0), abs(($0["maxY"] as? Double) ?? 0)) }.max() ?? 0,
    ]
    if !log.errors.isEmpty { summary["pageErrors"] = log.errors }
    if let requestFailure { summary["requestFailure"] = requestFailure }
    if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: outputDirectory.appendingPathComponent("\(job.slug).json"))
    }
    let skipped = summary["statementsSkipped"] ?? "?"
    let framePercentiles = summary["framePercentileMs"] as? [String: Double] ?? [:]
    print("\(job.slug): beats \(log.beatCount), first statement \(summary["timeToFirstStatementSeconds"]!) s, stream \(summary["streamEndedSeconds"]!) s, run \(summary["statementsRun"]!) skipped \(skipped), corners \(corners), cutaways \(cutawayCount) \(cutawayMilliseconds) ms, frame p50 \(framePercentiles["p50"] ?? 0) p95 \(framePercentiles["p95"] ?? 0) (4-frame \(framePercentiles["p95Smoothed4"] ?? 0)) max \(summary["maxFrameMs"]!) ms, fits \(objectFitsPanel), fill \(fillPerBeat.last ?? 0), escaping \(escapingPartNames.count), glass \(glassEnclosureNames.count), sculpt \(sculptMilliseconds) ms, floating \(finalFloatingNames.count), triangles \(triangleCount)")
    controller.tearDown()
    window.contentView = nil
    window.close()
    return JobResult(job: job, beatPaths: beatPaths)
}

/// One row per topic, one thumbnail per beat, on a light grey ground (the lesson floats over the user's screen).
@MainActor func writeContactSheet(_ results: [JobResult]) {
    let thumbnailWidth: CGFloat = 320, thumbnailHeight: CGFloat = 205, labelHeight: CGFloat = 22, gap: CGFloat = 6
    let columns = max(1, results.map { $0.beatPaths.count }.max() ?? 1)
    let sheetSize = NSSize(width: CGFloat(columns) * (thumbnailWidth + gap) + gap, height: CGFloat(results.count) * (thumbnailHeight + labelHeight + gap) + gap)
    let sheet = NSImage(size: sheetSize)
    sheet.lockFocus()
    NSColor(white: 0.93, alpha: 1).setFill()
    NSRect(origin: .zero, size: sheetSize).fill()
    for (rowIndex, result) in results.enumerated() {
        let rowTop = sheetSize.height - gap - CGFloat(rowIndex) * (thumbnailHeight + labelHeight + gap)
        (result.job.title as NSString).draw(at: NSPoint(x: gap + 4, y: rowTop - labelHeight + 3), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.black])
        for (columnIndex, beatPath) in result.beatPaths.enumerated() {
            guard let image = NSImage(contentsOf: beatPath) else { continue }
            image.draw(in: NSRect(x: gap + CGFloat(columnIndex) * (thumbnailWidth + gap), y: rowTop - labelHeight - thumbnailHeight, width: thumbnailWidth, height: thumbnailHeight))
        }
    }
    sheet.unlockFocus()
    if let tiff = sheet.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
        try? png.write(to: outputDirectory.appendingPathComponent("sheet.png"))
    }
}

// A locked session hides every web view (WebKit reports the page hidden), so requestAnimationFrame stops, frame
// metrics read zero and the snapshots come out blank. Refuse instead of writing misleading output.
// --allow-locked is for runs that do not need frames (crash or logic checks); --author-only never renders.
func screenIsLocked() -> Bool {
    let sessionDictionary = CGSessionCopyCurrentDictionary() as? [String: Any]
    return (sessionDictionary?["CGSSessionScreenIsLocked"] as? Bool) == true
}
if !options.authorOnly && !options.allowLockedScreen && screenIsLocked() {
    FileHandle.standardError.write(Data("screen is locked: frames cannot be measured (unlock the Mac, or pass --allow-locked if you do not need frame metrics or sharp snapshots)\n".utf8))
    exit(3)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
// An accessory process is a candidate for App Nap, which throttles requestAnimationFrame and would make every frame metric read zero.
let keepAwakeActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "lesson preview frame timing")

MainActor.assumeIsolated {
    Task { @MainActor in
        let overallStart = Date()
        var results: [JobResult] = []
        if options.runSerially {
            for (jobIndex, job) in jobs.enumerated() { results.append(await render(job, windowOrigin: CGFloat(40 + jobIndex * 30))) }
        } else {
            await withTaskGroup(of: JobResult.self) { group in
                for (jobIndex, job) in jobs.enumerated() {
                    group.addTask { @MainActor in await render(job, windowOrigin: CGFloat(40 + jobIndex * 30)) }
                }
                for await result in group { results.append(result) }
            }
        }
        results.sort { $0.job.slug < $1.job.slug }
        if !options.authorOnly { writeContactSheet(results) }
        if !blankSnapshotFileNames.isEmpty {
            FileHandle.standardError.write(Data("ERROR: blank snapshots (nothing was drawn, the page was not displayed: screen locked or asleep, or the window covered): \(blankSnapshotFileNames.joined(separator: ", "))\n".utf8))
            print(String(format: "total %.1f s, output %@", Date().timeIntervalSince(overallStart), outputDirectory.path))
            exit(4)
        }
        print(String(format: "total %.1f s, output %@", Date().timeIntervalSince(overallStart), outputDirectory.path))
        exit(0)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 600) { print("TIMEOUT"); exit(2) }
}
application.run()
