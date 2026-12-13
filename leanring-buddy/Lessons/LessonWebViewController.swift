//
//  LessonWebViewController.swift
//  leanring-buddy
//
//  Owns the `WKWebView` for one lesson (a fresh one per lesson) and is its
//  only bridge to the app. Model-written or vendored JavaScript runs in that
//  page, so it is locked down:
//    - a `WKContentRuleList` blocks every http, https, ws and wss load, and the
//      lesson is not loaded at all if that list fails to compile;
//    - `LessonNavigationPolicy` cancels any navigation away from the lesson
//      file (a clicked web link opens in the default browser instead);
//    - the page is loaded with read access to its own folder only;
//    - a non-persistent data store keeps nothing between lessons;
//    - the one script message handler, `deskbuddyLesson`, only understands
//      `ready`, `stepChanged` and `error` (see `LessonPageMessage`).
//
//  The user script injected at document end also makes Deskbuddy the only
//  voice: see `injectedBridgeScriptSource`. Presentation is always "hologram
//  mode": the web view draws no background and `lesson-hologram.js` (injected
//  at document start) hides all page chrome and text and makes the page and its
//  WebGL canvas transparent, so only the object floats over the user's screen.
//

import AppKit
import WebKit

/// `WKWebView.acceptsFirstMouse(for:)` is false. On an inactive window (the
/// lesson panel is non-activating, so it is inactive whenever the user is in
/// another app) AppKit then spends the first mouseDown on making the window key
/// and never delivers it to the page, so the first drag did nothing. Returning
/// true delivers that first click and drag to the page like any later one.
final class LessonWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

@MainActor
final class LessonWebViewController: NSObject {
    static let messageHandlerName = "deskbuddyLesson"
    /// A page that has not reported `ready` by now is treated as broken.
    static let readyTimeoutSeconds: TimeInterval = 8

    let webView: WKWebView
    /// Called for every message from the page, and for `error` when loading or the ready timeout fails.
    var onPageMessage: ((LessonPageMessage) -> Void)?

    private let isHologramScriptAvailable: Bool
    private var lessonFileURL: URL?
    private var readyTimeoutTask: Task<Void, Never>?
    private var hasReceivedReady = false
    private var hasReportedLoadFailure = false

    /// `hologramScriptSource` is `lesson-hologram.js`; nil reads it from the app bundle.
    /// A missing script makes `load` report an error rather than show an opaque page.
    init(hologramScriptSource: String? = nil) {
        let webViewConfiguration = WKWebViewConfiguration()
        webViewConfiguration.websiteDataStore = .nonPersistent()
        webViewConfiguration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let resolvedHologramScriptSource = hologramScriptSource ?? Self.hologramScriptSourceFromBundle()
        if let resolvedHologramScriptSource {
            webViewConfiguration.userContentController.addUserScript(
                WKUserScript(source: resolvedHologramScriptSource, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
        isHologramScriptAvailable = resolvedHologramScriptSource != nil

        let bridgeScript = WKUserScript(
            source: Self.injectedBridgeScriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        webViewConfiguration.userContentController.addUserScript(bridgeScript)

        webView = LessonWebView(frame: .zero, configuration: webViewConfiguration)
        super.init()

        // No box: the page background must not be painted by the web view either.
        // `drawsBackground` is the long-standing switch; `underPageBackgroundColor`
        // covers the area behind and past the page (rubber-banding).
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .clear

        // The user content controller keeps its handler alive, so it gets a weak
        // proxy; otherwise this controller (and the web view) could never be freed.
        webViewConfiguration.userContentController.add(
            WeakLessonScriptMessageHandler(target: self),
            name: Self.messageHandlerName
        )
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    // MARK: - Loading

    /// Blocks the network, then loads `lessonFileURL` with read access to its
    /// own folder only. Reports an `error` message (and loads nothing) when the
    /// block list cannot be installed.
    func load(lessonFileURL: URL) async {
        self.lessonFileURL = lessonFileURL
        guard isHologramScriptAvailable else {
            reportLoadFailure("The lesson presentation script is missing from the app.")
            return
        }
        do {
            let networkBlockingRuleList = try await Self.compileNetworkBlockingRuleList()
            webView.configuration.userContentController.add(networkBlockingRuleList)
        } catch {
            reportLoadFailure("Could not lock down the lesson page: \(error.localizedDescription)")
            return
        }

        startReadyTimeout()
        webView.loadFileURL(lessonFileURL, allowingReadAccessTo: lessonFileURL.deletingLastPathComponent())
    }

    private static func hologramScriptSourceFromBundle() -> String? {
        guard let scriptURL = Bundle.main.url(forResource: "lesson-hologram", withExtension: "js") else { return nil }
        return try? String(contentsOf: scriptURL, encoding: .utf8)
    }

    private static func compileNetworkBlockingRuleList() async throws -> WKContentRuleList {
        // One rule per scheme: WebKit content blockers do not support "(a|b)" alternation in a url-filter.
        let ruleListJSON = """
        [
          {"trigger": {"url-filter": "^https?://"}, "action": {"type": "block"}},
          {"trigger": {"url-filter": "^wss?://"}, "action": {"type": "block"}}
        ]
        """
        guard let compiledRuleList = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "deskbuddy.lesson.block-network",
            encodedContentRuleList: ruleListJSON
        ) else {
            throw NSError(domain: "LessonWebView", code: 1, userInfo: [NSLocalizedDescriptionKey: "empty rule list"])
        }
        return compiledRuleList
    }

    // MARK: - Commands to the page

    /// Moves the scene to step `stepIndex`. `stepIndex` is an Int, so it is safe to put in the script text.
    func seekStep(_ stepIndex: Int) {
        webView.evaluateJavaScript("window.__studio && window.__studio.seekStep(\(stepIndex));", completionHandler: nil)
    }

    /// Reveals each part label (director callout or live-lesson label) the given
    /// number of seconds from now; `target` is the part key. Replaces any earlier
    /// schedule. The page keeps every label hidden until told (see lesson-hologram.js).
    func revealLabels(_ labelRevealSchedule: [(target: String, offsetSeconds: TimeInterval)]) {
        let scheduleObjects: [[String: Any]] = labelRevealSchedule.map { ["target": $0.target, "offsetSeconds": $0.offsetSeconds] }
        guard let scheduleJSON = Self.javaScriptLiteral(for: scheduleObjects) else { return }
        webView.evaluateJavaScript("window.__deskbuddyRevealLabels && window.__deskbuddyRevealLabels(\(scheduleJSON));", completionHandler: nil)
    }

    /// Fades out every label and cancels pending reveals (the step ended).
    func hideLabels() {
        webView.evaluateJavaScript("window.__deskbuddyHideLabels && window.__deskbuddyHideLabels();", completionHandler: nil)
    }

    /// Live lessons: hands the page the next piece of the model's program. The
    /// page scans it into statements and runs them; a statement after a `say()`
    /// waits for `seekStep` to reach that beat unless the narrator is already there.
    func feedLiveText(_ text: String) {
        // JSON allows only containers at the top level, so the text travels in a one-element array.
        guard let textInArrayLiteral = Self.javaScriptLiteral(for: [text]) else { return }
        webView.evaluateJavaScript("window.__live && window.__live.feed(\(textInArrayLiteral)[0]);", completionHandler: nil)
    }

    /// Live lessons: the model has finished. The page flushes its last statement and reports `liveFinished`.
    func finishLiveText() {
        webView.evaluateJavaScript("window.__live && window.__live.finish();", completionHandler: nil)
    }

    /// A JSON value as JavaScript source. JSON is a JavaScript subset apart from
    /// the U+2028/2029 separators, which are escaped here.
    private static func javaScriptLiteral(for jsonObject: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(jsonObject),
              let jsonData = try? JSONSerialization.data(withJSONObject: jsonObject),
              let jsonText = String(data: jsonData, encoding: .utf8) else { return nil }
        return jsonText
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    func pauseLessonPage() {
        webView.evaluateJavaScript("window.__studio && window.__studio.pause();", completionHandler: nil)
    }

    /// Removes the bridge and stops the page. The controller is not reusable afterwards.
    func tearDown() {
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        onPageMessage = nil
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        webView.configuration.userContentController.removeAllUserScripts()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    // MARK: - Messages from the page

    fileprivate func receive(scriptMessage: WKScriptMessage) {
        guard scriptMessage.frameInfo.isMainFrame, let pageMessage = LessonPageMessage.parse(body: scriptMessage.body) else { return }
        if case .ready = pageMessage {
            hasReceivedReady = true
            readyTimeoutTask?.cancel()
        }
        onPageMessage?(pageMessage)
    }

    private func startReadyTimeout() {
        readyTimeoutTask?.cancel()
        readyTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.readyTimeoutSeconds))
            guard let self, !Task.isCancelled, !self.hasReceivedReady else { return }
            self.reportLoadFailure("The lesson did not become ready in time.")
        }
    }

    private func reportLoadFailure(_ failureDescription: String) {
        // One failure report is enough; a later timeout must not repeat it.
        guard !hasReportedLoadFailure else { return }
        hasReportedLoadFailure = true
        readyTimeoutTask?.cancel()
        onPageMessage?(.error(message: failureDescription))
    }

    // MARK: - The injected bridge script

    /// Runs at document end in the lesson page.
    ///
    /// Muting the page's own voice. Visualize's director has no speech
    /// synthesis; its only audio is pre-baked clips played through
    /// `new Audio(...)` when its own Play button is pressed while sound is on.
    /// So the script (1) calls `__studio.pause()`, (2) presses the page's Sound
    /// button once so the director's `soundOn` is false, and (3) replaces
    /// `HTMLMediaElement.prototype.play` and `speechSynthesis.speak` with
    /// no-ops. `lesson-hologram.js` hides the page's Play and Sound buttons and
    /// swallows its keyboard shortcuts, so playback cannot be turned back on.
    ///
    /// Before `ready` it runs `__deskbuddyHolographicTweaks()` (transparent scene).
    ///
    /// Reporting. It waits for `window.__studio`, then posts `ready` with the
    /// steps (only title, narration and narrationByVariant, not the heavy
    /// fields). The director has no step-change event, so it polls
    /// `currentStep` every 500 ms and posts `stepChanged` when the page's own
    /// controls move it. Script errors are posted as `error`.
    private static let injectedBridgeScriptSource = #"""
    (function () {
      "use strict";
      if (window.__deskbuddyLessonBridgeInstalled) { return; }
      window.__deskbuddyLessonBridgeInstalled = true;

      var post = function (message) {
        try { window.webkit.messageHandlers.deskbuddyLesson.postMessage(message); } catch (ignored) {}
      };

      // Only Deskbuddy speaks.
      try {
        HTMLMediaElement.prototype.play = function () {
          try { this.muted = true; this.pause(); } catch (ignored) {}
          return Promise.resolve();
        };
      } catch (ignored) {}
      try {
        if (window.speechSynthesis) { window.speechSynthesis.speak = function () {}; }
      } catch (ignored) {}
      // The page's Play and Sound buttons and its keyboard shortcuts are removed
      // by lesson-hologram.js (hologram mode hides all chrome and swallows keys).

      // Errors, at most a few so a broken animation loop cannot flood the bridge.
      var postedErrorCount = 0;
      var postError = function (text) {
        if (postedErrorCount >= 3) { return; }
        postedErrorCount += 1;
        post({ type: "error", message: String(text || "Script error") });
      };
      window.addEventListener("error", function (event) { postError(event && event.message); });
      window.addEventListener("unhandledrejection", function (event) {
        postError(event && event.reason && event.reason.message ? event.reason.message : "Unhandled promise rejection");
      });

      var announceReadyIfStudioExists = function () {
        var studio = window.__studio;
        if (!studio || !studio.steps) { return false; }

        if (window.__deskbuddyHolographicTweaks) { window.__deskbuddyHolographicTweaks(); }
        studio.pause();
        var soundButton = document.getElementById("sd-sound-btn");
        if (soundButton && soundButton.getAttribute("aria-pressed") === "true") { soundButton.click(); }

        var reportedSteps = Array.prototype.map.call(studio.steps, function (step) {
          return {
            step: step.step,
            title: step.title,
            narration: step.narration,
            narrationByVariant: step.narrationByVariant || null,
            callouts: step.callouts || []
          };
        });
        post({ type: "ready", title: document.title || "", variant: studio.variant || null, steps: reportedSteps });

        var lastReportedStep = studio.currentStep;
        setInterval(function () {
          var currentStep = studio.currentStep;
          if (currentStep !== lastReportedStep) {
            lastReportedStep = currentStep;
            post({ type: "stepChanged", index: currentStep });
          }
        }, 500);
        return true;
      };

      if (!announceReadyIfStudioExists()) {
        var waitForStudio = setInterval(function () {
          if (announceReadyIfStudioExists()) { clearInterval(waitForStudio); }
        }, 50);
      }
    })();
    """#
}

// MARK: - Navigation and window requests

extension LessonWebViewController: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let lessonFileURL else {
            decisionHandler(.cancel)
            return
        }
        let navigationDecision = LessonNavigationPolicy.decision(
            for: navigationAction.request.url,
            isUserClickedLink: navigationAction.navigationType == .linkActivated,
            lessonFileURL: lessonFileURL
        )
        switch navigationDecision {
        case .allow:
            decisionHandler(.allow)
        case .openInDefaultBrowser:
            if let requestedURL = navigationAction.request.url { NSWorkspace.shared.open(requestedURL) }
            decisionHandler(.cancel)
        case .cancel:
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        reportLoadFailure("The lesson failed to load: \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        reportLoadFailure("The lesson failed to load: \(error.localizedDescription)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reportLoadFailure("The lesson page stopped unexpectedly.")
    }
}

extension LessonWebViewController: WKUIDelegate {
    /// `target="_blank"` links and `window.open` land here. No extra web view is
    /// ever created; a clicked web link goes to the default browser.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let lessonFileURL {
            let navigationDecision = LessonNavigationPolicy.decision(
                for: navigationAction.request.url,
                isUserClickedLink: navigationAction.navigationType == .linkActivated,
                lessonFileURL: lessonFileURL
            )
            if navigationDecision == .openInDefaultBrowser, let requestedURL = navigationAction.request.url {
                NSWorkspace.shared.open(requestedURL)
            }
        }
        return nil
    }
}

/// Forwards script messages to the controller without the user content
/// controller owning the controller.
private final class WeakLessonScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: LessonWebViewController?

    init(target: LessonWebViewController) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            target?.receive(scriptMessage: message)
        }
    }
}
