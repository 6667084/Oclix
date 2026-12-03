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

/// Short-TTL single-flight cache for `SCShareableContent` avoiding redundant WindowServer/replayd XPC
/// enumeration on rapid hover lookups or rapid repeated capture shortcut triggers.
private actor ShareableContentCache {
    private var cached: SCShareableContent?
    private var cachedAt: Date = .distantPast
    private var generation: UInt64 = 0
    private var inFlightFetch: (generation: UInt64, task: Task<SCShareableContent, Error>)?
    private let ttl: TimeInterval = 1.5

    func get(forceRefresh: Bool = false) async throws -> SCShareableContent {
        if !forceRefresh, let existing = cached, Date().timeIntervalSince(cachedAt) < ttl {
            return existing
        }
        if let active = inFlightFetch, active.generation == generation {
            return try await active.task.value
        }
        let startedGeneration = generation
        let task = Task<SCShareableContent, Error> {
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        inFlightFetch = (startedGeneration, task)
        do {
            let fresh = try await task.value
            if inFlightFetch?.generation == startedGeneration {
                inFlightFetch = nil
            }
            if generation == startedGeneration {
                cached = fresh
                cachedAt = Date()
            }
            return fresh
        } catch {
            if inFlightFetch?.generation == startedGeneration {
                inFlightFetch = nil
            }
            throw error
        }
    }

    func invalidate() {
        generation &+= 1
        inFlightFetch = nil
        cached = nil
        cachedAt = .distantPast
    }
}

@MainActor
public final class ScreenCaptureEngine {
    public static let shared = ScreenCaptureEngine()

    private let contentCache = ShareableContentCache()
    private var screenObserver: NSObjectProtocol?

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { await self.contentCache.invalidate() }
        }
    }

    public func invalidateCache() {
        Task { await contentCache.invalidate() }
    }

    public func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func requestPermissionPrompt() {
        CGRequestScreenCaptureAccess()
    }

    /// Concurrently captures crisp HiDPI snapshots of every active display using ScreenCaptureKit.
    /// Individual display failure degrades gracefully instead of aborting unaffected displays.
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
        return try await Self.captureDisplaysOffMain(
            descriptors: descriptors,
            excludePID: selfPID,
            cache: contentCache
        )
    }

    /// Captures only the selected rectangle on a single display (used when Freeze Screen is disabled,
    /// avoiding wasteful multi-display full-screen captures).
    public func captureSelection(
        on screen: NSScreen,
        selectionInAppKit: CGRect
    ) async throws -> CGImage {
        guard hasPermission() else {
            throw ScreenCaptureError.permissionDenied
        }
        guard let displayID = screen.oclixDisplayID else {
            throw ScreenCaptureError.displayNotFound
        }
        let clamped = selectionInAppKit.intersection(screen.frame)
        guard !clamped.isNull, !clamped.isEmpty, clamped.width >= 2, clamped.height >= 2 else {
            throw ScreenCaptureError.captureFailed("Selection outside target display bounds.")
        }

        let scale = max(1.0, screen.backingScaleFactor)
        let localTopLeft = ScreenCoordinateMapper.appKitSelectionToDisplayPixels(
            selectionInAppKit: Rect2D(x: clamped.origin.x, y: clamped.origin.y, width: clamped.width, height: clamped.height),
            displayFrameInAppKit: Rect2D(x: screen.frame.origin.x, y: screen.frame.origin.y, width: screen.frame.width, height: screen.frame.height),
            backingScaleFactor: 1.0
        )
        let sourceRect = CGRect(
            x: max(0, localTopLeft.x),
            y: max(0, localTopLeft.y),
            width: max(4, localTopLeft.width),
            height: max(4, localTopLeft.height)
        )
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return try await Self.captureRegionOffMain(
            displayID: displayID,
            sourceRect: sourceRect,
            scale: scale,
            excludePID: selfPID,
            cache: contentCache,
            forceRefreshContent: true
        )
    }

    /// Captures a compact region around an AppKit cursor coordinate for fast hover OCR lookup.
    /// Uses edge-inclusive + nearest-screen matching so secondary display edges never produce CGRect.null/NaN crashes.
    public func captureRegionAround(
        appKitPoint: CGPoint,
        regionSize: CGSize = CGSize(width: 420, height: 180)
    ) async throws -> (image: CGImage, regionInAppKit: CGRect, screen: NSScreen) {
        guard hasPermission() else {
            throw ScreenCaptureError.permissionDenied
        }

        guard let screen = Self.screenContainingOrNearest(to: appKitPoint),
              let displayID = screen.oclixDisplayID else {
            throw ScreenCaptureError.displayNotFound
        }

        // Clamp point strictly inside screen bounds before building capture box
        let clampedPt = CGPoint(
            x: min(max(appKitPoint.x, screen.frame.minX), screen.frame.maxX),
            y: min(max(appKitPoint.y, screen.frame.minY), screen.frame.maxY)
        )

        let rawRect = CGRect(
            x: clampedPt.x - regionSize.width / 2,
            y: clampedPt.y - regionSize.height / 2,
            width: regionSize.width,
            height: regionSize.height
        ).intersection(screen.frame)

        guard !rawRect.isNull, !rawRect.isEmpty, rawRect.width >= 4, rawRect.height >= 4 else {
            throw ScreenCaptureError.captureFailed("Cursor region is empty.")
        }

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
            x: max(0, localTopLeft.x),
            y: max(0, localTopLeft.y),
            width: max(4, localTopLeft.width),
            height: max(4, localTopLeft.height)
        )
        let selfPID = ProcessInfo.processInfo.processIdentifier

        let cgImage = try await Self.captureRegionOffMain(
            displayID: displayID,
            sourceRect: sourceRect,
            scale: scale,
            excludePID: selfPID,
            cache: contentCache,
            forceRefreshContent: false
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
        guard !cgRect.isNull, !cgRect.isEmpty, cgRect.width >= 2, cgRect.height >= 2 else { return nil }
        return frame.image.cropping(to: cgRect)
    }

    /// Finds the screen containing `point` (inclusive of maxX/maxY edges), falling back to the nearest screen.
    private static func screenContainingOrNearest(to point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        if let exact = screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }) {
            return exact
        }
        return screens.min { a, b in
            distanceSquared(from: point, to: a.frame) < distanceSquared(from: point, to: b.frame)
        }
    }

    private static func distanceSquared(from p: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - p.x, 0, p.x - rect.maxX)
        let dy = max(rect.minY - p.y, 0, p.y - rect.maxY)
        return dx * dx + dy * dy
    }

    nonisolated private static func captureDisplaysOffMain(
        descriptors: [DisplayDescriptor],
        excludePID: pid_t,
        cache: ShareableContentCache
    ) async throws -> [CGDirectDisplayID: CapturedDisplayFrame] {
        let shareable = try await cache.get(forceRefresh: true)
        let ownWindows = shareable.windows.filter { $0.owningApplication?.processID == excludePID }

        final class SendableCaptureWork: @unchecked Sendable {
            let desc: DisplayDescriptor
            let filter: SCContentFilter
            let config: SCStreamConfiguration

            init(desc: DisplayDescriptor, display: SCDisplay, excludingWindows: [SCWindow]) {
                self.desc = desc
                self.filter = SCContentFilter(display: display, excludingWindows: excludingWindows)
                let cfg = SCStreamConfiguration()
                cfg.width = max(1, Int((desc.screenFrame.width * desc.scaleFactor).rounded()))
                cfg.height = max(1, Int((desc.screenFrame.height * desc.scaleFactor).rounded()))
                cfg.scalesToFit = false
                cfg.showsCursor = false
                self.config = cfg
            }
        }

        let workItems: [SendableCaptureWork] = descriptors.compactMap { desc in
            guard let scDisplay = shareable.displays.first(where: { $0.displayID == desc.displayID }) else {
                return nil
            }
            return SendableCaptureWork(desc: desc, display: scDisplay, excludingWindows: ownWindows)
        }

        let result: [CGDirectDisplayID: CapturedDisplayFrame] = try await withThrowingTaskGroup(
            of: (CGDirectDisplayID, CapturedDisplayFrame)?.self
        ) { group in
            for work in workItems {
                group.addTask {
                    try Task.checkCancellation()
                    do {
                        let cgImage = try await SCScreenshotManager.captureImage(
                            contentFilter: work.filter,
                            configuration: work.config
                        )
                        return (
                            work.desc.displayID,
                            CapturedDisplayFrame(
                                displayID: work.desc.displayID,
                                screenFrame: work.desc.screenFrame,
                                scaleFactor: work.desc.scaleFactor,
                                image: cgImage
                            )
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        return nil
                    }
                }
            }
            var map: [CGDirectDisplayID: CapturedDisplayFrame] = [:]
            for try await item in group {
                if let (id, frame) = item {
                    map[id] = frame
                }
            }
            return map
        }

        if result.isEmpty {
            throw ScreenCaptureError.captureFailed("Unable to capture any active display (check Screen Recording permission).")
        }
        return result
    }

    nonisolated private static func captureRegionOffMain(
        displayID: CGDirectDisplayID,
        sourceRect: CGRect,
        scale: CGFloat,
        excludePID: pid_t,
        cache: ShareableContentCache,
        forceRefreshContent: Bool
    ) async throws -> CGImage {
        let shareable = try await cache.get(forceRefresh: forceRefreshContent)
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == displayID }) else {
            // Retry once with fresh display list on hot-plug
            let refreshed = try await cache.get(forceRefresh: true)
            guard let retriedDisplay = refreshed.displays.first(where: { $0.displayID == displayID }) else {
                throw ScreenCaptureError.displayNotFound
            }
            return try await performSingleRegionCapture(
                scDisplay: retriedDisplay,
                allWindows: refreshed.windows,
                sourceRect: sourceRect,
                scale: scale,
                excludePID: excludePID
            )
        }
        return try await performSingleRegionCapture(
            scDisplay: scDisplay,
            allWindows: shareable.windows,
            sourceRect: sourceRect,
            scale: scale,
            excludePID: excludePID
        )
    }

    nonisolated private static func performSingleRegionCapture(
        scDisplay: SCDisplay,
        allWindows: [SCWindow],
        sourceRect: CGRect,
        scale: CGFloat,
        excludePID: pid_t
    ) async throws -> CGImage {
        let ownWindows = allWindows.filter { $0.owningApplication?.processID == excludePID }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)

        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        let pixelW = (sourceRect.width * scale).rounded()
        let pixelH = (sourceRect.height * scale).rounded()
        guard pixelW.isFinite, pixelH.isFinite, pixelW >= 4, pixelH >= 4 else {
            throw ScreenCaptureError.captureFailed("Invalid capture dimensions.")
        }
        config.width = Int(pixelW)
        config.height = Int(pixelH)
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
