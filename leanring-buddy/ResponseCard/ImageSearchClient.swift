//
//  ImageSearchClient.swift
//  leanring-buddy
//
//  Calls the worker's `POST /images/search` (Brave when the worker has a key,
//  else Wikimedia Commons) with the same authentication headers every other
//  worker client sends. Used by the picture card and the drawing `photo()` mark.
//

import Foundation

enum ImageSearchClientError: Error, LocalizedError {
    case invalidWorkerURL
    case workerRejectedRequest(statusCode: Int)

    var errorDescription: String? {
        switch self {
        case .invalidWorkerURL:
            return "The worker address is not a valid URL."
        case .workerRejectedRequest(let statusCode):
            return "Image search failed (HTTP \(statusCode))."
        }
    }
}

final class ImageSearchClient {
    static let shared = ImageSearchClient()

    /// The worker accepts 1 to 12 images per search.
    static let defaultImageCount = 6

    private let urlSession: URLSession

    init(urlSession: URLSession = .shared) {
        self.urlSession = urlSession
    }

    func searchImages(query: String, count: Int = ImageSearchClient.defaultImageCount) async throws -> [ImageSearchResultItem] {
        guard let searchURL = URL(string: "\(AppBundleConfiguration.workerBaseURL)/images/search") else {
            throw ImageSearchClientError.invalidWorkerURL
        }

        var request = URLRequest(url: searchURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        AppBundleConfiguration.applyWorkerAuthentication(to: &request)
        request.httpBody = try JSONEncoder().encode(ImageSearchRequestBody(query: query, count: count))

        let (responseData, response) = try await urlSession.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw ImageSearchClientError.workerRejectedRequest(statusCode: statusCode)
        }
        return try JSONDecoder().decode(ImageSearchResponse.self, from: responseData).images
    }
}
