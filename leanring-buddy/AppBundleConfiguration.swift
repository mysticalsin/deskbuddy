//
//  AppBundleConfiguration.swift
//  leanring-buddy
//
//  Shared helper for reading runtime configuration from the built app bundle.
//

import Foundation

enum AppBundleConfiguration {
    static func stringValue(forKey key: String) -> String? {
        if let value = Bundle.main.object(forInfoDictionaryKey: key) as? String {
            let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedValue.isEmpty {
                return trimmedValue
            }
        }

        guard let resourceInfoPath = Bundle.main.path(forResource: "Info", ofType: "plist"),
              let resourceInfo = NSDictionary(contentsOfFile: resourceInfoPath),
              let value = resourceInfo[key] as? String else {
            return nil
        }

        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedValue.isEmpty ? nil : trimmedValue
    }

    /// Reads a value from UserDefaults first, then from Info.plist. The
    /// UserDefaults override lets each developer point the app at their own
    /// worker without committing URLs or tokens, e.g.
    /// `defaults write com.deskbuddy.app WorkerBaseURL https://my-worker.example.workers.dev`
    static func overridableStringValue(forKey key: String) -> String? {
        if let userDefaultsValue = UserDefaults.standard.string(forKey: key) {
            let trimmedUserDefaultsValue = userDefaultsValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedUserDefaultsValue.isEmpty {
                return trimmedUserDefaultsValue
            }
        }
        return stringValue(forKey: key)
    }

    /// Base URL of the Cloudflare Worker proxy that holds all API keys.
    static var workerBaseURL: String {
        let configuredWorkerBaseURL = overridableStringValue(forKey: "WorkerBaseURL") ?? "http://localhost:8787"
        return configuredWorkerBaseURL.hasSuffix("/") ? String(configuredWorkerBaseURL.dropLast()) : configuredWorkerBaseURL
    }

    /// Shared secret the worker checks in the `X-App-Token` header so a
    /// deployed worker is not an open proxy for anyone who finds its URL.
    static var workerAppToken: String? {
        return overridableStringValue(forKey: "WorkerAppToken")
    }

    /// Supabase project URL (e.g. `https://abcd.supabase.co`) for sign-in.
    /// Without it, `AuthManager` reports sign-in as unavailable.
    static var supabaseURL: String? {
        guard let configuredSupabaseURL = overridableStringValue(forKey: "SupabaseURL") else { return nil }
        return configuredSupabaseURL.hasSuffix("/") ? String(configuredSupabaseURL.dropLast()) : configuredSupabaseURL
    }

    /// Supabase anon (publishable) key, sent as `apikey` to Supabase Auth.
    /// It is public by design; row-level security and the worker protect data.
    static var supabaseAnonKey: String? {
        return overridableStringValue(forKey: "SupabaseAnonKey")
    }

    /// Sparkle appcast URL (`SUFeedURL`). Empty in the repo, so the updater
    /// stays off until a release build sets it. The UserDefaults override
    /// lets a tester point at a staging feed; it is safe because every
    /// update must still be signed with the bundle's EdDSA key.
    static var sparkleFeedURL: String? {
        return overridableStringValue(forKey: "SUFeedURL")
    }

    /// Sparkle EdDSA public key (`SUPublicEDKey`, base64). Read from the
    /// bundle only, never UserDefaults: Sparkle itself reads it from
    /// Info.plist, and an overridable signing key would defeat the check.
    static var sparklePublicEDKey: String? {
        return stringValue(forKey: "SUPublicEDKey")
    }

    /// The signed-in user's Supabase access token, mirrored here by
    /// `AuthManager` whenever its session changes (sign-in, refresh, sign-out).
    /// Most worker clients build their requests synchronously, so they read
    /// this snapshot instead of awaiting the auth manager.
    static var signedInWorkerAccessToken: String?

    /// Adds the worker auth headers to a request bound for the worker proxy:
    /// the app token when configured, and the signed-in user's access token.
    /// The worker accepts either.
    static func applyWorkerAuthentication(to request: inout URLRequest) {
        if let workerAppToken {
            request.setValue(workerAppToken, forHTTPHeaderField: "X-App-Token")
        }
        if let signedInWorkerAccessToken {
            request.setValue("Bearer \(signedInWorkerAccessToken)", forHTTPHeaderField: "Authorization")
        }
    }
}
