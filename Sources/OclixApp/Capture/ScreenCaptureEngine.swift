import AppKit
import CoreGraphics
import Foundation
import OclixCore
@preconcurrency import ScreenCaptureKit

public struct CapturedDisplayFrame: @unchecked Sendable {
    public let displayID: CGDirectDisplayID
    public let screenFrame: CGRect
    public let scaleFactor: CGFloat
    public let image: CGImage
}

private struct DisplayDescriptor: Sendable {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect
    let scaleFactor: CGFloat
}

public enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case displayNotFound
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is required."
        case .displayNotFound:
            return "No matching display found for capture."
        case .captureFailed(let reason):
            return "Screen capture failed: \(reason)"
        }
    }
}

@MainActor
public final class ScreenCaptureEngine {
    public static let shared = ScreenCaptureEngine()

    private init() {}

    public func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func requestPermissionPrompt() {
        CGRequestScreenCaptureAccess()
    }

    /// Captures crisp HiDPI snapshots of every active display using ScreenCaptureKit.
    public func captureAllDisplays() async throws -> [CGDirectDisplayID: CapturedDisplayFrame] {
        guard hasPermission() else {
            throw ScreenCaptureError.permissionDenied
        }

        let descriptors: [DisplayDescriptor] = NSScreen.screens.compactMap { screen in
            guard let id = screen.oclixDisplayID else { return nil }
            return DisplayDescriptor(
                displayID: id,
                screenFrame: screen.frame,
                scaleFactor: max(1.0, screen.backingScaleFactor)
            )
        }
        guard !descriptors.isEmpty else {
            throw ScreenCaptureError.displayNotFound
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        return try await Self.captureDisplaysOffMain(descriptors: descriptors, excludePID: selfPID)
    }

    /// Captures a compact region around an AppKit cursor coordinate for fast hover OCR lookup.
    public func captureRegionAround(
        appKitPoint: CGPoint,
        regionSize: CGSize = CGSize(width: 420, height: 180)
    ) async throws -> (image: CGImage, regionInAppKit: CGRect, screen: NSScreen) {
        guard hasPermission() else {
            throw ScreenCaptureError.permissionDenied
        }

        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(appKitPoint) }) ?? NSScreen.main,
              let displayID = screen.oclixDisplayID else {
            throw ScreenCaptureError.displayNotFound
        }

        let rawRect = CGRect(
            x: appKitPoint.x - regionSize.width / 2,
            y: appKitPoint.y - regionSize.height / 2,
            width: regionSize.width,
            height: regionSize.height
        ).intersection(screen.frame)

        let scale = max(1.0, screen.backingScaleFactor)
        let localTopLeft = ScreenCoordinateMapper.appKitSelectionToDisplayPixels(
            selectionInAppKit: Rect2D(
                x: rawRect.origin.x,
                y: rawRect.origin.y,
                width: rawRect.width,
                height: rawRect.height
            ),
            displayFrameInAppKit: Rect2D(
                x: screen.frame.origin.x,
                y: screen.frame.origin.y,
                width: screen.frame.width,
                height: screen.frame.height
            ),
            backingScaleFactor: 1.0
        )

        let sourceRect = CGRect(
            x: localTopLeft.x,
            y: localTopLeft.y,
            width: max(4, localTopLeft.width),
            height: max(4, localTopLeft.height)
        )
        let selfPID = ProcessInfo.processInfo.processIdentifier

        let cgImage = try await Self.captureRegionOffMain(
            displayID: displayID,
            sourceRect: sourceRect,
            scale: scale,
            excludePID: selfPID
        )
        return (cgImage, rawRect, screen)
    }

    /// Crops a frozen display image using AppKit global selection coordinates and true display scale factor.
    public func crop(
        frame: CapturedDisplayFrame,
        selectionInAppKit: CGRect
    ) -> CGImage? {
        let pxRect = ScreenCoordinateMapper.appKitSelectionToDisplayPixels(
            selectionInAppKit: Rect2D(
                x: selectionInAppKit.origin.x,
                y: selectionInAppKit.origin.y,
                width: selectionInAppKit.width,
                height: selectionInAppKit.height
            ),
            displayFrameInAppKit: Rect2D(
                x: frame.screenFrame.origin.x,
                y: frame.screenFrame.origin.y,
                width: frame.screenFrame.width,
                height: frame.screenFrame.height
            ),
            backingScaleFactor: Double(frame.scaleFactor)
        )

        let cgRect = CGRect(x: pxRect.x, y: pxRect.y, width: pxRect.width, height: pxRect.height)
            .intersection(CGRect(x: 0, y: 0, width: frame.image.width, height: frame.image.height))
        guard cgRect.width >= 2, cgRect.height >= 2 else { return nil }
        return frame.image.cropping(to: cgRect)
    }

    nonisolated private static func captureDisplaysOffMain(
        descriptors: [DisplayDescriptor],
        excludePID: pid_t
    ) async throws -> [CGDirectDisplayID: CapturedDisplayFrame] {
        let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownWindows = shareable.windows.filter { $0.owningApplication?.processID == excludePID }
        var result: [CGDirectDisplayID: CapturedDisplayFrame] = [:]

        for desc in descriptors {
            guard let scDisplay = shareable.displays.first(where: { $0.displayID == desc.displayID }) else {
                continue
            }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
            let config = SCStreamConfiguration()
            config.width = max(1, Int((desc.screenFrame.width * desc.scaleFactor).rounded()))
            config.height = max(1, Int((desc.screenFrame.height * desc.scaleFactor).rounded()))
            config.scalesToFit = false
            config.showsCursor = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            result[desc.displayID] = CapturedDisplayFrame(
                displayID: desc.displayID,
                screenFrame: desc.screenFrame,
                scaleFactor: desc.scaleFactor,
                image: cgImage
            )
        }

        if result.isEmpty {
            throw ScreenCaptureError.displayNotFound
        }
        return result
    }

    nonisolated private static func captureRegionOffMain(
        displayID: CGDirectDisplayID,
        sourceRect: CGRect,
        scale: CGFloat,
        excludePID: pid_t
    ) async throws -> CGImage {
        let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureError.displayNotFound
        }
        let ownWindows = shareable.windows.filter { $0.owningApplication?.processID == excludePID }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)

        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = max(4, Int((sourceRect.width * scale).rounded()))
        config.height = max(4, Int((sourceRect.height * scale).rounded()))
        config.scalesToFit = false
        config.showsCursor = false

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

public extension NSScreen {
    var oclixDisplayID: CGDirectDisplayID? {
        guard let num = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(num.uint32Value)
    }
}
