//
//  ClickyAnalytics.swift
//  leanring-buddy
//
//  Centralized PostHog analytics wrapper. All event names and properties
//  are defined here so instrumentation is consistent and easy to audit.
//  Events carry names, counts and short identifiers only: never transcripts,
//  replies, screen content or personal data. Every capture goes through
//  `capture(_:properties:)`, which honours `deskbuddy.analyticsEnabled`.
//

import Foundation
import PostHog

enum ClickyAnalytics {

    // MARK: - Setup

    /// True once PostHog has been set up with a project key. Without a key
    /// (the default), analytics stay off and capture calls are no-ops.
    private(set) static var isConfigured = false

    /// User setting (General → Support). Defaults to on when never set.
    static let analyticsEnabledUserDefaultsKey = "deskbuddy.analyticsEnabled"

    static var isAnalyticsEnabled: Bool {
        UserDefaults.standard.object(forKey: analyticsEnabledUserDefaultsKey) as? Bool ?? true
    }

    /// Saves the setting and opts PostHog in or out, which also stops its
    /// automatic lifecycle events while analytics are off.
    static func setAnalyticsEnabled(_ isEnabled: Bool) {
        UserDefaults.standard.set(isEnabled, forKey: analyticsEnabledUserDefaultsKey)
        guard isConfigured else { return }
        if isEnabled {
            PostHogSDK.shared.optIn()
        } else {
            PostHogSDK.shared.optOut()
        }
    }

    static func configure() {
        guard let postHogAPIKey = AppBundleConfiguration.overridableStringValue(forKey: "PostHogAPIKey") else {
            print("ℹ️ Analytics disabled: no PostHogAPIKey configured")
            return
        }
        let postHogHost = AppBundleConfiguration.overridableStringValue(forKey: "PostHogHost") ?? "https://us.i.posthog.com"
        let config = PostHogConfig(apiKey: postHogAPIKey, host: postHogHost)
        config.optOut = !isAnalyticsEnabled
        PostHogSDK.shared.setup(config)
        isConfigured = true
        // PostHog persists its own opt-out flag; re-sync it with our setting.
        setAnalyticsEnabled(isAnalyticsEnabled)
    }

    /// The only path to PostHog: a no-op without a key or when the user
    /// turned analytics off.
    private static func capture(_ eventName: String, properties: [String: Any]? = nil) {
        guard isConfigured, isAnalyticsEnabled else { return }
        PostHogSDK.shared.capture(eventName, properties: properties)
    }

    // MARK: - App Lifecycle

    /// Fired once on every app launch in applicationDidFinishLaunching.
    static func trackAppOpened() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        capture("app_opened", properties: [
            "app_version": version
        ])
    }

    // MARK: - Onboarding

    /// User clicked the Start button to begin onboarding for the first time.
    static func trackOnboardingStarted() {
        capture("onboarding_started")
    }

    /// User clicked "Watch Onboarding Again" from the panel footer.
    static func trackOnboardingReplayed() {
        capture("onboarding_replayed")
    }

    /// The onboarding video finished playing to the end.
    static func trackOnboardingVideoCompleted() {
        capture("onboarding_video_completed")
    }

    /// The 40s onboarding demo interaction where Clicky points at something.
    static func trackOnboardingDemoTriggered() {
        capture("onboarding_demo_triggered")
    }

    // MARK: - Permissions

    /// All three permissions (accessibility, screen recording, mic) are granted.
    static func trackAllPermissionsGranted() {
        capture("all_permissions_granted")
    }

    /// A single permission was granted. Called when polling detects a change.
    static func trackPermissionGranted(permission: String) {
        capture("permission_granted", properties: [
            "permission": permission
        ])
    }

    // MARK: - Voice Interaction

    /// User pressed the push-to-talk shortcut (control+option) to start talking.
    static func trackPushToTalkStarted() {
        capture("push_to_talk_started")
    }

    /// User released the shortcut — transcript is being finalized.
    static func trackPushToTalkReleased() {
        capture("push_to_talk_released")
    }

    /// Transcription completed and the user's message is being sent to the AI.
    /// Only the length is sent, never the words.
    static func trackUserMessageSent(transcript: String) {
        capture("user_message_sent", properties: [
            "character_count": transcript.count
        ])
    }

    /// Claude responded and the response is being spoken via TTS.
    static func trackAIResponseReceived(response: String) {
        capture("ai_response_received", properties: [
            "character_count": response.count
        ])
    }

    /// Claude's response included a [POINT:x,y:label] coordinate tag,
    /// so the buddy is flying to point at a UI element.
    /// The label describes what is on the user's screen, so only its
    /// presence is sent.
    static func trackElementPointed(elementLabel: String?) {
        capture("element_pointed", properties: [
            "has_label": elementLabel?.isEmpty == false
        ])
    }

    // MARK: - Errors

    /// An error occurred during the AI response pipeline.
    static func trackResponseError(error: String) {
        capture("response_error", properties: [
            "error": redactedErrorDescription(error)
        ])
    }

    /// An error occurred during TTS playback.
    static func trackTTSError(error: String) {
        capture("tts_error", properties: [
            "error": redactedErrorDescription(error)
        ])
    }

    /// Error text can echo URLs or server replies: keep the first 120
    /// characters with emails, tokens, paths and names scrubbed.
    private static func redactedErrorDescription(_ errorDescription: String) -> String {
        PrivacyRedaction.redact(
            String(errorDescription.prefix(120)),
            personalNames: PrivacyRedaction.personalNames(accountShortName: NSUserName(), fullName: NSFullUserName())
        )
    }

    // MARK: - P5 features (names and short identifiers only)

    /// A Home window settings page was shown (`HomeSettingsPage` raw value).
    static func trackSettingsOpened(page: String) {
        capture("settings_opened", properties: [
            "page": PrivacyRedaction.analyticsSafeIdentifier(page)
        ])
    }

    /// An onboarding step became visible (e.g. "microphone", "done").
    static func trackOnboardingStep(step: String) {
        capture("onboarding_step", properties: [
            "step": PrivacyRedaction.analyticsSafeIdentifier(step)
        ])
    }

    /// A scheduled routine ran. Only the outcome, never its title or prompt.
    static func trackRoutineRan(succeeded: Bool) {
        capture("routine_ran", properties: [
            "succeeded": succeeded
        ])
    }

    /// A background job started. `source` says how (e.g. "voice", "routine",
    /// "suggestion"); the task text is never sent.
    static func trackJobStarted(source: String) {
        capture("job_started", properties: [
            "source": PrivacyRedaction.analyticsSafeIdentifier(source)
        ])
    }

    /// A background job ended with a status ("done", "failed", "cancelled").
    static func trackJobFinished(status: String) {
        capture("job_finished", properties: [
            "status": PrivacyRedaction.analyticsSafeIdentifier(status)
        ])
    }

    /// An app integration was connected (toolkit slug such as "gmail").
    static func trackIntegrationConnected(toolkit: String) {
        capture("integration_connected", properties: [
            "toolkit": PrivacyRedaction.analyticsSafeIdentifier(toolkit)
        ])
    }

    /// The browser extension connected to the app.
    static func trackBrowserConnected() {
        capture("browser_connected")
    }

    /// The upgrade paywall was shown. `reason` is a short code such as
    /// "agent_limit".
    static func trackPaywallShown(reason: String) {
        capture("paywall_shown", properties: [
            "reason": PrivacyRedaction.analyticsSafeIdentifier(reason)
        ])
    }

    /// The user pressed "Check for updates".
    static func trackUpdateCheckRequested() {
        capture("update_check_requested")
    }

    /// A diagnostics report was saved ("github" or "finder").
    static func trackBugReportPrepared(destination: String) {
        capture("bug_report_prepared", properties: [
            "destination": PrivacyRedaction.analyticsSafeIdentifier(destination)
        ])
    }
}
