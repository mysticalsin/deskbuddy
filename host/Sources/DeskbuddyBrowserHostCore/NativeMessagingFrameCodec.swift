//
//  NativeMessagingFrameCodec.swift
//  DeskbuddyBrowserHostCore
//
//  Chrome native messaging framing: every message is a 4-byte length in the
//  machine's native byte order (little-endian on every Mac Chrome runs on)
//  followed by that many bytes of UTF-8 JSON.
//
//  Chrome lets the extension send up to 64 MiB to the host, but only 1 MB
//  from the host to the extension, so the two directions have different
//  limits. Reads arrive in arbitrary chunks from stdin, so the decoder keeps
//  partial frames until the rest arrives.
//

import Foundation

public enum NativeMessagingFrameLimits {
    /// Largest frame the extension may send us (Chrome's own limit).
    public static let maximumIncomingFrameByteCount = 64 * 1024 * 1024

    /// Host → extension frames must stay strictly below 1 MB, or Chrome
    /// drops the connection. Anything at or above this size is not sent.
    public static let outgoingFrameByteCountLimit = 1024 * 1024

    /// Size of the length prefix that starts every frame.
    public static let lengthPrefixByteCount = 4
}

public enum NativeMessagingFrameError: Error, Equatable {
    /// The extension announced a frame larger than 64 MiB. The stream cannot
    /// be resynchronised after this, so the host has to exit.
    case incomingFrameTooLarge(announcedByteCount: Int)
    /// A host → extension payload would reach Chrome's 1 MB limit.
    case outgoingFrameTooLarge(payloadByteCount: Int)
}

public enum NativeMessagingFrameEncoder {
    /// Prefixes `jsonPayload` with its little-endian uint32 length.
    /// Throws when the payload would break Chrome's 1 MB host → extension limit.
    public static func encodeFrame(jsonPayload: Data) throws -> Data {
        guard jsonPayload.count < NativeMessagingFrameLimits.outgoingFrameByteCountLimit else {
            throw NativeMessagingFrameError.outgoingFrameTooLarge(payloadByteCount: jsonPayload.count)
        }
        let payloadByteCount = UInt32(jsonPayload.count)
        var frameData = Data(capacity: NativeMessagingFrameLimits.lengthPrefixByteCount + jsonPayload.count)
        frameData.append(UInt8(truncatingIfNeeded: payloadByteCount))
        frameData.append(UInt8(truncatingIfNeeded: payloadByteCount >> 8))
        frameData.append(UInt8(truncatingIfNeeded: payloadByteCount >> 16))
        frameData.append(UInt8(truncatingIfNeeded: payloadByteCount >> 24))
        frameData.append(jsonPayload)
        return frameData
    }
}

/// Incremental decoder for the extension → host stream. Feed it whatever
/// `read(2)` returned with `appendReceivedBytes`, then drain complete frames
/// with `nextCompleteFrame()` until it returns nil.
public struct NativeMessagingFrameDecoder {
    private var bufferedBytes = Data()

    public init() {}

    /// Bytes received but not yet returned as part of a complete frame.
    public var bufferedByteCount: Int { bufferedBytes.count }

    public mutating func appendReceivedBytes(_ receivedBytes: Data) {
        bufferedBytes.append(receivedBytes)
    }

    /// The next complete frame's JSON payload, or nil when more bytes are
    /// needed. Throws as soon as a length prefix announces an oversize frame,
    /// without waiting for (or buffering) its body.
    public mutating func nextCompleteFrame() throws -> Data? {
        let prefixByteCount = NativeMessagingFrameLimits.lengthPrefixByteCount
        guard bufferedBytes.count >= prefixByteCount else { return nil }

        let prefixStartIndex = bufferedBytes.startIndex
        let announcedPayloadByteCount =
            Int(bufferedBytes[prefixStartIndex])
            | Int(bufferedBytes[prefixStartIndex + 1]) << 8
            | Int(bufferedBytes[prefixStartIndex + 2]) << 16
            | Int(bufferedBytes[prefixStartIndex + 3]) << 24

        guard announcedPayloadByteCount <= NativeMessagingFrameLimits.maximumIncomingFrameByteCount else {
            throw NativeMessagingFrameError.incomingFrameTooLarge(announcedByteCount: announcedPayloadByteCount)
        }

        let completeFrameByteCount = prefixByteCount + announcedPayloadByteCount
        guard bufferedBytes.count >= completeFrameByteCount else { return nil }

        let payloadStartIndex = prefixStartIndex + prefixByteCount
        let payloadEndIndex = prefixStartIndex + completeFrameByteCount
        let framePayload = Data(bufferedBytes[payloadStartIndex..<payloadEndIndex])
        // Re-base the remaining bytes so indices start at zero again and the
        // consumed frame's memory can be released.
        bufferedBytes = Data(bufferedBytes[payloadEndIndex...])
        return framePayload
    }
}
