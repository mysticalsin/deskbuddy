//
//  PermissionGuidePlacement.swift
//  leanring-buddy
//
//  Pure (CoreGraphics-only) geometry for the floating permission guide:
//  converts a System Settings window frame from Quartz window-list
//  coordinates (origin top-left of the primary display, y down) to AppKit
//  screen coordinates (origin bottom-left, y up), and picks where the guide
//  sits next to it. Covered by `tools/logic-tests/onboarding`.
//

import CoreGraphics

nonisolated enum PermissionGuidePlacement {
    /// Gap between the System Settings window and the guide.
    static let gapToSettingsWindow: CGFloat = 12
    /// The privacy list with the toggles starts roughly this far below the
    /// top of the Settings window, so the guide lines up with it.
    static let verticalOffsetFromSettingsWindowTop: CGFloat = 90
    /// Margin kept from the screen edges.
    static let screenEdgeMargin: CGFloat = 16

    /// `CGWindowListCopyWindowInfo` bounds are measured from the top-left of
    /// the primary display; AppKit frames from its bottom-left.
    static func appKitFrame(fromQuartzWindowBounds quartzWindowBounds: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: quartzWindowBounds.origin.x,
            y: primaryScreenHeight - quartzWindowBounds.origin.y - quartzWindowBounds.height,
            width: quartzWindowBounds.width,
            height: quartzWindowBounds.height
        )
    }

    /// Prefers the right side of the Settings window (the toggles are on the
    /// right), then the left side, then overlapping its bottom-right corner.
    /// Without a Settings window it falls back to the bottom-right of the
    /// screen. The result is always clamped inside `screenVisibleFrame`.
    static func guidePanelOrigin(
        settingsWindowAppKitFrame: CGRect?,
        guidePanelSize: CGSize,
        screenVisibleFrame: CGRect
    ) -> CGPoint {
        guard let settingsWindowAppKitFrame else {
            return CGPoint(
                x: screenVisibleFrame.maxX - guidePanelSize.width - screenEdgeMargin,
                y: screenVisibleFrame.minY + screenEdgeMargin
            )
        }

        let alignedOriginY = settingsWindowAppKitFrame.maxY - verticalOffsetFromSettingsWindowTop - guidePanelSize.height

        let originXToTheRight = settingsWindowAppKitFrame.maxX + gapToSettingsWindow
        let originXToTheLeft = settingsWindowAppKitFrame.minX - gapToSettingsWindow - guidePanelSize.width

        let proposedOrigin: CGPoint
        if originXToTheRight + guidePanelSize.width <= screenVisibleFrame.maxX - screenEdgeMargin {
            proposedOrigin = CGPoint(x: originXToTheRight, y: alignedOriginY)
        } else if originXToTheLeft >= screenVisibleFrame.minX + screenEdgeMargin {
            proposedOrigin = CGPoint(x: originXToTheLeft, y: alignedOriginY)
        } else {
            // Settings fills the screen: sit over its bottom-right corner,
            // below the list, where the guide hides the least.
            proposedOrigin = CGPoint(
                x: settingsWindowAppKitFrame.maxX - guidePanelSize.width - screenEdgeMargin,
                y: settingsWindowAppKitFrame.minY + screenEdgeMargin
            )
        }

        return clampedOrigin(proposedOrigin, guidePanelSize: guidePanelSize, screenVisibleFrame: screenVisibleFrame)
    }

    static func clampedOrigin(_ proposedOrigin: CGPoint, guidePanelSize: CGSize, screenVisibleFrame: CGRect) -> CGPoint {
        let minimumX = screenVisibleFrame.minX + screenEdgeMargin
        let maximumX = max(minimumX, screenVisibleFrame.maxX - guidePanelSize.width - screenEdgeMargin)
        let minimumY = screenVisibleFrame.minY + screenEdgeMargin
        let maximumY = max(minimumY, screenVisibleFrame.maxY - guidePanelSize.height - screenEdgeMargin)
        return CGPoint(
            x: min(max(proposedOrigin.x, minimumX), maximumX),
            y: min(max(proposedOrigin.y, minimumY), maximumY)
        )
    }
}
