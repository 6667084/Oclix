import CoreGraphics
import Foundation

public enum AnnotationTool: String, CaseIterable, Sendable {
    case none
    case rectangle
    case ellipse
    case arrow
    case line
    case pen
    case highlighter
    case number
    case text
    case emoji
    case mosaic
}

public enum MosaicStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case pixelate
    case blur
    case solidPrivacy

    public var id: String { rawValue }
}

public struct AnnotationElement: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let tool: AnnotationTool
    /// Coordinates normalized in [0, 1] relative to the selected screenshot region (AppKit bottom-left origin).
    public var startNormalized: CGPoint
    public var endNormalized: CGPoint
    /// Normalized path points for freehand `.pen` and `.highlighter`.
    public var pointsNormalized: [CGPoint]
    public var strokeHex: String
    public var lineWidth: CGFloat
    /// Text content for `.text` or Emoji string for `.emoji`.
    public var text: String
    /// System font family name for `.text` (empty string means macOS system default font).
    public var fontFamily: String
    /// Logical point size for `.text` or `.emoji`.
    public var fontSize: CGFloat
    /// Underline styling for `.text`.
    public var isUnderlined: Bool
    /// Ordinal label for `.number`.
    public var sequenceNumber: Int
    /// Mosaic mode & block size for `.mosaic`.
    public var mosaicStyle: MosaicStyle
    public var mosaicBlockSize: CGFloat

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        startNormalized: CGPoint,
        endNormalized: CGPoint,
        pointsNormalized: [CGPoint] = [],
        strokeHex: String = "#FF3B30",
        lineWidth: CGFloat = 3.0,
        text: String = "",
        fontFamily: String = "",
        fontSize: CGFloat = 20.0,
        isUnderlined: Bool = false,
        sequenceNumber: Int = 1,
        mosaicStyle: MosaicStyle = .pixelate,
        mosaicBlockSize: CGFloat = 14.0
    ) {
        self.id = id
        self.tool = tool
        self.startNormalized = startNormalized
        self.endNormalized = endNormalized
        self.pointsNormalized = pointsNormalized
        self.strokeHex = strokeHex
        self.lineWidth = lineWidth
        self.text = text
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.isUnderlined = isUnderlined
        self.sequenceNumber = sequenceNumber
        self.mosaicStyle = mosaicStyle
        self.mosaicBlockSize = mosaicBlockSize
    }
}

public enum AnnotationHandle: Equatable, Hashable, Sendable {
    case startPoint
    case endPoint
    case topLeft
    case top
    case topRight
    case left
    case right
    case bottomLeft
    case bottom
    case bottomRight
}

/// Pure, thread-safe geometry engine for interactive screenshot annotation hit-testing, moving,
/// resizing, endpoint editing, and coordinate remapping when resizing the screenshot selection box.
public enum AnnotationGeometry {
    public static func canvasPoint(fromNormalized norm: CGPoint, in selection: CGRect) -> CGPoint {
        CGPoint(
            x: selection.minX + norm.x * selection.width,
            y: selection.minY + norm.y * selection.height
        )
    }

    public static func normalizedPoint(fromCanvas pt: CGPoint, in selection: CGRect, clamp: Bool = true) -> CGPoint {
        let rawX = (pt.x - selection.minX) / max(1.0, selection.width)
        let rawY = (pt.y - selection.minY) / max(1.0, selection.height)
        if clamp {
            return CGPoint(x: min(1.0, max(0.0, rawX)), y: min(1.0, max(0.0, rawY)))
        }
        return CGPoint(x: rawX, y: rawY)
    }

    /// Computes the logical canvas bounding box of an annotation inside `selection` (AppKit bottom-left origin).
    /// Pass `measuredTextBounds` for `.text` elements when CoreText typographic dimensions are available.
    public static func boundingBox(
        of item: AnnotationElement,
        in selection: CGRect,
        measuredTextBounds: CGSize? = nil
    ) -> CGRect {
        let p1 = canvasPoint(fromNormalized: item.startNormalized, in: selection)
        let p2 = canvasPoint(fromNormalized: item.endNormalized, in: selection)

        switch item.tool {
        case .none:
            return .zero

        case .rectangle, .ellipse, .mosaic, .arrow, .line:
            return CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )

        case .pen, .highlighter:
            let pts = item.pointsNormalized.map { canvasPoint(fromNormalized: $0, in: selection) }
            guard let first = pts.first else { return CGRect(origin: p1, size: .zero) }
            var minX = first.x, maxX = first.x
            var minY = first.y, maxY = first.y
            for pt in pts.dropFirst() {
                minX = min(minX, pt.x)
                maxX = max(maxX, pt.x)
                minY = min(minY, pt.y)
                maxY = max(maxY, pt.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

        case .emoji:
            let side = max(24.0, item.fontSize * 1.25)
            return CGRect(x: p1.x - side * 0.5, y: p1.y - side * 0.5, width: side, height: side)

        case .number:
            let radius = numberBadgeRadius(for: item)
            return CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2.0, height: radius * 2.0)

        case .text:
            let lines = max(1, item.text.components(separatedBy: .newlines).count)
            let lineHeight = item.fontSize * 1.2
            let size: CGSize
            if let measured = measuredTextBounds, measured.width > 1, measured.height > 1 {
                size = measured
            } else {
                let longest = item.text.components(separatedBy: .newlines).map(\.count).max() ?? 1
                size = CGSize(
                    width: max(item.fontSize, CGFloat(longest) * item.fontSize * 0.65),
                    height: CGFloat(lines) * lineHeight
                )
            }
            let singleLineH = size.height / CGFloat(lines)
            let bottomY = p1.y - CGFloat(lines - 1) * singleLineH
            return CGRect(x: p1.x, y: bottomY, width: size.width, height: size.height)
        }
    }

    public static func handles(
        for item: AnnotationElement,
        in selection: CGRect,
        measuredTextBounds: CGSize? = nil
    ) -> [(handle: AnnotationHandle, point: CGPoint)] {
        switch item.tool {
        case .none:
            return []

        case .arrow, .line:
            let p1 = canvasPoint(fromNormalized: item.startNormalized, in: selection)
            let p2 = canvasPoint(fromNormalized: item.endNormalized, in: selection)
            return [(.startPoint, p1), (.endPoint, p2)]

        case .rectangle, .ellipse, .mosaic:
            let box = boundingBox(of: item, in: selection)
            return [
                (.topLeft, CGPoint(x: box.minX, y: box.maxY)),
                (.top, CGPoint(x: box.midX, y: box.maxY)),
                (.topRight, CGPoint(x: box.maxX, y: box.maxY)),
                (.left, CGPoint(x: box.minX, y: box.midY)),
                (.right, CGPoint(x: box.maxX, y: box.midY)),
                (.bottomLeft, CGPoint(x: box.minX, y: box.minY)),
                (.bottom, CGPoint(x: box.midX, y: box.minY)),
                (.bottomRight, CGPoint(x: box.maxX, y: box.minY))
            ]

        case .emoji, .text, .number, .pen, .highlighter:
            let box = boundingBox(of: item, in: selection, measuredTextBounds: measuredTextBounds)
            return [
                (.topLeft, CGPoint(x: box.minX, y: box.maxY)),
                (.topRight, CGPoint(x: box.maxX, y: box.maxY)),
                (.bottomLeft, CGPoint(x: box.minX, y: box.minY)),
                (.bottomRight, CGPoint(x: box.maxX, y: box.minY))
            ]
        }
    }

    public static func numberBadgeRadius(for item: AnnotationElement) -> CGFloat {
        max(12.0, min(44.0, item.fontSize * 0.88))
    }

    public static func hitTestHandle(
        at point: CGPoint,
        for item: AnnotationElement,
        in selection: CGRect,
        measuredTextBounds: CGSize? = nil,
        tolerance: CGFloat = 7.5
    ) -> AnnotationHandle? {
        let effectiveTolerance: CGFloat
        switch item.tool {
        case .arrow, .line:
            let p1 = canvasPoint(fromNormalized: item.startNormalized, in: selection)
            let p2 = canvasPoint(fromNormalized: item.endNormalized, in: selection)
            let segLen = hypot(p2.x - p1.x, p2.y - p1.y)
            effectiveTolerance = segLen < 28.0 ? min(tolerance, max(4.0, segLen * 0.25)) : tolerance
        default:
            let box = boundingBox(of: item, in: selection, measuredTextBounds: measuredTextBounds)
            let minDim = min(box.width, box.height)
            effectiveTolerance = minDim < 32.0 ? min(tolerance, max(4.5, minDim * 0.24)) : tolerance
        }
        var best: (handle: AnnotationHandle, dist: CGFloat)?
        for entry in handles(for: item, in: selection, measuredTextBounds: measuredTextBounds) {
            let d = hypot(point.x - entry.point.x, point.y - entry.point.y)
            if d <= effectiveTolerance, best == nil || d < best!.dist {
                best = (entry.handle, d)
            }
        }
        return best?.handle
    }

    public static func hitTestBody(
        at point: CGPoint,
        for item: AnnotationElement,
        in selection: CGRect,
        measuredTextBounds: CGSize? = nil
    ) -> Bool {
        switch item.tool {
        case .none:
            return false

        case .emoji, .number, .text, .mosaic:
            let box = boundingBox(of: item, in: selection, measuredTextBounds: measuredTextBounds)
            return box.insetBy(dx: -6, dy: -6).contains(point)

        case .rectangle:
            let box = boundingBox(of: item, in: selection)
            return box.insetBy(dx: -8, dy: -8).contains(point)

        case .ellipse:
            let box = boundingBox(of: item, in: selection)
            let rx = max(6.0, box.width * 0.5 + 8.0)
            let ry = max(6.0, box.height * 0.5 + 8.0)
            let dx = (point.x - box.midX) / rx
            let dy = (point.y - box.midY) / ry
            return (dx * dx + dy * dy) <= 1.0

        case .arrow, .line:
            let p1 = canvasPoint(fromNormalized: item.startNormalized, in: selection)
            let p2 = canvasPoint(fromNormalized: item.endNormalized, in: selection)
            let threshold = max(11.0, item.lineWidth * 2.0 + 7.0)
            return distanceFromPoint(point, toSegment: (p1, p2)) <= threshold

        case .pen, .highlighter:
            let pts = item.pointsNormalized.map { canvasPoint(fromNormalized: $0, in: selection) }
            guard !pts.isEmpty else { return false }
            let threshold: CGFloat = item.tool == .highlighter
                ? max(14.0, item.lineWidth * 2.4 + 6.0)
                : max(11.0, item.lineWidth * 1.8 + 6.0)
            if pts.count == 1 {
                return hypot(point.x - pts[0].x, point.y - pts[0].y) <= threshold
            }
            for i in 0..<(pts.count - 1) {
                if distanceFromPoint(point, toSegment: (pts[i], pts[i + 1])) <= threshold {
                    return true
                }
            }
            return false
        }
    }

    /// Translates `initial` by `delta` (in canvas points), clamping the delta so the element stays
    /// inside `selection` without squishing or distorting its geometry against the edges.
    public static func translated(
        _ initial: AnnotationElement,
        delta: CGPoint,
        in selection: CGRect
    ) -> AnnotationElement {
        guard selection.width > 1, selection.height > 1 else { return initial }
        var rawDX = delta.x / selection.width
        var rawDY = delta.y / selection.height

        var updated = initial
        switch initial.tool {
        case .none:
            return initial

        case .emoji, .number, .text:
            let dx = clampedTranslationDelta(rawDX, minCoord: initial.startNormalized.x, maxCoord: initial.startNormalized.x)
            let dy = clampedTranslationDelta(rawDY, minCoord: initial.startNormalized.y, maxCoord: initial.startNormalized.y)
            let pt = CGPoint(x: initial.startNormalized.x + dx, y: initial.startNormalized.y + dy)
            updated.startNormalized = pt
            updated.endNormalized = pt

        case .rectangle, .ellipse, .mosaic, .arrow, .line:
            let minX = min(initial.startNormalized.x, initial.endNormalized.x)
            let maxX = max(initial.startNormalized.x, initial.endNormalized.x)
            let minY = min(initial.startNormalized.y, initial.endNormalized.y)
            let maxY = max(initial.startNormalized.y, initial.endNormalized.y)
            rawDX = clampedTranslationDelta(rawDX, minCoord: minX, maxCoord: maxX)
            rawDY = clampedTranslationDelta(rawDY, minCoord: minY, maxCoord: maxY)
            updated.startNormalized = CGPoint(x: initial.startNormalized.x + rawDX, y: initial.startNormalized.y + rawDY)
            updated.endNormalized = CGPoint(x: initial.endNormalized.x + rawDX, y: initial.endNormalized.y + rawDY)

        case .pen, .highlighter:
            guard !initial.pointsNormalized.isEmpty else { return initial }
            var minX = initial.pointsNormalized[0].x
            var maxX = minX
            var minY = initial.pointsNormalized[0].y
            var maxY = minY
            for p in initial.pointsNormalized.dropFirst() {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            rawDX = clampedTranslationDelta(rawDX, minCoord: minX, maxCoord: maxX)
            rawDY = clampedTranslationDelta(rawDY, minCoord: minY, maxCoord: maxY)
            updated.pointsNormalized = initial.pointsNormalized.map {
                CGPoint(x: $0.x + rawDX, y: $0.y + rawDY)
            }
            updated.startNormalized = CGPoint(x: initial.startNormalized.x + rawDX, y: initial.startNormalized.y + rawDY)
            updated.endNormalized = CGPoint(x: initial.endNormalized.x + rawDX, y: initial.endNormalized.y + rawDY)
        }
        return updated
    }

    /// Resizes or repositions an endpoint of `initial` by dragging `handle` to `currentPoint` (canvas coords).
    public static func resized(
        _ initial: AnnotationElement,
        handle: AnnotationHandle,
        to currentPoint: CGPoint,
        in selection: CGRect,
        initialMeasuredTextBounds: CGSize? = nil,
        snapAngle: Bool = false
    ) -> AnnotationElement {
        guard selection.width > 1, selection.height > 1 else { return initial }
        let clampedPt = CGPoint(
            x: min(max(currentPoint.x, selection.minX), selection.maxX),
            y: min(max(currentPoint.y, selection.minY), selection.maxY)
        )
        var updated = initial

        switch initial.tool {
        case .none:
            return initial

        case .arrow, .line:
            let p1 = canvasPoint(fromNormalized: initial.startNormalized, in: selection)
            let p2 = canvasPoint(fromNormalized: initial.endNormalized, in: selection)
            let anchor = (handle == .startPoint) ? p2 : p1
            var target = clampedPt
            if snapAngle {
                let dx = target.x - anchor.x
                let dy = target.y - anchor.y
                let dist = hypot(dx, dy)
                if dist > 4 {
                    let step = CGFloat.pi / 4.0
                    let snappedAngle = (atan2(dy, dx) / step).rounded() * step
                    let vx = cos(snappedAngle) * dist
                    let vy = sin(snappedAngle) * dist
                    // Uniform ray-clip against selection bounds so the snapped 45° angle stays exact
                    var t: CGFloat = 1.0
                    if vx > 0.0001 { t = min(t, (selection.maxX - anchor.x) / vx) }
                    else if vx < -0.0001 { t = min(t, (selection.minX - anchor.x) / vx) }
                    if vy > 0.0001 { t = min(t, (selection.maxY - anchor.y) / vy) }
                    else if vy < -0.0001 { t = min(t, (selection.minY - anchor.y) / vy) }
                    let clampedT = max(0.0, t)
                    target = CGPoint(x: anchor.x + vx * clampedT, y: anchor.y + vy * clampedT)
                }
            }
            guard hypot(target.x - anchor.x, target.y - anchor.y) >= 4.0 else { return initial }
            let normTarget = normalizedPoint(fromCanvas: target, in: selection, clamp: true)
            if handle == .startPoint {
                updated.startNormalized = normTarget
            } else if handle == .endPoint {
                updated.endNormalized = normTarget
            }

        case .rectangle, .ellipse, .mosaic:
            let initBox = boundingBox(of: initial, in: selection)
            let newBox = applyRectHandleResize(handle: handle, initial: initBox, to: clampedPt, bounds: selection, minDim: 8.0)
            updated.startNormalized = normalizedPoint(fromCanvas: CGPoint(x: newBox.minX, y: newBox.minY), in: selection, clamp: false)
            updated.endNormalized = normalizedPoint(fromCanvas: CGPoint(x: newBox.maxX, y: newBox.maxY), in: selection, clamp: false)

        case .emoji:
            let center = canvasPoint(fromNormalized: initial.startNormalized, in: selection)
            let halfExtent = max(abs(clampedPt.x - center.x), abs(clampedPt.y - center.y))
            let newSize = min(180.0, max(16.0, (halfExtent * 2.0) / 1.25))
            updated.fontSize = newSize.rounded()

        case .number:
            let center = canvasPoint(fromNormalized: initial.startNormalized, in: selection)
            let halfExtent = max(abs(clampedPt.x - center.x), abs(clampedPt.y - center.y))
            let desiredRadius = min(44.0, max(12.0, halfExtent))
            updated.fontSize = min(50.0, max(14.0, (desiredRadius / 0.88).rounded()))

        case .text:
            let initBox = boundingBox(of: initial, in: selection, measuredTextBounds: initialMeasuredTextBounds)
            let anchor = oppositeCorner(of: handle, in: initBox)
            let initCorner = cornerPoint(of: handle, in: initBox)
            let diagVec = CGPoint(x: initCorner.x - anchor.x, y: initCorner.y - anchor.y)
            let initDiagSq = max(144.0, diagVec.x * diagVec.x + diagVec.y * diagVec.y)
            let curVec = CGPoint(x: clampedPt.x - anchor.x, y: clampedPt.y - anchor.y)
            let projectedScale = (curVec.x * diagVec.x + curVec.y * diagVec.y) / initDiagSq
            let newFontSize = min(128.0, max(10.0, (initial.fontSize * max(0.15, projectedScale)).rounded()))
            let actualScale = newFontSize / max(1.0, initial.fontSize)
            updated.fontSize = newFontSize

            let newWidth = initBox.width * actualScale
            let newHeight = initBox.height * actualScale
            let newMinX: CGFloat = (handle == .topLeft || handle == .bottomLeft) ? (anchor.x - newWidth) : anchor.x
            let newMaxY: CGFloat = (handle == .bottomLeft || handle == .bottomRight) ? anchor.y : (anchor.y + newHeight)
            let lines = max(1, initial.text.components(separatedBy: .newlines).count)
            let newSingleLineH = newHeight / CGFloat(lines)
            let newOriginY = newMaxY - newSingleLineH
            let norm = normalizedPoint(fromCanvas: CGPoint(x: newMinX, y: newOriginY), in: selection, clamp: false)
            updated.startNormalized = norm
            updated.endNormalized = norm

        case .pen, .highlighter:
            let initBox = boundingBox(of: initial, in: selection)
            let newBox = applyRectHandleResize(handle: handle, initial: initBox, to: clampedPt, bounds: selection, minDim: 8.0)
            let oldW = initBox.width
            let oldH = initBox.height
            let scaledPoints: [CGPoint] = initial.pointsNormalized.map { norm in
                let pt = canvasPoint(fromNormalized: norm, in: selection)
                let relX: CGFloat = oldW > 0.5 ? (pt.x - initBox.minX) / oldW : 0.5
                let relY: CGFloat = oldH > 0.5 ? (pt.y - initBox.minY) / oldH : 0.5
                let mapped = CGPoint(
                    x: newBox.minX + relX * newBox.width,
                    y: newBox.minY + relY * newBox.height
                )
                return normalizedPoint(fromCanvas: mapped, in: selection, clamp: false)
            }
            updated.pointsNormalized = scaledPoints
            if let first = scaledPoints.first, let last = scaledPoints.last {
                updated.startNormalized = first
                updated.endNormalized = last
            }
        }

        return updated
    }

    /// Re-projects annotations from `oldSelection` into `newSelection` while preserving their exact
    /// visual screen positions when the user enlarges or shrinks the screenshot crop frame.
    public static func remappedAnnotations(
        _ annotations: [AnnotationElement],
        from oldSelection: CGRect,
        to newSelection: CGRect
    ) -> [AnnotationElement] {
        guard oldSelection.width > 1, oldSelection.height > 1,
              newSelection.width > 1, newSelection.height > 1 else {
            return annotations
        }

        func remapPoint(_ norm: CGPoint) -> CGPoint {
            let screenPt = canvasPoint(fromNormalized: norm, in: oldSelection)
            return normalizedPoint(fromCanvas: screenPt, in: newSelection, clamp: false)
        }

        return annotations.map { item in
            var copy = item
            copy.startNormalized = remapPoint(item.startNormalized)
            copy.endNormalized = remapPoint(item.endNormalized)
            if !item.pointsNormalized.isEmpty {
                copy.pointsNormalized = item.pointsNormalized.map(remapPoint)
            }
            return copy
        }
    }

    /// Returns whether an annotation's normalized geometry intersects the `[0, 1] x [0, 1]` selection area.
    public static func intersectsSelection(_ item: AnnotationElement, selectionSize: CGSize) -> Bool {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        switch item.tool {
        case .none:
            return false
        case .mosaic:
            let r = CGRect(
                x: min(item.startNormalized.x, item.endNormalized.x),
                y: min(item.startNormalized.y, item.endNormalized.y),
                width: abs(item.endNormalized.x - item.startNormalized.x),
                height: abs(item.endNormalized.y - item.startNormalized.y)
            ).intersection(unit)
            guard !r.isNull else { return false }
            return (r.width * selectionSize.width >= 2.0) && (r.height * selectionSize.height >= 2.0)
        case .rectangle, .ellipse, .arrow, .line:
            let r = CGRect(
                x: min(item.startNormalized.x, item.endNormalized.x),
                y: min(item.startNormalized.y, item.endNormalized.y),
                width: max(0.001, abs(item.endNormalized.x - item.startNormalized.x)),
                height: max(0.001, abs(item.endNormalized.y - item.startNormalized.y))
            )
            return r.intersects(unit)
        case .pen, .highlighter:
            return item.pointsNormalized.contains { unit.insetBy(dx: -0.05, dy: -0.05).contains($0) }
        case .emoji, .number:
            let canvas = CGRect(origin: .zero, size: selectionSize)
            return boundingBox(of: item, in: canvas).intersects(canvas)
        case .text:
            let canvas = CGRect(origin: .zero, size: selectionSize)
            let box = boundingBox(of: item, in: canvas)
            return box.insetBy(dx: -8, dy: -8).intersects(canvas)
        }
    }

    // MARK: - Private Math Helpers

    /// Clamps a normalized translation delta so elements inside `[0, 1]` stay inside `[0, 1]`,
    /// while elements that already overhang `[0, 1]` (after shrinking a crop box) never teleport on a small drag/nudge.
    private static func clampedTranslationDelta(_ rawDelta: CGFloat, minCoord: CGFloat, maxCoord: CGFloat) -> CGFloat {
        let lower: CGFloat
        let upper: CGFloat
        if (maxCoord - minCoord) > 1.0 {
            lower = min(0.0, 1.0 - maxCoord)
            upper = max(0.0, -minCoord)
        } else {
            lower = min(0.0, -minCoord)
            upper = max(0.0, 1.0 - maxCoord)
        }
        return min(max(rawDelta, lower), upper)
    }

    private static func applyRectHandleResize(
        handle: AnnotationHandle,
        initial: CGRect,
        to pt: CGPoint,
        bounds: CGRect,
        minDim: CGFloat
    ) -> CGRect {
        var minX = initial.minX
        var maxX = initial.maxX
        var minY = initial.minY
        var maxY = initial.maxY

        switch handle {
        case .left:
            minX = min(max(bounds.minX, pt.x), maxX - minDim)
        case .right:
            maxX = max(min(bounds.maxX, pt.x), minX + minDim)
        case .bottom:
            minY = min(max(bounds.minY, pt.y), maxY - minDim)
        case .top:
            maxY = max(min(bounds.maxY, pt.y), minY + minDim)
        case .topLeft:
            minX = min(max(bounds.minX, pt.x), maxX - minDim)
            maxY = max(min(bounds.maxY, pt.y), minY + minDim)
        case .topRight:
            maxX = max(min(bounds.maxX, pt.x), minX + minDim)
            maxY = max(min(bounds.maxY, pt.y), minY + minDim)
        case .bottomLeft:
            minX = min(max(bounds.minX, pt.x), maxX - minDim)
            minY = min(max(bounds.minY, pt.y), maxY - minDim)
        case .bottomRight:
            maxX = max(min(bounds.maxX, pt.x), minX + minDim)
            minY = min(max(bounds.minY, pt.y), maxY - minDim)
        case .startPoint, .endPoint:
            break
        }
        return CGRect(x: minX, y: minY, width: max(minDim, maxX - minX), height: max(minDim, maxY - minY))
    }

    private static func cornerPoint(of handle: AnnotationHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        default: return CGPoint(x: rect.maxX, y: rect.maxY)
        }
    }

    private static func oppositeCorner(of handle: AnnotationHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.maxX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.minX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottomRight: return CGPoint(x: rect.minX, y: rect.maxY)
        default: return CGPoint(x: rect.minX, y: rect.minY)
        }
    }

    public static func distanceFromPoint(_ p: CGPoint, toSegment seg: (CGPoint, CGPoint)) -> CGFloat {
        let vx = seg.1.x - seg.0.x
        let vy = seg.1.y - seg.0.y
        let wx = p.x - seg.0.x
        let wy = p.y - seg.0.y
        let lenSq = vx * vx + vy * vy
        guard lenSq > 1e-6 else { return hypot(wx, wy) }
        let t = min(1.0, max(0.0, (wx * vx + wy * vy) / lenSq))
        let projX = seg.0.x + t * vx
        let projY = seg.0.y + t * vy
        return hypot(p.x - projX, p.y - projY)
    }
}
