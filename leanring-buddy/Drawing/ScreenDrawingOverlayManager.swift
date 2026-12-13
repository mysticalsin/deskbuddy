//
//  ScreenDrawingOverlayManager.swift
//  leanring-buddy
//
//  Paints drawing marks on the user's screen. One borderless, click-through,
//  non-activating canvas panel per display sits at window level 999, just
//  under the blue cursor overlay (screenSaver, 1000), and joins every Space.
//  Marks are Core Animation layers: strokes are CAShapeLayers revealed by
//  animating strokeEnd with a pen-like ease, and text uses a handwriting
//  system font (Chalkboard SE, falling back to Marker Felt).
//
//  Also owns the ways a drawing is cleared: clearAll(), Esc (local + global
//  key monitors), screen-content changes reported by the integrator, and a
//  small floating "Clear" button shown while marks are visible.
//
//  Timing (when each mark starts) is decided by DrawingSpeechPacer and passed
//  in by ScreenDrawingController as absolute CACurrentMediaTime() values.
//

import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class ScreenDrawingOverlayManager {

    /// Esc or the Clear button. The manager has already cleared itself.
    var onUserClearedDrawing: (() -> Void)?
    var onVisibleMarksChanged: ((Bool) -> Void)?

    private(set) var hasVisibleMarks = false {
        didSet {
            guard hasVisibleMarks != oldValue else { return }
            onVisibleMarksChanged?(hasVisibleMarks)
            updateClearControlsForVisibility()
        }
    }

    private struct RenderedMarkGroup {
        let containerLayer: CALayer
        let markKind: DrawingMarkKind
        let revealStartHostTime: CFTimeInterval
    }

    private var canvasPanelsByDisplayKey: [String: ScreenDrawingCanvasPanel] = [:]
    private var renderedMarkGroups: [RenderedMarkGroup] = []
    /// Image lookups still running for photo cards, keyed by the card's container layer.
    private var photoLoadTasksByContainerLayer: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// The display the Clear button is shown on (the first one drawn on).
    private var clearButtonDisplayFrame: CGRect?
    private var clearButtonPanel: ScreenDrawingClearButtonPanel?
    private var localEscapeKeyMonitor: Any?
    private var globalEscapeKeyMonitor: Any?

    private static let escapeKeyCode: UInt16 = 53
    private static let drawingWindowLevel = NSWindow.Level(rawValue: 999)
    /// Pen-like reveal: a quick start that eases into the end of the stroke.
    private static let penRevealTimingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.05, 0.25, 1.0)
    private static let popInDuration: CFTimeInterval = 0.22

    // MARK: - Adding Marks

    /// Adds one mark whose reveal starts at `revealStartHostTime` (a
    /// CACurrentMediaTime() value) and lasts `revealDuration` seconds.
    /// `.point` and `.clear` marks draw nothing; the controller handles them.
    func addMark(
        _ mark: DrawingMark,
        coordinateMapper: DrawingCoordinateMapper,
        revealStartHostTime: CFTimeInterval,
        revealDuration: TimeInterval
    ) {
        guard mark.kind != .point && mark.kind != .clear else { return }

        let canvasPanel = canvasPanel(forDisplayFrame: coordinateMapper.displayFrame)
        let rootLayer = canvasPanel.canvasRootLayer
        let containerLayer = CALayer()
        containerLayer.frame = rootLayer.bounds
        rootLayer.addSublayer(containerLayer)

        let renderContext = MarkRenderContext(
            containerLayer: containerLayer,
            coordinateMapper: coordinateMapper,
            canvasBounds: rootLayer.bounds,
            contentsScale: canvasPanel.screenBackingScaleFactor,
            revealBeginTime: containerLayer.convertTime(revealStartHostTime, from: nil),
            revealDuration: max(0.05, revealDuration)
        )

        switch mark.kind {
        case .arrow, .circle, .box, .underline, .highlight, .check, .cross:
            addStrokeLayers(for: mark, renderContext: renderContext)
            if mark.label != nil {
                // The words land as the pen finishes the shape.
                addLabelPill(for: mark, renderContext: renderContext, appearAfterFractionOfReveal: 0.75)
            }
        case .label:
            addLabelPill(for: mark, renderContext: renderContext, appearAfterFractionOfReveal: 0)
        case .number:
            addNumberBadge(for: mark, renderContext: renderContext)
        case .note:
            addStickyNoteCard(for: mark, renderContext: renderContext)
        case .photo:
            addPhotoCard(for: mark, renderContext: renderContext, containerLayer: containerLayer)
        case .point, .clear:
            break
        }

        canvasPanel.orderFrontRegardless()
        if clearButtonDisplayFrame == nil {
            clearButtonDisplayFrame = coordinateMapper.displayFrame
        }
        renderedMarkGroups.append(RenderedMarkGroup(containerLayer: containerLayer, markKind: mark.kind, revealStartHostTime: revealStartHostTime))
        hasVisibleMarks = true
    }

    // MARK: - Clearing

    func clearAll() {
        for renderedMarkGroup in renderedMarkGroups {
            renderedMarkGroup.containerLayer.removeFromSuperlayer()
        }
        renderedMarkGroups.removeAll()
        photoLoadTasksByContainerLayer.values.forEach { $0.cancel() }
        photoLoadTasksByContainerLayer.removeAll()
        for canvasPanel in canvasPanelsByDisplayKey.values {
            canvasPanel.orderOut(nil)
        }
        clearButtonDisplayFrame = nil
        hasVisibleMarks = false
    }

    /// A clear() in the program: erases every mark that started before it.
    func removeMarks(revealedBefore hostTime: CFTimeInterval) {
        removeMarkGroups { $0.revealStartHostTime < hostTime }
    }

    /// The screen under the drawing changed (window moved, app switched, ...).
    /// Pointers no longer match what they pointed at, so only sticky notes stay.
    func handleScreenContentChanged() {
        removeMarkGroups { $0.markKind != .note }
    }

    private func removeMarkGroups(where shouldRemove: (RenderedMarkGroup) -> Bool) {
        var keptMarkGroups: [RenderedMarkGroup] = []
        for renderedMarkGroup in renderedMarkGroups {
            if shouldRemove(renderedMarkGroup) {
                renderedMarkGroup.containerLayer.removeFromSuperlayer()
                photoLoadTasksByContainerLayer.removeValue(forKey: ObjectIdentifier(renderedMarkGroup.containerLayer))?.cancel()
            } else {
                keptMarkGroups.append(renderedMarkGroup)
            }
        }
        renderedMarkGroups = keptMarkGroups
        if renderedMarkGroups.isEmpty {
            clearAll()
        }
    }

    private func handleUserRequestedClear() {
        guard hasVisibleMarks else { return }
        clearAll()
        onUserClearedDrawing?()
    }

    // MARK: - Canvas Panels

    private func canvasPanel(forDisplayFrame displayFrame: CGRect) -> ScreenDrawingCanvasPanel {
        let displayKey = NSStringFromRect(displayFrame)
        if let existingCanvasPanel = canvasPanelsByDisplayKey[displayKey] {
            return existingCanvasPanel
        }
        let canvasPanel = ScreenDrawingCanvasPanel(displayFrame: displayFrame, windowLevel: Self.drawingWindowLevel)
        canvasPanelsByDisplayKey[displayKey] = canvasPanel
        return canvasPanel
    }

    // MARK: - Clear Button And Esc

    private func updateClearControlsForVisibility() {
        if hasVisibleMarks {
            showClearButton()
            installEscapeKeyMonitors()
        } else {
            clearButtonPanel?.orderOut(nil)
            removeEscapeKeyMonitors()
        }
    }

    private func showClearButton() {
        let clearButtonPanel = self.clearButtonPanel ?? makeClearButtonPanel()
        self.clearButtonPanel = clearButtonPanel

        // Bottom centre of the display being drawn on, above the Dock.
        let displayFrame = clearButtonDisplayFrame ?? NSScreen.main?.frame ?? .zero
        let matchingScreen = NSScreen.screens.first { $0.frame == displayFrame }
        let visibleFrame = matchingScreen?.visibleFrame ?? displayFrame
        let panelSize = clearButtonPanel.frame.size
        clearButtonPanel.setFrameOrigin(CGPoint(
            x: visibleFrame.midX - panelSize.width / 2,
            y: visibleFrame.minY + 28
        ))
        clearButtonPanel.orderFrontRegardless()
    }

    private func makeClearButtonPanel() -> ScreenDrawingClearButtonPanel {
        let clearButtonView = ScreenDrawingClearButtonView(onClear: { [weak self] in
            self?.handleUserRequestedClear()
        })
        let hostingView = NSHostingView(rootView: clearButtonView)
        let fittingSize = hostingView.fittingSize
        hostingView.frame = NSRect(origin: .zero, size: fittingSize)
        let panel = ScreenDrawingClearButtonPanel(contentSize: fittingSize, windowLevel: Self.drawingWindowLevel)
        panel.contentView = hostingView
        return panel
    }

    private func installEscapeKeyMonitors() {
        if localEscapeKeyMonitor == nil {
            // Local: our own panels are focused. The event is passed on so
            // other Esc handling (like closing the menu bar panel) still runs.
            localEscapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == Self.escapeKeyCode {
                    self?.handleUserRequestedClear()
                }
                return event
            }
        }
        if globalEscapeKeyMonitor == nil {
            // Global: any other app is focused (needs Accessibility permission,
            // which the app already asks for).
            globalEscapeKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == Self.escapeKeyCode {
                    self?.handleUserRequestedClear()
                }
            }
        }
    }

    private func removeEscapeKeyMonitors() {
        if let localEscapeKeyMonitor {
            NSEvent.removeMonitor(localEscapeKeyMonitor)
            self.localEscapeKeyMonitor = nil
        }
        if let globalEscapeKeyMonitor {
            NSEvent.removeMonitor(globalEscapeKeyMonitor)
            self.globalEscapeKeyMonitor = nil
        }
    }

    // MARK: - Rendering

    private struct MarkRenderContext {
        let containerLayer: CALayer
        let coordinateMapper: DrawingCoordinateMapper
        let canvasBounds: CGRect
        let contentsScale: CGFloat
        /// In the container layer's time space.
        let revealBeginTime: CFTimeInterval
        let revealDuration: CFTimeInterval

        func canvasPoint(_ screenshotPoint: DrawingPoint) -> CGPoint {
            coordinateMapper.displayLocalAppKitPoint(fromScreenshotPoint: screenshotPoint.cgPoint)
        }
    }

    private func addStrokeLayers(for mark: DrawingMark, renderContext: MarkRenderContext) {
        let strokeColor = ScreenDrawingInk.color(forTone: mark.style.tone).withAlphaComponent(CGFloat(mark.style.opacity))
        let isHighlighterBand = mark.kind == .highlight
        let lineWidth: CGFloat
        if isHighlighterBand, let bandHeight = mark.style.bandHeight {
            lineWidth = renderContext.coordinateMapper.displayPointsLength(fromScreenshotVerticalLength: CGFloat(bandHeight))
        } else {
            lineWidth = CGFloat(mark.style.lineWidth)
        }

        let canvasStrokes = mark.strokes
            .map { stroke in stroke.map(renderContext.canvasPoint) }
            .filter { $0.count >= 2 }
        let strokeLengths = canvasStrokes.map(Self.polylineLength)
        let totalStrokeLength = max(strokeLengths.reduce(0, +), 1)

        // Strokes are drawn one after another, each taking a share of the
        // reveal time proportional to its length, like a single pen.
        var strokeBeginTime = renderContext.revealBeginTime
        for (strokeIndex, canvasStroke) in canvasStrokes.enumerated() {
            let strokeDuration = renderContext.revealDuration * CFTimeInterval(strokeLengths[strokeIndex] / totalStrokeLength)

            let strokePath = CGMutablePath()
            strokePath.addLines(between: canvasStroke)

            let shapeLayer = CAShapeLayer()
            shapeLayer.frame = renderContext.canvasBounds
            shapeLayer.path = strokePath
            shapeLayer.fillColor = nil
            shapeLayer.strokeColor = strokeColor.cgColor
            shapeLayer.lineWidth = lineWidth
            shapeLayer.lineCap = isHighlighterBand ? .butt : .round
            shapeLayer.lineJoin = .round
            shapeLayer.contentsScale = renderContext.contentsScale
            if !isHighlighterBand {
                // A soft glow in the ink colour keeps thin strokes readable on busy screens.
                shapeLayer.shadowColor = strokeColor.cgColor
                shapeLayer.shadowOpacity = 0.45
                shapeLayer.shadowRadius = 3
                shapeLayer.shadowOffset = .zero
            }

            let strokeRevealAnimation = CABasicAnimation(keyPath: "strokeEnd")
            strokeRevealAnimation.fromValue = 0
            strokeRevealAnimation.toValue = 1
            strokeRevealAnimation.beginTime = strokeBeginTime
            strokeRevealAnimation.duration = max(0.04, strokeDuration)
            strokeRevealAnimation.timingFunction = Self.penRevealTimingFunction
            // Hold strokeEnd at 0 until this stroke's turn comes.
            strokeRevealAnimation.fillMode = .backwards
            shapeLayer.strokeEnd = 1
            shapeLayer.add(strokeRevealAnimation, forKey: "penReveal")

            renderContext.containerLayer.addSublayer(shapeLayer)
            strokeBeginTime += strokeDuration
        }
    }

    private func addLabelPill(for mark: DrawingMark, renderContext: MarkRenderContext, appearAfterFractionOfReveal: Double) {
        guard let labelText = mark.label, let labelPosition = mark.labelPosition ?? mark.anchor else { return }

        let font = ScreenDrawingInk.handwritingFont(size: 16, isBold: true)
        let (textLayer, textSize) = makeTextLayer(text: labelText, font: font, textColor: .white, maximumWidth: 320, contentsScale: renderContext.contentsScale)
        let horizontalPadding: CGFloat = 10
        let verticalPadding: CGFloat = 3
        let pillSize = CGSize(width: textSize.width + horizontalPadding * 2, height: textSize.height + verticalPadding * 2)

        let anchorPoint = renderContext.canvasPoint(labelPosition)
        var pillOrigin: CGPoint
        switch mark.labelAlignment ?? .center {
        case .left:
            pillOrigin = CGPoint(x: anchorPoint.x, y: anchorPoint.y - pillSize.height / 2)
        case .right:
            pillOrigin = CGPoint(x: anchorPoint.x - pillSize.width, y: anchorPoint.y - pillSize.height / 2)
        case .center:
            pillOrigin = CGPoint(x: anchorPoint.x - pillSize.width / 2, y: anchorPoint.y - pillSize.height / 2)
        case .above:
            // AppKit y grows upward, so "above" means a larger y.
            pillOrigin = CGPoint(x: anchorPoint.x - pillSize.width / 2, y: anchorPoint.y)
        case .below:
            pillOrigin = CGPoint(x: anchorPoint.x - pillSize.width / 2, y: anchorPoint.y - pillSize.height)
        }
        let pillFrame = Self.frameKeptInside(renderContext.canvasBounds, frame: CGRect(origin: pillOrigin, size: pillSize))

        let pillLayer = CALayer()
        pillLayer.frame = pillFrame
        pillLayer.backgroundColor = ScreenDrawingInk.labelPillColor(forTone: mark.style.tone).cgColor
        pillLayer.cornerRadius = pillSize.height / 2
        pillLayer.shadowColor = NSColor.black.cgColor
        pillLayer.shadowOpacity = 0.25
        pillLayer.shadowRadius = 4
        pillLayer.shadowOffset = CGSize(width: 0, height: -1)
        textLayer.frame = CGRect(x: horizontalPadding, y: verticalPadding, width: textSize.width, height: textSize.height)
        pillLayer.addSublayer(textLayer)

        let appearTime = renderContext.revealBeginTime + renderContext.revealDuration * appearAfterFractionOfReveal
        addPopInAnimation(to: pillLayer, beginTime: appearTime)
        renderContext.containerLayer.addSublayer(pillLayer)
    }

    private func addNumberBadge(for mark: DrawingMark, renderContext: MarkRenderContext) {
        guard let anchor = mark.anchor else { return }
        let badgeDiameter: CGFloat = 28
        let centre = renderContext.canvasPoint(anchor)
        let badgeFrame = Self.frameKeptInside(
            renderContext.canvasBounds,
            frame: CGRect(x: centre.x - badgeDiameter / 2, y: centre.y - badgeDiameter / 2, width: badgeDiameter, height: badgeDiameter)
        )

        let badgeLayer = CALayer()
        badgeLayer.frame = badgeFrame
        badgeLayer.backgroundColor = ScreenDrawingInk.color(forTone: mark.style.tone).cgColor
        badgeLayer.cornerRadius = badgeDiameter / 2
        badgeLayer.borderColor = NSColor.white.cgColor
        badgeLayer.borderWidth = 2
        badgeLayer.shadowColor = NSColor.black.cgColor
        badgeLayer.shadowOpacity = 0.3
        badgeLayer.shadowRadius = 3
        badgeLayer.shadowOffset = CGSize(width: 0, height: -1)

        let font = ScreenDrawingInk.handwritingFont(size: 15, isBold: true)
        let (textLayer, textSize) = makeTextLayer(text: mark.label ?? "", font: font, textColor: .white, maximumWidth: badgeDiameter, contentsScale: renderContext.contentsScale)
        textLayer.alignmentMode = .center
        textLayer.frame = CGRect(x: 0, y: (badgeDiameter - textSize.height) / 2, width: badgeDiameter, height: textSize.height)
        badgeLayer.addSublayer(textLayer)

        addPopInAnimation(to: badgeLayer, beginTime: renderContext.revealBeginTime)
        renderContext.containerLayer.addSublayer(badgeLayer)
    }

    private func addStickyNoteCard(for mark: DrawingMark, renderContext: MarkRenderContext) {
        guard let noteText = mark.label, let anchor = mark.anchor else { return }

        let font = ScreenDrawingInk.handwritingFont(size: 15, isBold: false)
        let (textLayer, textSize) = makeTextLayer(text: noteText, font: font, textColor: NSColor(white: 0.12, alpha: 1), maximumWidth: 220, contentsScale: renderContext.contentsScale)
        let cardPadding: CGFloat = 12
        let cardSize = CGSize(width: textSize.width + cardPadding * 2, height: textSize.height + cardPadding * 2)

        // The anchor is the card's top-left corner in screenshot space; in
        // AppKit space the frame origin is the bottom-left, hence the minus.
        let topLeft = renderContext.canvasPoint(anchor)
        let cardFrame = Self.frameKeptInside(
            renderContext.canvasBounds,
            frame: CGRect(x: topLeft.x, y: topLeft.y - cardSize.height, width: cardSize.width, height: cardSize.height)
        )

        // The wrapper pops in; the card inside carries the tilt, so the two
        // transforms never fight.
        let wrapperLayer = CALayer()
        wrapperLayer.frame = cardFrame

        let cardLayer = CALayer()
        cardLayer.frame = CGRect(origin: .zero, size: cardSize)
        cardLayer.backgroundColor = ScreenDrawingInk.color(forTone: mark.style.tone).cgColor
        cardLayer.cornerRadius = 4
        cardLayer.shadowColor = NSColor.black.cgColor
        cardLayer.shadowOpacity = 0.3
        cardLayer.shadowRadius = 6
        cardLayer.shadowOffset = CGSize(width: 0, height: -3)
        let tiltRadians = CGFloat(mark.style.tiltDegrees ?? 0) * .pi / 180
        cardLayer.transform = CATransform3DMakeRotation(-tiltRadians, 0, 0, 1)

        textLayer.frame = CGRect(x: cardPadding, y: cardPadding, width: textSize.width, height: textSize.height)
        cardLayer.addSublayer(textLayer)
        wrapperLayer.addSublayer(cardLayer)

        addPopInAnimation(to: wrapperLayer, beginTime: renderContext.revealBeginTime)
        renderContext.containerLayer.addSublayer(wrapperLayer)
    }

    /// A polaroid: white frame, slight tilt, caption in the bottom margin. The
    /// picture is the first image search result for `mark.query`, fetched
    /// through the worker; a grey placeholder shows until it arrives (and stays
    /// if nothing is found). `mark.frame` is the picture area in screenshot space.
    private func addPhotoCard(for mark: DrawingMark, renderContext: MarkRenderContext, containerLayer: CALayer) {
        guard let photoFrame = mark.frame, let searchQuery = mark.query else { return }

        let photoTopLeft = renderContext.canvasPoint(DrawingPoint(x: photoFrame.x, y: photoFrame.y))
        let photoBottomRight = renderContext.canvasPoint(DrawingPoint(x: photoFrame.x + photoFrame.width, y: photoFrame.y + photoFrame.height))
        let pictureSize = CGSize(width: abs(photoBottomRight.x - photoTopLeft.x), height: abs(photoTopLeft.y - photoBottomRight.y))

        let polaroidBorder: CGFloat = 8
        let captionText = mark.label
        var captionTextLayer: CATextLayer?
        var captionHeight: CGFloat = 0
        if let captionText {
            let captionFont = ScreenDrawingInk.handwritingFont(size: 14, isBold: false)
            let (textLayer, textSize) = makeTextLayer(text: captionText, font: captionFont, textColor: NSColor(white: 0.15, alpha: 1), maximumWidth: pictureSize.width, contentsScale: renderContext.contentsScale)
            textLayer.alignmentMode = .center
            captionTextLayer = textLayer
            captionHeight = textSize.height
        }
        // A polaroid always has a wider bottom margin, with or without a caption.
        let bottomMargin = max(polaroidBorder * 2, captionHeight + polaroidBorder * 2)
        let cardSize = CGSize(width: pictureSize.width + polaroidBorder * 2, height: pictureSize.height + polaroidBorder + bottomMargin)

        // The frame's top-left in screenshot space is the picture's top-left,
        // which sits one border inside the card.
        let cardFrame = Self.frameKeptInside(
            renderContext.canvasBounds,
            frame: CGRect(x: photoTopLeft.x - polaroidBorder, y: photoTopLeft.y + polaroidBorder - cardSize.height, width: cardSize.width, height: cardSize.height)
        )

        // The wrapper pops in; the card inside carries the tilt, so the two
        // transforms never fight.
        let wrapperLayer = CALayer()
        wrapperLayer.frame = cardFrame

        let cardLayer = CALayer()
        cardLayer.frame = CGRect(origin: .zero, size: cardSize)
        cardLayer.backgroundColor = NSColor.white.cgColor
        cardLayer.cornerRadius = 3
        cardLayer.shadowColor = NSColor.black.cgColor
        cardLayer.shadowOpacity = 0.35
        cardLayer.shadowRadius = 8
        cardLayer.shadowOffset = CGSize(width: 0, height: -4)
        let tiltRadians = CGFloat(mark.style.tiltDegrees ?? 0) * .pi / 180
        cardLayer.transform = CATransform3DMakeRotation(-tiltRadians, 0, 0, 1)

        let pictureLayer = CALayer()
        pictureLayer.frame = CGRect(x: polaroidBorder, y: bottomMargin, width: pictureSize.width, height: pictureSize.height)
        pictureLayer.backgroundColor = NSColor(white: 0.82, alpha: 1).cgColor
        pictureLayer.contentsGravity = .resizeAspectFill
        pictureLayer.masksToBounds = true
        pictureLayer.contentsScale = renderContext.contentsScale
        cardLayer.addSublayer(pictureLayer)

        if let captionTextLayer {
            captionTextLayer.frame = CGRect(x: polaroidBorder, y: (bottomMargin - captionHeight) / 2, width: pictureSize.width, height: captionHeight)
            cardLayer.addSublayer(captionTextLayer)
        }
        wrapperLayer.addSublayer(cardLayer)

        addPopInAnimation(to: wrapperLayer, beginTime: renderContext.revealBeginTime)
        renderContext.containerLayer.addSublayer(wrapperLayer)

        let photoLoadTask = Task { @MainActor [weak pictureLayer] in
            guard let firstImage = try? await ImageSearchClient.shared.searchImages(query: searchQuery, count: 1).first,
                  let imageURL = firstImage.thumbnailURL ?? firstImage.fullImageURL,
                  let (imageData, _) = try? await URLSession.shared.data(from: imageURL),
                  !Task.isCancelled,
                  let loadedImage = NSImage(data: imageData),
                  let loadedCGImage = loadedImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return
            }
            // The card may have been cleared while the image was loading.
            guard let pictureLayer, pictureLayer.superlayer != nil else { return }
            pictureLayer.contents = loadedCGImage
        }
        photoLoadTasksByContainerLayer[ObjectIdentifier(containerLayer)] = photoLoadTask
    }

    private func makeTextLayer(text: String, font: NSFont, textColor: NSColor, maximumWidth: CGFloat, contentsScale: CGFloat) -> (CATextLayer, CGSize) {
        let attributedText = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        let measuredBounds = attributedText.boundingRect(
            with: CGSize(width: maximumWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textSize = CGSize(width: ceil(min(measuredBounds.width, maximumWidth)), height: ceil(measuredBounds.height))

        let textLayer = CATextLayer()
        textLayer.string = attributedText
        textLayer.isWrapped = true
        textLayer.contentsScale = contentsScale
        textLayer.alignmentMode = .left
        return (textLayer, textSize)
    }

    private func addPopInAnimation(to layer: CALayer, beginTime: CFTimeInterval) {
        let fadeInAnimation = CABasicAnimation(keyPath: "opacity")
        fadeInAnimation.fromValue = 0
        fadeInAnimation.toValue = 1

        let growInAnimation = CABasicAnimation(keyPath: "transform.scale")
        growInAnimation.fromValue = 0.8
        growInAnimation.toValue = 1

        let popInAnimation = CAAnimationGroup()
        popInAnimation.animations = [fadeInAnimation, growInAnimation]
        popInAnimation.beginTime = beginTime
        popInAnimation.duration = Self.popInDuration
        popInAnimation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // Invisible until its moment arrives.
        popInAnimation.fillMode = .backwards
        layer.add(popInAnimation, forKey: "popIn")
    }

    private static func polylineLength(_ points: [CGPoint]) -> CGFloat {
        zip(points, points.dropFirst()).reduce(0) { totalLength, segment in
            totalLength + hypot(segment.1.x - segment.0.x, segment.1.y - segment.0.y)
        }
    }

    /// Slides a frame back inside the canvas (with a small margin) so labels
    /// and cards near a screen edge are never cut off.
    private static func frameKeptInside(_ bounds: CGRect, frame: CGRect) -> CGRect {
        let margin: CGFloat = 6
        var keptFrame = frame
        keptFrame.origin.x = min(max(frame.origin.x, bounds.minX + margin), bounds.maxX - margin - frame.width)
        keptFrame.origin.y = min(max(frame.origin.y, bounds.minY + margin), bounds.maxY - margin - frame.height)
        return keptFrame
    }
}

// MARK: - Ink Palette And Fonts

@MainActor
enum ScreenDrawingInk {
    /// Named tones the drawing language uses, plus "#RRGGBB".
    static func color(forTone tone: String) -> NSColor {
        switch tone.lowercased() {
        case "ink", "blue":
            return NSColor(DS.Colors.overlayCursorBlue)
        case "marker", "yellow":
            return NSColor(red: 1.0, green: 0.85, blue: 0.2, alpha: 1)
        case "leaf", "green":
            return NSColor(DS.Colors.success)
        case "red":
            return NSColor(DS.Colors.destructive)
        case "sticky":
            return NSColor(red: 1.0, green: 0.9, blue: 0.55, alpha: 1)
        case "white":
            return .white
        default:
            return color(fromHexString: tone) ?? NSColor(DS.Colors.overlayCursorBlue)
        }
    }

    /// Label pills sit on a solid tone; pale tones (highlighter, sticky) use the ink instead.
    static func labelPillColor(forTone tone: String) -> NSColor {
        switch tone.lowercased() {
        case "marker", "yellow", "sticky", "white":
            return color(forTone: "ink")
        default:
            return color(forTone: tone)
        }
    }

    /// Handwriting look from fonts that ship with macOS (no bundled fonts).
    static func handwritingFont(size: CGFloat, isBold: Bool) -> NSFont {
        let preferredFontNames = isBold
            ? ["ChalkboardSE-Bold", "MarkerFelt-Wide"]
            : ["ChalkboardSE-Regular", "MarkerFelt-Thin"]
        for fontName in preferredFontNames {
            if let font = NSFont(name: fontName, size: size) {
                return font
            }
        }
        return NSFont.systemFont(ofSize: size, weight: isBold ? .semibold : .regular)
    }

    private static func color(fromHexString hexString: String) -> NSColor? {
        var hexDigits = hexString.trimmingCharacters(in: .whitespaces)
        guard hexDigits.hasPrefix("#") else { return nil }
        hexDigits.removeFirst()
        guard hexDigits.count == 6, let rgbValue = UInt32(hexDigits, radix: 16) else { return nil }
        return NSColor(
            red: CGFloat((rgbValue >> 16) & 0xFF) / 255,
            green: CGFloat((rgbValue >> 8) & 0xFF) / 255,
            blue: CGFloat(rgbValue & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Panels

/// Full-screen, transparent, click-through canvas for one display.
final class ScreenDrawingCanvasPanel: NSPanel {
    let screenBackingScaleFactor: CGFloat

    init(displayFrame: CGRect, windowLevel: NSWindow.Level) {
        screenBackingScaleFactor = NSScreen.screens.first { $0.frame == displayFrame }?.backingScaleFactor ?? 2
        super.init(
            contentRect: displayFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = windowLevel
        // Clicks go straight through to the apps underneath; the Clear button
        // lives in its own panel so it can still be clicked.
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false

        // A plain (non-flipped) layer-backed view: its coordinates are the
        // display's AppKit space, matching DrawingCoordinateMapper.
        let canvasView = NSView(frame: NSRect(origin: .zero, size: displayFrame.size))
        canvasView.wantsLayer = true
        contentView = canvasView
        setFrame(displayFrame, display: false)
    }

    var canvasRootLayer: CALayer {
        guard let canvasView = contentView else { return CALayer() }
        if canvasView.layer == nil {
            canvasView.wantsLayer = true
        }
        return canvasView.layer ?? CALayer()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The small floating panel that holds the Clear button. Clickable, but it
/// never takes focus from the user's app.
final class ScreenDrawingClearButtonPanel: NSPanel {
    init(contentSize: CGSize, windowLevel: NSWindow.Level) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = windowLevel
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct ScreenDrawingClearButtonView: View {
    let onClear: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onClear) {
            HStack(spacing: 6) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                Text("Clear")
                    .font(.system(size: 13, weight: .semibold))
                Text("esc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DS.Colors.textTertiary)
            }
            .foregroundColor(DS.Colors.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(isHovered ? DS.Colors.surface4 : DS.Colors.surface2)
            )
            .overlay(
                Capsule()
                    .stroke(isHovered ? DS.Colors.borderStrong : DS.Colors.borderSubtle, lineWidth: 1)
            )
            .scaleEffect(isHovered ? 1.03 : 1)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovering in
            isHovered = isHovering
        }
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
        // Room for the hover scale so the capsule edge is never clipped.
        .padding(4)
    }
}
