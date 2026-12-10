//
//  LocalMCPHTTP.swift
//  leanring-buddy
//
//  Pure (Foundation-only) HTTP/1.1 pieces for the local MCP server: an
//  incremental request parser (bytes arrive in arbitrary TCP-sized pieces),
//  a response serializer and the constant-time bearer-token check.
//
//  Scope is deliberately small. Clients are the agent harness and the native
//  browser host on this Mac, both sending `POST` with `Content-Length`. No
//  chunked request bodies, no pipelining (one request is answered before the
//  next is read; bytes that arrive early stay buffered for the next parse).
//
//  `nonisolated` because the app target defaults to MainActor isolation and
//  the logic tests compile this file on its own.
//

import Foundation

nonisolated struct LocalMCPHTTPRequest: Equatable, Sendable {
    let method: String
    /// The request target without the query string.
    let path: String
    let httpVersion: String
    /// Header names lowercased; a repeated header keeps its last value.
    let headers: [String: String]
    let body: Data

    func headerValue(_ headerName: String) -> String? {
        headers[headerName.lowercased()]
    }

    /// HTTP/1.1 keeps the connection open unless the client says `close`;
    /// HTTP/1.0 closes unless it says `keep-alive`.
    var wantsKeepAlive: Bool {
        let connectionHeaderValue = headerValue("connection")?.lowercased() ?? ""
        if httpVersion == "HTTP/1.0" {
            return connectionHeaderValue.contains("keep-alive")
        }
        return !connectionHeaderValue.contains("close")
    }
}

nonisolated enum LocalMCPHTTPParseResult: Equatable, Sendable {
    /// The buffer holds only part of a request; read more and parse again.
    case needsMoreData
    /// A whole request, and how many leading buffer bytes it used.
    case complete(request: LocalMCPHTTPRequest, consumedByteCount: Int)
    /// The request can't be served; answer with this status and close.
    case failure(statusCode: Int, message: String)
}

nonisolated enum LocalMCPHTTPRequestParser {
    /// Contract §2: bodies over 8 MB get 413.
    static let maximumBodyByteCount = 8 * 1024 * 1024
    /// Request line plus headers. Real clients send well under 2 KB.
    static let maximumHeaderByteCount = 64 * 1024

    private static let headerTerminator = Data("\r\n\r\n".utf8)

    /// Parses one request from the start of `buffer`.
    static func parse(_ buffer: Data) -> LocalMCPHTTPParseResult {
        guard let headerTerminatorRange = buffer.range(of: headerTerminator) else {
            if buffer.count > maximumHeaderByteCount {
                return .failure(statusCode: 431, message: "Request headers are too large.")
            }
            return .needsMoreData
        }

        let headerByteCount = headerTerminatorRange.lowerBound - buffer.startIndex
        if headerByteCount > maximumHeaderByteCount {
            return .failure(statusCode: 431, message: "Request headers are too large.")
        }

        guard let headerText = String(data: buffer[buffer.startIndex..<headerTerminatorRange.lowerBound], encoding: .utf8) else {
            return .failure(statusCode: 400, message: "Request headers are not UTF-8.")
        }

        var headerLines = headerText.components(separatedBy: "\r\n")
        let requestLine = headerLines.removeFirst()
        let requestLineParts = requestLine.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard requestLineParts.count == 3, requestLineParts[2].hasPrefix("HTTP/1.") else {
            return .failure(statusCode: 400, message: "Malformed request line.")
        }
        let method = requestLineParts[0].uppercased()
        let requestTarget = requestLineParts[1]
        let httpVersion = requestLineParts[2]
        let path = requestTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? requestTarget

        var headers: [String: String] = [:]
        for headerLine in headerLines where !headerLine.isEmpty {
            guard let colonIndex = headerLine.firstIndex(of: ":") else {
                return .failure(statusCode: 400, message: "Malformed header line.")
            }
            let headerName = headerLine[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let headerValue = headerLine[headerLine.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            guard !headerName.isEmpty else {
                return .failure(statusCode: 400, message: "Malformed header line.")
            }
            headers[headerName] = headerValue
        }

        if let transferEncoding = headers["transfer-encoding"], transferEncoding.lowercased() != "identity" {
            // Our two clients always send Content-Length; refusing chunked
            // bodies keeps the parser small and unambiguous.
            return .failure(statusCode: 411, message: "Send the body with Content-Length.")
        }

        var bodyByteCount = 0
        if let contentLengthText = headers["content-length"] {
            guard let parsedContentLength = Int(contentLengthText), parsedContentLength >= 0 else {
                return .failure(statusCode: 400, message: "Invalid Content-Length.")
            }
            bodyByteCount = parsedContentLength
        }
        if bodyByteCount > maximumBodyByteCount {
            return .failure(statusCode: 413, message: "Request body is larger than 8 MB.")
        }

        let bodyStartIndex = headerTerminatorRange.upperBound
        let availableBodyByteCount = buffer.endIndex - bodyStartIndex
        guard availableBodyByteCount >= bodyByteCount else {
            return .needsMoreData
        }

        let body = Data(buffer[bodyStartIndex..<(bodyStartIndex + bodyByteCount)])
        let request = LocalMCPHTTPRequest(method: method, path: path, httpVersion: httpVersion, headers: headers, body: body)
        let consumedByteCount = (bodyStartIndex - buffer.startIndex) + bodyByteCount
        return .complete(request: request, consumedByteCount: consumedByteCount)
    }
}

nonisolated struct LocalMCPHTTPResponse: Equatable, Sendable {
    let statusCode: Int
    let headers: [(name: String, value: String)]
    let body: Data

    init(statusCode: Int, headers: [(name: String, value: String)] = [], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    static func json(_ jsonData: Data, statusCode: Int = 200) -> LocalMCPHTTPResponse {
        LocalMCPHTTPResponse(statusCode: statusCode, headers: [("Content-Type", "application/json")], body: jsonData)
    }

    /// A plain JSON `{"error": message}` body for transport-level failures
    /// (401, 404, 413…), which are not JSON-RPC messages.
    static func error(statusCode: Int, message: String) -> LocalMCPHTTPResponse {
        let errorBody = LocalMCPJSONValue.object(["error": .string(message)]).serializedData()
        return .json(errorBody, statusCode: statusCode)
    }

    static func == (left: LocalMCPHTTPResponse, right: LocalMCPHTTPResponse) -> Bool {
        left.statusCode == right.statusCode
            && left.body == right.body
            && left.headers.map { "\($0.name):\($0.value)" } == right.headers.map { "\($0.name):\($0.value)" }
    }

    static func reasonPhrase(forStatusCode statusCode: Int) -> String {
        switch statusCode {
        case 200: return "OK"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 411: return "Length Required"
        case 413: return "Payload Too Large"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        default: return "Status"
        }
    }

    /// The bytes to write on the wire. `Content-Length` is always set so the
    /// client can reuse the connection.
    func serialized(keepAlive: Bool) -> Data {
        var headerText = "HTTP/1.1 \(statusCode) \(Self.reasonPhrase(forStatusCode: statusCode))\r\n"
        for header in headers {
            headerText += "\(header.name): \(header.value)\r\n"
        }
        headerText += "Content-Length: \(body.count)\r\n"
        headerText += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n"
        headerText += "Cache-Control: no-store\r\n"
        headerText += "\r\n"
        var responseData = Data(headerText.utf8)
        responseData.append(body)
        return responseData
    }
}

nonisolated enum LocalMCPBearerAuthorization {
    /// True when `Authorization` is exactly `Bearer <expectedToken>`. The
    /// comparison looks at every byte whatever the input, so its timing does
    /// not reveal how much of a guessed token was right.
    static func isAuthorized(authorizationHeaderValue: String?, expectedToken: String) -> Bool {
        guard !expectedToken.isEmpty, let authorizationHeaderValue else { return false }
        let bearerPrefix = "Bearer "
        guard authorizationHeaderValue.count > bearerPrefix.count,
              authorizationHeaderValue.prefix(bearerPrefix.count).lowercased() == bearerPrefix.lowercased() else {
            return false
        }
        let presentedToken = String(authorizationHeaderValue.dropFirst(bearerPrefix.count))
        return constantTimeEquals(Array(presentedToken.utf8), Array(expectedToken.utf8))
    }

    static func constantTimeEquals(_ firstBytes: [UInt8], _ secondBytes: [UInt8]) -> Bool {
        // Length is folded into the difference instead of returning early,
        // and the loop always runs over the longer input.
        var accumulatedDifference: UInt64 = UInt64(firstBytes.count ^ secondBytes.count)
        let comparedLength = max(firstBytes.count, secondBytes.count)
        for byteIndex in 0..<comparedLength {
            let firstByte = byteIndex < firstBytes.count ? firstBytes[byteIndex] : 0
            let secondByte = byteIndex < secondBytes.count ? secondBytes[byteIndex] : 0
            accumulatedDifference |= UInt64(firstByte ^ secondByte)
        }
        return accumulatedDifference == 0
    }
}
