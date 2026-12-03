import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public struct SnapTargetRect: Sendable, Equatable {
    /// Global AppKit coordinates (origin at primary display's bottom-left).
    public let rectInAppKit: CGRect
    public let title: String
    public let isUIElement: Bool

    public init(rectInAppKit: CGRect, title: String, isUIElement: Bool) {
        self.rectInAppKit = rectInAppKit
        self.title = title
        self.isUIElement = isUIElement
    }
}

/// Detects software windows and Accessibility UI element bounds under the cursor so screenshot mode
/// can automatically snap to UI borders after hovering for a configured duration.
public final class WindowElementSnapDetector: @unchecked Sendable {
    private struct CachedWindowEntry: Sendable {
        let rectInAppKit: CGRect
        let title: String
        let ownerPID: pid_t
    }

    private let cachedWindows: [CachedWindowEntry]
    private let primaryDisplayHeight: CGFloat
    private let selfPID: pid_t
    private let axQueue = DispatchQueue(label: "io.github.6667084.oclix.capture.snap.ax", qos: .userInteractive)

    public init() {
        self.selfPID = ProcessInfo.processInfo.processIdentifier
        let primaryHeight = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 900.0
        self.primaryDisplayHeight = primaryHeight
        self.cachedWindows = Self.snapshotVisibleWindows(excludingPID: selfPID, primaryHeight: primaryHeight)
    }

    /// Asynchronously probes the most specific UI element (if Accessibility is granted) or window
    /// containing `appKitPoint`. Targets the topmost underlying window's `ownerPID` directly so our
    /// full-screen `.screenSaver` overlay panel never blocks AX hit-testing.
    public func detectTarget(at appKitPoint: CGPoint, onScreenFrame: CGRect) async -> SnapTargetRect? {
        let primaryH = primaryDisplayHeight
        let ownPID = selfPID
        let matchedEntry = bestWindowEntry(at: appKitPoint, onScreenFrame: onScreenFrame)
        let fallbackWindow = matchedEntry.map { SnapTargetRect(rectInAppKit: $0.rectInAppKit, title: $0.title, isUIElement: false) }

        guard AXIsProcessTrusted(), let targetPID = matchedEntry?.ownerPID, targetPID != ownPID else {
            return fallbackWindow
        }

        let quartzPoint = CGPoint(x: appKitPoint.x, y: primaryH - appKitPoint.y)
        let axCandidate: SnapTargetRect? = await withCheckedContinuation { cont in
            axQueue.async {
                let target = Self.probeAXElement(
                    forApplicationPID: targetPID,
                    atQuartzPoint: quartzPoint,
                    primaryHeight: primaryH,
                    onScreenFrame: onScreenFrame,
                    excludingPID: ownPID
                )
                cont.resume(returning: target)
            }
        }

        if let ax = axCandidate {
            return ax
        }
        return fallbackWindow
    }

    /// Synchronous window-only lookup for instant feedback when needed.
    public func bestWindowMatch(at appKitPoint: CGPoint, onScreenFrame: CGRect) -> SnapTargetRect? {
        guard let entry = bestWindowEntry(at: appKitPoint, onScreenFrame: onScreenFrame) else {
            return nil
        }
        return SnapTargetRect(rectInAppKit: entry.rectInAppKit, title: entry.title, isUIElement: false)
    }

    private func bestWindowEntry(at appKitPoint: CGPoint, onScreenFrame: CGRect) -> CachedWindowEntry? {
        for win in cachedWindows {
            if win.rectInAppKit.contains(appKitPoint) {
                let clipped = win.rectInAppKit.intersection(onScreenFrame)
                if !clipped.isNull, clipped.width >= 24, clipped.height >= 24 {
                    return CachedWindowEntry(rectInAppKit: clipped, title: win.title, ownerPID: win.ownerPID)
                }
            }
        }
        return nil
    }

    private static func snapshotVisibleWindows(excludingPID: pid_t, primaryHeight: CGFloat) -> [CachedWindowEntry] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var result: [CachedWindowEntry] = []
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID != excludingPID else {
                continue
            }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
            // Keep normal app windows & floating tool panels, skip menu bar/dock/system overlays
            if layer < 0 || layer >= 25 { continue }

            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            if alpha <= 0.01 { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  cgRect.width >= 32, cgRect.height >= 32 else {
                continue
            }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            if ownerName == "Window Server" || ownerName == "Dock" || ownerName == "Wallpaper" {
                continue
            }

            // Convert Quartz (top-left of primary screen) -> AppKit (bottom-left of primary screen)
            let appKitY = primaryHeight - cgRect.origin.y - cgRect.height
            let appKitRect = CGRect(x: cgRect.origin.x, y: appKitY, width: cgRect.width, height: cgRect.height)

            let winName = (info[kCGWindowName as String] as? String) ?? ""
            let label = ownerName.isEmpty ? winName : ownerName
            result.append(CachedWindowEntry(rectInAppKit: appKitRect, title: label, ownerPID: ownerPID))
        }
        return result
    }

    private static func probeAXElement(
        forApplicationPID targetPID: pid_t,
        atQuartzPoint pt: CGPoint,
        primaryHeight: CGFloat,
        onScreenFrame: CGRect,
        excludingPID: pid_t
    ) -> SnapTargetRect? {
        // Hit-test directly against the target underlying application rather than `AXUIElementCreateSystemWide()`
        // so Oclix's own full-screen `.screenSaver` overlay panel cannot occlude the AX lookup.
        let appElement = AXUIElementCreateApplication(targetPID)
        AXUIElementSetMessagingTimeout(appElement, 0.12)

        var elementRef: AXUIElement?
        let rc = AXUIElementCopyElementAtPosition(appElement, Float(pt.x), Float(pt.y), &elementRef)
        guard rc == .success, let rawElement = elementRef else {
            return nil
        }

        var pid: pid_t = targetPID
        if AXUIElementGetPid(rawElement, &pid) == .success, pid == excludingPID {
            return nil
        }

        // Walk up slightly if the hit element is tiny (e.g. a 10px glyph/icon) to find a meaningful container/control frame
        var current: AXUIElement? = rawElement
        var bestRect: CGRect?
        var bestRole: String = ""

        for _ in 0..<5 {
            guard let el = current else { break }
            AXUIElementSetMessagingTimeout(el, 0.10)

            if let cgFrame = axElementFrame(el) {
                let appKitY = primaryHeight - cgFrame.origin.y - cgFrame.height
                let appKitRect = CGRect(x: cgFrame.origin.x, y: appKitY, width: cgFrame.width, height: cgFrame.height)
                    .intersection(onScreenFrame)

                if !appKitRect.isNull, appKitRect.width >= 24, appKitRect.height >= 24 {
                    let isAlmostFullScreen = appKitRect.width >= onScreenFrame.width * 0.98
                        && appKitRect.height >= onScreenFrame.height * 0.98
                    if !isAlmostFullScreen {
                        bestRect = appKitRect
                        bestRole = axElementRoleLabel(el)
                        // Stop once we have a nicely sized control/panel (>= 36x28)
                        if appKitRect.width >= 36 && appKitRect.height >= 28 {
                            break
                        }
                    }
                }
            }

            var parentObj: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentObj) == .success,
                  let p = parentObj,
                  CFGetTypeID(p) == AXUIElementGetTypeID() else {
                break
            }
            current = unsafeDowncast(p, to: AXUIElement.self)
        }

        guard let rect = bestRect else { return nil }
        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
        let label = !appName.isEmpty ? appName : bestRole
        return SnapTargetRect(rectInAppKit: rect, title: label, isUIElement: true)
    }

    private static func axElementFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, let sVal = sizeRef,
              CFGetTypeID(pVal) == AXValueGetTypeID(),
              CFGetTypeID(sVal) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        let okPos = AXValueGetValue(unsafeDowncast(pVal, to: AXValue.self), .cgPoint, &pt)
        let okSize = AXValueGetValue(unsafeDowncast(sVal, to: AXValue.self), .cgSize, &sz)
        guard okPos, okSize, sz.width > 0, sz.height > 0, pt.x.isFinite, pt.y.isFinite else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    private static func axElementRoleLabel(_ element: AXUIElement) -> String {
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleDescriptionAttribute as CFString, &roleRef) == .success,
           let desc = roleRef as? String, !desc.isEmpty {
            return desc
        }
        return "UI"
    }
}
