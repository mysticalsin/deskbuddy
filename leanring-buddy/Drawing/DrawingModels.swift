//
//  DrawingModels.swift
//  leanring-buddy
//
//  Plain data types for the on-screen drawing engine: the beats and marks
//  that come out of deskbuddy-draw.js (or out of inline tags), the mapping
//  from screenshot pixels to display coordinates, and clean stroke geometry
//  for tag marks. Pure Foundation/CoreGraphics so the logic tests can compile
//  this file on its own. Marked nonisolated because the app target defaults
//  to MainActor isolation and these values are built off the main thread.
//

import CoreGraphics
import Foundation

/// A point in screenshot pixels (top-left origin). Encoded as `[x, y]` to
/// keep the JSON from the JS engine compact.
nonisolated struct DrawingPoint: Codable, Equatable, Sendable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        x = try container.decode(Double.self)
        y = try container.decode(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(x)
        try container.encode(y)
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

/// A rectangle in screenshot pixels (top-left origin). Encoded as `[x, y, width, height]`.
nonisolated struct DrawingRect: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        x = try container.decode(Double.self)
        y = try container.decode(Double.self)
        width = try container.decode(Double.self)
        height = try container.decode(Double.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(x)
        try container.encode(y)
        try container.encode(width)
        try container.encode(height)
    }
}

nonisolated enum DrawingMarkKind: String, Codable, Equatable, Sendable {
    case arrow
    case circle
    case box
    case underline
    case highlight
    case label
    /// Not drawn: asks the integrator to fly the blue cursor to `anchor`.
    case point
    case check
    case cross
    /// A filled step badge showing `label` (the step number).
    case number
    /// A sticky card showing `label`, with `anchor` as its top-left corner.
    case note
    /// A polaroid-style card at `frame` showing the first image found for `query`, with `label` as its caption.
    case photo
    /// Not drawn: removes every mark revealed before it.
    case clear
}

/// Where a mark's text pill sits relative to `labelPosition`.
nonisolated enum DrawingLabelAlignment: String, Codable, Equatable, Sendable {
    /// The pill's left edge touches the position (pill extends to the right).
    case left
    /// The pill's right edge touches the position (pill extends to the left).
    case right
    case center
    /// The pill sits above the position (its bottom-centre touches it).
    case above
    /// The pill sits below the position (its top-centre touches it).
    case below
}

nonisolated struct DrawingMarkStyle: Codable, Equatable, Sendable {
    /// A named tone ("ink", "marker", "leaf", "red", "sticky", ...) or a "#RRGGBB" hex string.
    var tone: String
    var opacity: Double
    /// Stroke width in display points, so marks look equally heavy on every display.
    var lineWidth: Double
    /// Highlight only: the marker band's height in screenshot pixels (overrides lineWidth).
    var bandHeight: Double?
    /// Note only: how far the sticky card is rotated.
    var tiltDegrees: Double?

    static let defaultInk = DrawingMarkStyle(tone: "ink", opacity: 1, lineWidth: 3.5, bandHeight: nil, tiltDegrees: nil)
}

nonisolated struct DrawingMark: Codable, Equatable, Sendable {
    var kind: DrawingMarkKind
    /// Polylines in screenshot pixels, revealed in order. Already hand-drawn
    /// (jittered) when they come from the JS engine.
    var strokes: [[DrawingPoint]]
    /// The mark's main point: the arrow tip, circle centre, badge centre, note corner or pointing target.
    var anchor: DrawingPoint?
    var frame: DrawingRect?
    var label: String?
    /// Photo only: the image search query. The JS engine sends null for every other mark.
    var query: String?
    var labelPosition: DrawingPoint?
    var labelAlignment: DrawingLabelAlignment?
    var style: DrawingMarkStyle
    /// Zero-based index into the screen captures sent with the turn; nil means the cursor's screen.
    var screenIndex: Int?

    /// Pointers stop making sense once the screen underneath changes; notes do not.
    var isScreenPointingMark: Bool {
        kind != .note && kind != .clear
    }
}

nonisolated struct DrawingBeat: Codable, Equatable, Sendable {
    /// What is spoken while this beat's marks are drawn.
    var text: String
    var marks: [DrawingMark]
}

// MARK: - Coordinate Mapping

/// Maps screenshot pixels (top-left origin) to display points and then to
/// AppKit coordinates (bottom-left origin). Same math as the existing
/// `[POINT]` handling in CompanionManager: clamp into the screenshot, scale
/// to display points, flip the y axis, then offset by the display origin.
nonisolated struct DrawingCoordinateMapper: Equatable, Sendable {
    let screenshotWidthInPixels: CGFloat
    let screenshotHeightInPixels: CGFloat
    /// The display's frame in AppKit global coordinates (NSScreen.frame).
    let displayFrame: CGRect

    init(screenshotWidthInPixels: CGFloat, screenshotHeightInPixels: CGFloat, displayFrame: CGRect) {
        self.screenshotWidthInPixels = max(1, screenshotWidthInPixels)
        self.screenshotHeightInPixels = max(1, screenshotHeightInPixels)
        self.displayFrame = displayFrame
    }

    var displayPointsPerScreenshotPixelHorizontally: CGFloat { displayFrame.width / screenshotWidthInPixels }
    var displayPointsPerScreenshotPixelVertically: CGFloat { displayFrame.height / screenshotHeightInPixels }

    /// A point inside the display, in the display's own AppKit space
    /// (origin at the display's bottom-left corner). This is what a
    /// full-screen panel's non-flipped content view uses.
    func displayLocalAppKitPoint(fromScreenshotPoint screenshotPoint: CGPoint) -> CGPoint {
        let clampedX = max(0, min(screenshotPoint.x, screenshotWidthInPixels))
        let clampedY = max(0, min(screenshotPoint.y, screenshotHeightInPixels))
        let displayLocalX = clampedX * displayPointsPerScreenshotPixelHorizontally
        let displayLocalYFromTop = clampedY * displayPointsPerScreenshotPixelVertically
        return CGPoint(x: displayLocalX, y: displayFrame.height - displayLocalYFromTop)
    }

    /// A point in AppKit global coordinates, ready for the cursor overlay.
    func globalAppKitPoint(fromScreenshotPoint screenshotPoint: CGPoint) -> CGPoint {
        let displayLocalPoint = displayLocalAppKitPoint(fromScreenshotPoint: screenshotPoint)
        return CGPoint(x: displayLocalPoint.x + displayFrame.origin.x, y: displayLocalPoint.y + displayFrame.origin.y)
    }

    /// Converts a vertical screenshot length (like a highlight band) to display points.
    func displayPointsLength(fromScreenshotVerticalLength screenshotLength: CGFloat) -> CGFloat {
        screenshotLength * displayPointsPerScreenshotPixelVertically
    }
}

// MARK: - Clean Geometry For Tag Marks

/// Builds simple, un-jittered stroke paths for marks that come from inline
/// tags (which are parsed in Swift, not by the JS engine).
nonisolated enum DrawingMarkGeometry {
    static func circleStroke(centerX: Double, centerY: Double, radius: Double) -> [DrawingPoint] {
        let segmentCount = 64
        // Start at the top-right and run slightly past a full turn so the
        // reveal reads like a quick pen loop.
        let startAngle = -Double.pi / 4
        let sweepAngle = Double.pi * 2 * 1.04
        return (0...segmentCount).map { segmentIndex in
            let angle = startAngle + sweepAngle * Double(segmentIndex) / Double(segmentCount)
            return DrawingPoint(x: centerX + cos(angle) * radius, y: centerY + sin(angle) * radius)
        }
    }

    static func rectangleStroke(_ rectangle: DrawingRect) -> [DrawingPoint] {
        [
            DrawingPoint(x: rectangle.x, y: rectangle.y),
            DrawingPoint(x: rectangle.x + rectangle.width, y: rectangle.y),
            DrawingPoint(x: rectangle.x + rectangle.width, y: rectangle.y + rectangle.height),
            DrawingPoint(x: rectangle.x, y: rectangle.y + rectangle.height),
            DrawingPoint(x: rectangle.x, y: rectangle.y)
        ]
    }

    /// The shaft, then the two arrowhead wings (each drawn toward the tip).
    static func arrowStrokes(fromX: Double, fromY: Double, toX: Double, toY: Double) -> [[DrawingPoint]] {
        let shaft = [DrawingPoint(x: fromX, y: fromY), DrawingPoint(x: toX, y: toY)]
        let arrowLength = hypot(toX - fromX, toY - fromY)
        guard arrowLength >= 1 else { return [shaft] }

        let shaftDirection = atan2(toY - fromY, toX - fromX)
        let headLength = min(max(arrowLength * 0.2, 9), 20)
        let headSpread = 0.47
        let wings = [-1.0, 1.0].map { side -> [DrawingPoint] in
            let wingAngle = shaftDirection + Double.pi + side * headSpread
            let wingEnd = DrawingPoint(x: toX + cos(wingAngle) * headLength, y: toY + sin(wingAngle) * headLength)
            return [wingEnd, DrawingPoint(x: toX, y: toY)]
        }
        return [shaft] + wings
    }

    /// A highlight is one fat marker swipe along the middle of its area.
    static func highlightBandStroke(_ rectangle: DrawingRect) -> [DrawingPoint] {
        let middleY = rectangle.y + rectangle.height / 2
        return [DrawingPoint(x: rectangle.x, y: middleY), DrawingPoint(x: rectangle.x + rectangle.width, y: middleY)]
    }

    /// Labels for framed marks sit above the frame, or below it near the top edge.
    static func labelPlacement(forFrame frame: DrawingRect) -> (position: DrawingPoint, alignment: DrawingLabelAlignment) {
        if frame.y < 40 {
            return (DrawingPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height + 8), .below)
        }
        return (DrawingPoint(x: frame.x + frame.width / 2, y: frame.y - 8), .above)
    }
}
