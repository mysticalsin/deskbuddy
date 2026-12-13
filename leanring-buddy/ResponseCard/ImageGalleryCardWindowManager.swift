//
//  ImageGalleryCardWindowManager.swift
//  leanring-buddy
//
//  The picture card: when the user asks to see what something looks like, the
//  companion replies with `[IMAGES:query]` and this card shows up to six
//  results in a grid (design: docs/reverse-engineering/VISUALS.md, "Response
//  card" row). A borderless, non-activating panel at window level 25, on every
//  Space, near the top-right of the pointer's screen just under the notch /
//  menu bar. It never takes focus, so keyboard dismissal uses Esc monitors
//  (local + global, like the drawing canvas).
//
//  Dismissed by: Esc, the close button, `dismiss()` (the integrator calls it
//  on the next push-to-talk or chat turn), or 45 seconds after it appears.
//  Clicking a picture opens its full-size address in the default browser.
//

import AppKit
import SwiftUI

/// Borderless non-activating panel that never becomes key, so showing it
/// never steals focus from the app the user is working in.
private final class ImageGalleryCardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class ImageGalleryCardWindowManager {
    /// Level 25 is `NSWindow.Level.statusBar`: under the notch (26) and the consent card (27).
    static let imageCardWindowLevel = NSWindow.Level(rawValue: 25)
    static let automaticDismissDelay: Duration = .seconds(45)
    static let maximumImageCount = 6
    private static let escapeKeyCode: UInt16 = 53
    private static let gapBelowTopInset: CGFloat = 10
    private static let gapFromRightEdge: CGFloat = 16

    /// Called whenever the card goes away for any reason.
    var onDismissed: (() -> Void)?

    private var imageCardPanel: ImageGalleryCardPanel?
    private var automaticDismissTask: Task<Void, Never>?
    private var localEscapeKeyMonitor: Any?
    private var globalEscapeKeyMonitor: Any?

    var isPresented: Bool { imageCardPanel != nil }

    /// Shows `images` (at most six, only those with a usable web address) for
    /// `query`, replacing any card already on screen. Does nothing when no
    /// image is usable.
    func present(query: String, images: [ImageSearchResultItem]) {
        dismiss()
        let displayableImages = Array(
            images.filter { $0.thumbnailURL != nil && $0.fullImageURL != nil }.prefix(Self.maximumImageCount)
        )
        guard !displayableImages.isEmpty else { return }

        let imageCardView = ImageGalleryCardView(
            query: query,
            images: displayableImages,
            onOpenImage: { imageToOpen in
                if let fullImageURL = imageToOpen.fullImageURL {
                    NSWorkspace.shared.open(fullImageURL)
                }
            },
            onClose: { [weak self] in self?.dismiss() }
        )
        let hostingView = NSHostingView(rootView: imageCardView)
        let cardSize = hostingView.fittingSize
        hostingView.frame = NSRect(origin: .zero, size: cardSize)

        let imageCardPanel = ImageGalleryCardPanel(
            contentRect: NSRect(origin: .zero, size: cardSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        imageCardPanel.level = Self.imageCardWindowLevel
        imageCardPanel.isFloatingPanel = true
        imageCardPanel.isOpaque = false
        imageCardPanel.backgroundColor = .clear
        imageCardPanel.hasShadow = true
        imageCardPanel.hidesOnDeactivate = false
        imageCardPanel.isReleasedWhenClosed = false
        imageCardPanel.isExcludedFromWindowsMenu = true
        imageCardPanel.isMovable = false
        imageCardPanel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        imageCardPanel.contentView = hostingView
        imageCardPanel.setFrameOrigin(Self.cardOrigin(forCardSize: cardSize))

        imageCardPanel.alphaValue = 0
        imageCardPanel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { animationContext in
            animationContext.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.1 : 0.2
            imageCardPanel.animator().alphaValue = 1
        }
        self.imageCardPanel = imageCardPanel

        installEscapeKeyMonitors()
        automaticDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.automaticDismissDelay)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        automaticDismissTask?.cancel()
        automaticDismissTask = nil
        removeEscapeKeyMonitors()
        guard let imageCardPanel else { return }
        self.imageCardPanel = nil
        imageCardPanel.orderOut(nil)
        imageCardPanel.close()
        onDismissed?()
    }

    // MARK: - Escape key

    private func installEscapeKeyMonitors() {
        removeEscapeKeyMonitors()
        // Local: one of our own windows is focused. The event is passed on so
        // other Esc handling (closing the menu bar panel) still runs.
        localEscapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == Self.escapeKeyCode {
                self?.dismiss()
            }
            return event
        }
        // Global: another app is focused (needs Accessibility permission, which the app already asks for).
        globalEscapeKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == Self.escapeKeyCode {
                self?.dismiss()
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

    // MARK: - Placement

    /// Top-right of the pointer's screen, just under the notch / menu bar.
    private static func cardOrigin(forCardSize cardSize: CGSize) -> CGPoint {
        let mouseLocation = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { $0.frame.contains(mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return .zero }
        let topInset = max(targetScreen.safeAreaInsets.top, NSStatusBar.system.thickness)
        return CGPoint(
            x: targetScreen.frame.maxX - gapFromRightEdge - cardSize.width,
            y: targetScreen.frame.maxY - topInset - gapBelowTopInset - cardSize.height
        )
    }

    // MARK: - Model Instructions

    /// Appended to the classic system prompt so the model knows when to show pictures.
    static let modelImageInstructions: String = """
    showing pictures:
    when the user asks to see what something looks like (a landmark, an animal, a product, a painting, a person's public work), add [IMAGES:short search query] at the very end of your reply, after your spoken text. a card with pictures appears near the top right of their screen. use at most one per reply, never read the tag aloud, and don't use it for things already on their screen.
    example: "the golden gate bridge is that big orange suspension bridge in san francisco, here are some photos. [IMAGES:golden gate bridge]"
    """
}

// MARK: - Card view

struct ImageGalleryCardView: View {
    let query: String
    let images: [ImageSearchResultItem]
    let onOpenImage: (ImageSearchResultItem) -> Void
    let onClose: () -> Void

    private static let tileSize = CGSize(width: 132, height: 96)
    private static let columnCount = 3

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.fixed(Self.tileSize.width), spacing: DS.Spacing.sm), count: Self.columnCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.sm) {
                Text(query)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                ImageGalleryCloseButton(action: onClose)
            }

            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: DS.Spacing.sm) {
                ForEach(images) { image in
                    ImageGalleryTileView(image: image, tileSize: Self.tileSize, onOpen: { onOpenImage(image) })
                }
            }
        }
        .padding(DS.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(DS.Colors.surface1)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(DS.Colors.borderSubtle, lineWidth: 1)
                )
        )
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pictures of \(query)")
    }
}

/// One picture with its source domain. Lifts and gets a shadow on hover; a
/// click opens the full-size image in the browser.
private struct ImageGalleryTileView: View {
    let image: ImageSearchResultItem
    let tileSize: CGSize
    let onOpen: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 3) {
                AsyncImage(url: image.thumbnailURL) { loadPhase in
                    switch loadPhase {
                    case .success(let loadedImage):
                        loadedImage
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    case .failure:
                        Image(systemName: "photo")
                            .font(.system(size: 18))
                            .foregroundColor(DS.Colors.textTertiary)
                    default:
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: tileSize.width, height: tileSize.height)
                .background(DS.Colors.borderSubtle.opacity(0.4))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Text(image.sourceDomain)
                    .font(.system(size: 10))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)
                    .frame(width: tileSize.width, alignment: .leading)
            }
            .scaleEffect(isHovered ? 1.04 : 1)
            .offset(y: isHovered ? -2 : 0)
            .shadow(color: .black.opacity(isHovered ? 0.35 : 0), radius: isHovered ? 8 : 0, y: isHovered ? 4 : 0)
            .animation(.easeOut(duration: 0.15), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
        .help(image.title.isEmpty ? image.sourceDomain : image.title)
        .accessibilityLabel(image.title.isEmpty ? "Picture from \(image.sourceDomain)" : image.title)
    }
}

private struct ImageGalleryCloseButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(isHovered ? DS.Colors.textPrimary : DS.Colors.textTertiary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(isHovered ? DS.Colors.borderSubtle : Color.clear))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerCursor()
        .accessibilityLabel("Close pictures")
    }
}
