//
//  TakeoverScreenshotProvider.swift
//  leanring-buddy
//
//  Captures the one display a takeover works on, sized so the computer-use
//  model accepts it (TakeoverScreenshotScaling: the toolset rejects oversized
//  screenshots rather than resizing them), and returns it with the mapping
//  from its pixels to CGEvent coordinates. Deskbuddy's own windows (overlay,
//  glow, cards) are left out so the model only sees the user's content.
//

import AppKit
import ScreenCaptureKit

struct TakeoverScreenshot {
    let jpegData: Data
    let mediaType: String
    let displayIdentifier: CGDirectDisplayID
    let coordinateMapping: TakeoverCoordinateMapping

    var base64EncodedImage: String { jpegData.base64EncodedString() }
}

enum TakeoverScreenshotError: LocalizedError {
    case displayNotAvailable
    case encodingFailed
    case oversizedCapture(width: Int, height: Int)

    var errorDescription: String? {
        switch self {
        case .displayNotAvailable: return "The screen Deskbuddy was working on is no longer available."
        case .encodingFailed: return "Couldn't encode the screenshot."
        case .oversizedCapture(let width, let height): return "The screenshot came back too large (\(width)x\(height))."
        }
    }
}

enum TakeoverScreenshotProvider {
    static let jpegCompressionFactor: CGFloat = 0.8

    /// The display under the mouse pointer, or nil if none contains it.
    static func displayIdentifierUnderMouse() -> CGDirectDisplayID? {
        let mouseLocation = NSEvent.mouseLocation
        let screenUnderMouse = NSScreen.screens.first { $0.frame.contains(mouseLocation) }
        return screenUnderMouse.flatMap(displayIdentifier(of:))
    }

    static func displayIdentifier(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static func screen(forDisplayIdentifier displayIdentifier: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { self.displayIdentifier(of: $0) == displayIdentifier }
    }

    /// Height of the display whose AppKit origin is (0, 0): CGEvent and AppKit
    /// global coordinates are both anchored to it.
    static func primaryDisplayHeightInPoints() -> CGFloat {
        let primaryScreen = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.screens.first
        return primaryScreen?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
    }

    static func captureScreenshot(ofDisplay displayIdentifier: CGDirectDisplayID) async throws -> TakeoverScreenshot {
        guard let screen = screen(forDisplayIdentifier: displayIdentifier) else {
            throw TakeoverScreenshotError.displayNotAvailable
        }

        let shareableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = shareableContent.displays.first(where: { $0.displayID == displayIdentifier }) else {
            throw TakeoverScreenshotError.displayNotAvailable
        }

        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        let ownAppWindows = shareableContent.windows.filter { window in
            window.owningApplication?.bundleIdentifier == ownBundleIdentifier
        }
        let contentFilter = SCContentFilter(display: display, excludingWindows: ownAppWindows)

        let displayFrameInAppKitCoordinates = screen.frame
        let targetScreenshotSize = TakeoverScreenshotScaling.screenshotSize(forDisplaySizeInPoints: displayFrameInAppKitCoordinates.size)

        let streamConfiguration = SCStreamConfiguration()
        streamConfiguration.width = targetScreenshotSize.widthInPixels
        streamConfiguration.height = targetScreenshotSize.heightInPixels
        // The model should see where the pointer is.
        streamConfiguration.showsCursor = true

        let capturedImage = try await SCScreenshotManager.captureImage(contentFilter: contentFilter, configuration: streamConfiguration)

        // Map with the size actually delivered, in case it differs slightly.
        let capturedWidth = capturedImage.width
        let capturedHeight = capturedImage.height
        guard TakeoverScreenshotScaling.fitsModelLimits(
            widthInPixels: capturedWidth,
            heightInPixels: capturedHeight,
            limits: .computerToolset20260801
        ) else {
            throw TakeoverScreenshotError.oversizedCapture(width: capturedWidth, height: capturedHeight)
        }

        guard let jpegData = NSBitmapImageRep(cgImage: capturedImage)
            .representation(using: .jpeg, properties: [.compressionFactor: jpegCompressionFactor]) else {
            throw TakeoverScreenshotError.encodingFailed
        }

        return TakeoverScreenshot(
            jpegData: jpegData,
            mediaType: "image/jpeg",
            displayIdentifier: displayIdentifier,
            coordinateMapping: TakeoverCoordinateMapping(
                screenshotWidthInPixels: capturedWidth,
                screenshotHeightInPixels: capturedHeight,
                displayFrameInAppKitCoordinates: displayFrameInAppKitCoordinates,
                primaryDisplayHeightInPoints: primaryDisplayHeightInPoints()
            )
        )
    }
}
