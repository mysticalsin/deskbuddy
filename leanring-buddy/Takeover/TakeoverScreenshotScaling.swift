//
//  TakeoverScreenshotScaling.swift
//  leanring-buddy
//
//  Pure math for the takeover screenshots: what size to capture a display at
//  so the computer-use model accepts it, and how to turn the model's
//  screenshot-pixel coordinates into CGEvent coordinates (and back).
//
//  Limits, from the claude-api skill (vision-coordinates + computer use):
//  models that take `computer_toolset_20260801` accept up to 2576 px on the
//  long edge and 4784 visual tokens (ceil(w/28) * ceil(h/28)); the toolset
//  REJECTS an oversized screenshot instead of resizing it. The computer use
//  docs advise staying at or below 1920x1080, so the capture is fitted into
//  that box first, never upscaled.
//
//  Coordinate spaces:
//  - screenshot px: top-left origin, what the model sees and answers in.
//  - AppKit global: bottom-left origin of the primary display (NSScreen.frame).
//  - CGEvent global: top-left origin of the primary display, y grows down.
//  The screenshot → AppKit step reuses DrawingCoordinateMapper (same math as
//  [POINT]); AppKit → CGEvent is a flip around the primary display's height.
//

import CoreGraphics
import Foundation

nonisolated struct TakeoverScreenshotSizeLimits: Equatable, Sendable {
    var maximumLongEdgeInPixels: Int
    var maximumVisualTokens: Int
    /// Preferred bounding box (landscape orientation; swapped for portrait displays).
    var preferredMaximumWidthInPixels: Int
    var preferredMaximumHeightInPixels: Int

    static let computerToolset20260801 = TakeoverScreenshotSizeLimits(
        maximumLongEdgeInPixels: 2576,
        maximumVisualTokens: 4784,
        preferredMaximumWidthInPixels: 1920,
        preferredMaximumHeightInPixels: 1080
    )
}

nonisolated enum TakeoverScreenshotScaling {
    static let visualTokenTileSizeInPixels = 28

    static func visualTokenCount(widthInPixels: Int, heightInPixels: Int) -> Int {
        let tileSize = visualTokenTileSizeInPixels
        return ((widthInPixels + tileSize - 1) / tileSize) * ((heightInPixels + tileSize - 1) / tileSize)
    }

    static func fitsModelLimits(widthInPixels: Int, heightInPixels: Int, limits: TakeoverScreenshotSizeLimits) -> Bool {
        let tileSize = visualTokenTileSizeInPixels
        let paddedWidth = ((widthInPixels + tileSize - 1) / tileSize) * tileSize
        let paddedHeight = ((heightInPixels + tileSize - 1) / tileSize) * tileSize
        return paddedWidth <= limits.maximumLongEdgeInPixels
            && paddedHeight <= limits.maximumLongEdgeInPixels
            && visualTokenCount(widthInPixels: widthInPixels, heightInPixels: heightInPixels) <= limits.maximumVisualTokens
    }

    /// The pixel size to capture a display at. Starts from the display's size
    /// in points (one screenshot pixel per point on Retina keeps the model's
    /// image small and the mapping simple), fits it into the preferred box,
    /// then shrinks further only if the model's hard limits still need it.
    static func screenshotSize(
        forDisplaySizeInPoints displaySizeInPoints: CGSize,
        limits: TakeoverScreenshotSizeLimits = .computerToolset20260801
    ) -> (widthInPixels: Int, heightInPixels: Int) {
        let displayWidth = max(1, Double(displaySizeInPoints.width))
        let displayHeight = max(1, Double(displaySizeInPoints.height))

        let isPortrait = displayHeight > displayWidth
        let boxWidth = Double(isPortrait ? limits.preferredMaximumHeightInPixels : limits.preferredMaximumWidthInPixels)
        let boxHeight = Double(isPortrait ? limits.preferredMaximumWidthInPixels : limits.preferredMaximumHeightInPixels)
        let preferredBoxScale = min(1.0, boxWidth / displayWidth, boxHeight / displayHeight)

        var candidateWidth = max(1, Int((displayWidth * preferredBoxScale).rounded()))
        var candidateHeight = max(1, Int((displayHeight * preferredBoxScale).rounded()))

        if fitsModelLimits(widthInPixels: candidateWidth, heightInPixels: candidateHeight, limits: limits) {
            return (candidateWidth, candidateHeight)
        }

        // Binary search the largest aspect-preserving width that fits.
        let aspectRatio = displayWidth / displayHeight
        var largestFittingWidth = 1
        var smallestFailingWidth = candidateWidth
        while largestFittingWidth + 1 < smallestFailingWidth {
            let middleWidth = (largestFittingWidth + smallestFailingWidth) / 2
            let middleHeight = max(1, Int((Double(middleWidth) / aspectRatio).rounded()))
            if fitsModelLimits(widthInPixels: middleWidth, heightInPixels: middleHeight, limits: limits) {
                largestFittingWidth = middleWidth
            } else {
                smallestFailingWidth = middleWidth
            }
        }
        candidateWidth = largestFittingWidth
        candidateHeight = max(1, Int((Double(largestFittingWidth) / aspectRatio).rounded()))
        return (candidateWidth, candidateHeight)
    }
}

/// Maps between one display's screenshot pixels and CGEvent global points.
nonisolated struct TakeoverCoordinateMapping: Equatable, Sendable {
    let drawingCoordinateMapper: DrawingCoordinateMapper
    /// Height of the primary display (the one whose AppKit origin is 0,0),
    /// which anchors both global coordinate systems.
    let primaryDisplayHeightInPoints: CGFloat

    init(screenshotWidthInPixels: Int, screenshotHeightInPixels: Int, displayFrameInAppKitCoordinates: CGRect, primaryDisplayHeightInPoints: CGFloat) {
        self.drawingCoordinateMapper = DrawingCoordinateMapper(
            screenshotWidthInPixels: CGFloat(screenshotWidthInPixels),
            screenshotHeightInPixels: CGFloat(screenshotHeightInPixels),
            displayFrame: displayFrameInAppKitCoordinates
        )
        self.primaryDisplayHeightInPoints = primaryDisplayHeightInPoints
    }

    var screenshotWidthInPixels: Int { Int(drawingCoordinateMapper.screenshotWidthInPixels) }
    var screenshotHeightInPixels: Int { Int(drawingCoordinateMapper.screenshotHeightInPixels) }
    var displayFrameInAppKitCoordinates: CGRect { drawingCoordinateMapper.displayFrame }

    /// The display's rectangle in CGEvent global coordinates.
    var displayFrameInCGEventCoordinates: CGRect {
        let appKitFrame = displayFrameInAppKitCoordinates
        return CGRect(
            x: appKitFrame.minX,
            y: primaryDisplayHeightInPoints - appKitFrame.maxY,
            width: appKitFrame.width,
            height: appKitFrame.height
        )
    }

    static func cgEventPoint(fromAppKitGlobalPoint appKitGlobalPoint: CGPoint, primaryDisplayHeightInPoints: CGFloat) -> CGPoint {
        CGPoint(x: appKitGlobalPoint.x, y: primaryDisplayHeightInPoints - appKitGlobalPoint.y)
    }

    /// Where to post a mouse event for a model coordinate. The point is
    /// clamped to the last pixel so a coordinate on the far edge never lands
    /// on the neighbouring display.
    func cgEventPoint(fromScreenshotPoint screenshotPoint: CGPoint) -> CGPoint {
        let lastPixelX = CGFloat(screenshotWidthInPixels - 1)
        let lastPixelY = CGFloat(screenshotHeightInPixels - 1)
        let clampedScreenshotPoint = CGPoint(
            x: max(0, min(screenshotPoint.x, lastPixelX)),
            y: max(0, min(screenshotPoint.y, lastPixelY))
        )
        let appKitGlobalPoint = drawingCoordinateMapper.globalAppKitPoint(fromScreenshotPoint: clampedScreenshotPoint)
        return Self.cgEventPoint(fromAppKitGlobalPoint: appKitGlobalPoint, primaryDisplayHeightInPoints: primaryDisplayHeightInPoints)
    }

    /// The inverse, for `cursor_position`. Nil when the point is off this display.
    func screenshotPoint(fromCGEventPoint cgEventPoint: CGPoint) -> CGPoint? {
        let cgDisplayFrame = displayFrameInCGEventCoordinates
        guard cgDisplayFrame.insetBy(dx: -0.5, dy: -0.5).contains(cgEventPoint) else { return nil }
        let screenshotX = (cgEventPoint.x - cgDisplayFrame.minX) / drawingCoordinateMapper.displayPointsPerScreenshotPixelHorizontally
        let screenshotY = (cgEventPoint.y - cgDisplayFrame.minY) / drawingCoordinateMapper.displayPointsPerScreenshotPixelVertically
        return CGPoint(
            x: max(0, min(screenshotX, CGFloat(screenshotWidthInPixels - 1))),
            y: max(0, min(screenshotY, CGFloat(screenshotHeightInPixels - 1)))
        )
    }
}
