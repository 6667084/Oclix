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
    public static func appKitSelectionToDisplayPixels(
        selectionInAppKit: Rect2D,
        displayFrameInAppKit: Rect2D,
        backingScaleFactor: Double
    ) -> Rect2D {
        let localX = selectionInAppKit.x - displayFrameInAppKit.x
        let localBottomY = selectionInAppKit.y - displayFrameInAppKit.y
        let localTopY = displayFrameInAppKit.height - (localBottomY + selectionInAppKit.height)

        let clampedX = max(0, min(localX, displayFrameInAppKit.width))
        let clampedY = max(0, min(localTopY, displayFrameInAppKit.height))
        let clampedW = max(0, min(selectionInAppKit.width, displayFrameInAppKit.width - clampedX))
        let clampedH = max(0, min(selectionInAppKit.height, displayFrameInAppKit.height - clampedY))

        return Rect2D(
            x: (clampedX * backingScaleFactor).rounded(),
            y: (clampedY * backingScaleFactor).rounded(),
            width: (clampedW * backingScaleFactor).rounded(),
            height: (clampedH * backingScaleFactor).rounded()
        )
    }

    /// Converts an AppKit global point (bottom-left origin relative to primary display)
    /// into Quartz global coordinates (top-left origin relative to primary display).
    public static func appKitPointToQuartz(point: Point2D, primaryDisplayHeight: Double) -> Point2D {
        Point2D(x: point.x, y: primaryDisplayHeight - point.y)
    }

    /// Computes a clamped popup origin (AppKit bottom-left) near an anchor point so the popup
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
}
