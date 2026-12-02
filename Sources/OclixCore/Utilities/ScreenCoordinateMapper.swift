import Foundation

public struct Rect2D: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    public func intersection(_ other: Rect2D) -> Rect2D {
        let left = max(minX, other.minX)
        let right = min(maxX, other.maxX)
        let bottom = max(minY, other.minY)
        let top = min(maxY, other.maxY)
        guard right > left, top > bottom else {
            return Rect2D(x: 0, y: 0, width: 0, height: 0)
        }
        return Rect2D(x: left, y: bottom, width: right - left, height: top - bottom)
    }
}

public struct Point2D: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Pure geometric helper for multi-display mixed-DPI coordinate mapping between AppKit (bottom-left)
/// and Quartz/CoreGraphics/ScreenCaptureKit (top-left) coordinate systems.
public enum ScreenCoordinateMapper {
    /// Converts a selection rect inside a display's AppKit frame into display-local pixel coordinates
    /// (top-left origin, scaled by backingScaleFactor) suitable for cropping a display capture CGImage.
    /// First computes the exact geometric intersection with `displayFrameInAppKit` so cross-edge selections
    /// never over-estimate width or height.
    public static func appKitSelectionToDisplayPixels(
        selectionInAppKit: Rect2D,
        displayFrameInAppKit: Rect2D,
        backingScaleFactor: Double
    ) -> Rect2D {
        let clipped = selectionInAppKit.intersection(displayFrameInAppKit)
        guard clipped.width > 0, clipped.height > 0 else {
            return Rect2D(x: 0, y: 0, width: 0, height: 0)
        }

        let localX = clipped.x - displayFrameInAppKit.x
        let localBottomY = clipped.y - displayFrameInAppKit.y
        let localTopY = displayFrameInAppKit.height - (localBottomY + clipped.height)

        let scale = max(1.0, backingScaleFactor)
        let pxX = max(0, (localX * scale).rounded())
        let pxY = max(0, (localTopY * scale).rounded())
        let maxPxW = max(0, (displayFrameInAppKit.width * scale).rounded() - pxX)
        let maxPxH = max(0, (displayFrameInAppKit.height * scale).rounded() - pxY)
        let pxW = min(maxPxW, max(0, (clipped.width * scale).rounded()))
        let pxH = min(maxPxH, max(0, (clipped.height * scale).rounded()))

        return Rect2D(x: pxX, y: pxY, width: pxW, height: pxH)
    }

    /// Converts an AppKit global point (bottom-left origin relative to primary display)
    /// into Quartz global coordinates (top-left origin relative to primary display).
    public static func appKitPointToQuartz(point: Point2D, primaryDisplayHeight: Double) -> Point2D {
        Point2D(x: point.x, y: primaryDisplayHeight - point.y)
    }

    /// Computes a clamped popup origin (AppKit bottom-left) near a cursor/anchor point so the popup
    /// stays fully visible within the target screen's visible frame.
    public static func clampPopupOrigin(
        anchorInAppKit: Point2D,
        popupSize: (width: Double, height: Double),
        visibleFrame: Rect2D,
        margin: Double = 14
    ) -> Point2D {
        // Default: slightly right and below cursor in AppKit coordinates
        var originX = anchorInAppKit.x + 16
        var originY = anchorInAppKit.y - popupSize.height - 16

        // Flip horizontally if overflowing right edge
        if originX + popupSize.width > visibleFrame.maxX - margin {
            originX = anchorInAppKit.x - popupSize.width - 16
        }
        // Flip vertically above cursor if overflowing bottom edge
        if originY < visibleFrame.minY + margin {
            originY = anchorInAppKit.y + 18
        }

        // Final strict clamp inside visible frame
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - popupSize.width - margin)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - popupSize.height - margin)

        return Point2D(
            x: min(max(originX, minX), maxX),
            y: min(max(originY, minY), maxY)
        )
    }

    /// Computes a clean toolbar origin aligned to the bottom-right of a selection rect,
    /// flipping above the selection (or inside if full-screen) without double-offsetting horizontally.
    public static func clampToolbarOrigin(
        selectionInAppKit: Rect2D,
        toolbarSize: (width: Double, height: Double),
        visibleFrame: Rect2D,
        margin: Double = 10
    ) -> Point2D {
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - toolbarSize.width - margin)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - toolbarSize.height - margin)

        let desiredX = selectionInAppKit.maxX - toolbarSize.width
        let clampedX = min(max(desiredX, minX), maxX)

        // Prefer directly below selection; if clipped at bottom, try directly above; otherwise inset inside bottom
        let belowY = selectionInAppKit.minY - toolbarSize.height - 10
        let aboveY = selectionInAppKit.maxY + 10
        let desiredY: Double
        if belowY >= minY {
            desiredY = belowY
        } else if aboveY <= maxY {
            desiredY = aboveY
        } else {
            desiredY = selectionInAppKit.minY + 12
        }

        return Point2D(
            x: clampedX,
            y: min(max(desiredY, minY), maxY)
        )
    }
}
