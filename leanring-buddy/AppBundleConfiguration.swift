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

    /// Adds the worker auth header to a request bound for the worker proxy.
    static func applyWorkerAuthentication(to request: inout URLRequest) {
        if let workerAppToken {
            request.setValue(workerAppToken, forHTTPHeaderField: "X-App-Token")
        }
    }
}
