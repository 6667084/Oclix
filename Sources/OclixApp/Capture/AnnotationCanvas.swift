import AppKit
import Foundation

public enum AnnotationTool: String, CaseIterable, Sendable {
    case none
    case rectangle
    case arrow
    case mosaic
}

public enum AnnotationRenderError: LocalizedError, Sendable {
    case contextCreationFailed
    case redactionFailed
    case imageExportFailed

    public var errorDescription: String? {
        switch self {
        case .contextCreationFailed:
            return "Failed to initialize graphics context for image compositing."
        case .redactionFailed:
            return "Privacy redaction rendering failed; export aborted."
        case .imageExportFailed:
            return "Failed to produce composited screenshot image."
        }
    }
}

public struct AnnotationElement: Identifiable, Sendable {
    public let id: UUID
    public let tool: AnnotationTool
    /// Coordinates normalized in [0, 1] relative to the selected screenshot region (AppKit bottom-left origin).
    public var startNormalized: CGPoint
    public var endNormalized: CGPoint
    public var strokeHex: String
    public var lineWidth: CGFloat

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        startNormalized: CGPoint,
        endNormalized: CGPoint,
        strokeHex: String = "#FF3B30",
        lineWidth: CGFloat = 3.0
    ) {
        self.id = id
        self.tool = tool
        self.startNormalized = startNormalized
        self.endNormalized = endNormalized
        self.strokeHex = strokeHex
        self.lineWidth = lineWidth
    }
}

public enum AnnotationRenderer {
    /// Renders ONLY privacy redactions (`.mosaic`) as 100% opaque solid blocks (zero derived pixels)
    /// so redacted content can NEVER leak into Vision OCR or online translation engines.
    public static func renderPrivacyRedactedOnly(
        baseImage: CGImage,
        annotations: [AnnotationElement]
    ) throws -> CGImage {
        let redactions = annotations.filter { $0.tool == .mosaic }
        guard !redactions.isEmpty else { return baseImage }

        let (ctx, width, height) = try makeSafeRGBContext(width: baseImage.width, height: baseImage.height)
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(baseImage, in: fullRect)

        for item in redactions {
            let rect = try outwardRedactionPixelRect(for: item, width: width, height: height)
            drawOpaqueRedactionBlock(in: ctx, rect: rect)
        }

        guard let result = ctx.makeImage() else {
            throw AnnotationRenderError.redactionFailed
        }
        return result
    }

    /// Composites rectangles, arrows, and 100% irreversible opaque solid privacy redactions onto a cropped CGImage.
    /// NEVER retains pixelated original-image data in redacted regions, NEVER skips degenerate redactions silently,
    /// and NEVER silently falls back to the unredacted base image if compositing fails.
    public static func renderComposite(
        baseImage: CGImage,
        annotations: [AnnotationElement]
    ) throws -> CGImage {
        guard !annotations.isEmpty else { return baseImage }

        let (ctx, width, height) = try makeSafeRGBContext(width: baseImage.width, height: baseImage.height)
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(baseImage, in: fullRect)

        let hasRedaction = annotations.contains(where: { $0.tool == .mosaic })
        let scaleFactor = max(1.0, CGFloat(width) / 600.0)

        for item in annotations {
            let p1 = CGPoint(x: item.startNormalized.x * CGFloat(width), y: item.startNormalized.y * CGFloat(height))
            let p2 = CGPoint(x: item.endNormalized.x * CGFloat(width), y: item.endNormalized.y * CGFloat(height))

            switch item.tool {
            case .none:
                break
            case .mosaic:
                let rect = try outwardRedactionPixelRect(for: item, width: width, height: height)
                drawOpaqueRedactionBlock(in: ctx, rect: rect)
            case .rectangle:
                let rect = pixelRect(for: item, width: width, height: height)
                ctx.saveGState()
                ctx.setStrokeColor(CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0))
                ctx.setLineWidth(item.lineWidth * scaleFactor)
                ctx.setLineJoin(.round)
                ctx.stroke(rect)
                ctx.restoreGState()
            case .arrow:
                drawArrow(in: ctx, from: p1, to: p2, lineWidth: item.lineWidth * scaleFactor)
            }
        }

        guard let output = ctx.makeImage() else {
            throw hasRedaction ? AnnotationRenderError.redactionFailed : AnnotationRenderError.imageExportFailed
        }
        return output
    }

    private static func drawOpaqueRedactionBlock(in ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        // Pure opaque solid fill with zero sampling from original pixels (completely irreversible)
        ctx.setBlendMode(.copy)
        ctx.setFillColor(CGColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1.0))
        ctx.fill(rect)
        ctx.restoreGState()
    }

    /// Rounds privacy redaction boundaries strictly OUTWARD to whole pixel edges so anti-aliased fringes
    /// cannot leak outside the redaction box; throws on degenerate `<= 1px` regions instead of skipping silently.
    public static func outwardRedactionPixelRect(for item: AnnotationElement, width: Int, height: Int) throws -> CGRect {
        let x1 = item.startNormalized.x * CGFloat(width)
        let x2 = item.endNormalized.x * CGFloat(width)
        let y1 = item.startNormalized.y * CGFloat(height)
        let y2 = item.endNormalized.y * CGFloat(height)

        let minX = max(0, floor(min(x1, x2)))
        let maxX = min(CGFloat(width), ceil(max(x1, x2)))
        let minY = max(0, floor(min(y1, y2)))
        let maxY = min(CGFloat(height), ceil(max(y1, y2)))

        let w = maxX - minX
        let h = maxY - minY
        guard w >= 2, h >= 2 else {
            throw AnnotationRenderError.redactionFailed
        }
        return CGRect(x: minX, y: minY, width: w, height: h)
    }

    public static func drawArrow(in ctx: CGContext, from start: CGPoint, to end: CGPoint, lineWidth: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 4 else { return }

        let angle = atan2(dy, dx)
        let headLength = max(14, lineWidth * 4.5)
        let headAngle: CGFloat = .pi / 6.5

        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.65),
            y: end.y - sin(angle) * (headLength * 0.65)
        )

        ctx.saveGState()
        let red = CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0)
        ctx.setStrokeColor(red)
        ctx.setFillColor(red)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)

        ctx.beginPath()
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let leftWing = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let rightWing = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )

        ctx.beginPath()
        ctx.move(to: end)
        ctx.addLine(to: leftWing)
        ctx.addLine(to: rightWing)
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func makeSafeRGBContext(width: Int, height: Int) throws -> (CGContext, Int, Int) {
        guard width > 0, height > 0 else {
            throw AnnotationRenderError.contextCreationFailed
        }
        // Always use standard 8-bit sRGB color space so HDR/DisplayP3/10-bit captures never return a nil CGContext
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AnnotationRenderError.contextCreationFailed
        }
        return (ctx, width, height)
    }

    private static func pixelRect(for item: AnnotationElement, width: Int, height: Int) -> CGRect {
        let p1 = CGPoint(x: item.startNormalized.x * CGFloat(width), y: item.startNormalized.y * CGFloat(height))
        let p2 = CGPoint(x: item.endNormalized.x * CGFloat(width), y: item.endNormalized.y * CGFloat(height))
        return CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }
}
