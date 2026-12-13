//
//  ImageSearchModels.swift
//  leanring-buddy
//
//  Pure Foundation types for the worker's `POST /images/search` route, shared
//  by the picture card and the drawing `photo()` mark. Kept apart from
//  `ImageSearchClient` so the logic tests can compile them without the app's
//  configuration code. Marked nonisolated because the app target defaults to
//  MainActor isolation and the client decodes these off the main thread.
//

import Foundation

nonisolated struct ImageSearchRequestBody: Encodable, Equatable, Sendable {
    let query: String
    let count: Int
}

nonisolated struct ImageSearchResultItem: Decodable, Equatable, Sendable, Identifiable {
    let url: String
    let thumbnailUrl: String
    let width: Int
    let height: Int
    let title: String
    let sourceDomain: String

    var id: String { url }

    /// The full-size image, or nil unless it is an http(s) address, so a
    /// hostile search result can never make the app open a file: or javascript: URL.
    var fullImageURL: URL? { Self.webURL(from: url) }

    var thumbnailURL: URL? { Self.webURL(from: thumbnailUrl) }

    private static func webURL(from urlString: String) -> URL? {
        guard let parsedURL = URL(string: urlString),
              let scheme = parsedURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return parsedURL
    }
}

nonisolated struct ImageSearchResponse: Decodable, Equatable, Sendable {
    let images: [ImageSearchResultItem]
}
