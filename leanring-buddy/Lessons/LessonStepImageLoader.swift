//
//  LessonStepImageLoader.swift
//  leanring-buddy
//
//  Finds and downloads the photo for a lesson step's image query. The search
//  is the existing worker `/images/search` (`ImageSearchClient`: Brave when the
//  worker has a key, else Wikimedia Commons); nothing new. The app downloads
//  the picture itself and the lesson draws it natively, so the lesson web
//  view keeps its network block.
//

import AppKit
import Foundation

enum LessonStepImageLoader {
    /// A photo is one decorative picture, not a download manager: small cap, short timeout.
    private static let maximumImageByteCount = 8 * 1024 * 1024
    private static let downloadTimeoutSeconds: TimeInterval = 10

    /// The first search result that downloads and decodes, trying its full-size
    /// picture and then its thumbnail. Nil when the search or every download fails.
    static func loadFirstImage(forQuery query: String) async -> NSImage? {
        let searchResults: [ImageSearchResultItem]
        do {
            searchResults = try await ImageSearchClient.shared.searchImages(query: query, count: 3)
        } catch {
            print("⚠️ Lesson image search failed for \"\(query)\": \(error.localizedDescription)")
            return nil
        }

        // Only the first result is used, as designed; its thumbnail is the fallback
        // when the full-size file is too large or not an image.
        guard let firstResult = searchResults.first else { return nil }
        for candidateURL in [firstResult.fullImageURL, firstResult.thumbnailURL].compactMap({ $0 }) {
            if let downloadedImage = await downloadImage(from: candidateURL) { return downloadedImage }
        }
        return nil
    }

    private static func downloadImage(from imageURL: URL) async -> NSImage? {
        var request = URLRequest(url: imageURL)
        request.timeoutInterval = downloadTimeoutSeconds
        do {
            let (imageData, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode),
                  imageData.count <= maximumImageByteCount else { return nil }
            return NSImage(data: imageData)
        } catch {
            return nil
        }
    }
}
