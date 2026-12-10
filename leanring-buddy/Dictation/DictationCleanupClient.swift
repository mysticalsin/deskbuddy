//
//  DictationCleanupClient.swift
//  leanring-buddy
//
//  Sends a raw dictation transcript to the worker's `/dictation/cleanup`
//  route (punctuation, casing, filler removal, dictionary spellings) and
//  returns the cleaned text. Cleanup is best-effort: on any failure the raw
//  transcript is returned so dictation never loses the user's words.
//

import Foundation

struct DictationCleanupClient {
    private struct CleanupRequestBody: Encodable {
        let text: String
        let language: String
        let dictionary: [String]
    }

    private struct CleanupResponseBody: Decodable {
        let text: String
    }

    /// Cleanup runs between key release and paste, so a slow worker must not
    /// hold the user's text hostage for long.
    var requestTimeoutSeconds: TimeInterval = 8
    var urlSession: URLSession = .shared

    func cleanUp(rawText: String, languageCode: String, dictionaryEntries: [String]) async -> String {
        let trimmedRawText = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRawText.isEmpty else { return rawText }

        guard let cleanupURL = URL(string: "\(AppBundleConfiguration.workerBaseURL)/dictation/cleanup") else {
            return rawText
        }

        var request = URLRequest(url: cleanupURL)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        AppBundleConfiguration.applyWorkerAuthentication(to: &request)

        do {
            request.httpBody = try JSONEncoder().encode(
                CleanupRequestBody(text: trimmedRawText, language: languageCode, dictionary: dictionaryEntries)
            )

            let (responseData, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                print("⚠️ Dictation cleanup: HTTP \(statusCode), using raw transcript")
                return rawText
            }

            let cleanupResponse = try JSONDecoder().decode(CleanupResponseBody.self, from: responseData)
            let cleanedText = cleanupResponse.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleanedText.isEmpty ? rawText : cleanedText
        } catch {
            print("⚠️ Dictation cleanup failed (\(error.localizedDescription)), using raw transcript")
            return rawText
        }
    }
}
