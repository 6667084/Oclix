import AppKit
import CoreImage
import Foundation

public enum AnnotationTool: String, CaseIterable, Sendable {
    case none
    case rectangle
    case arrow
    case mosaic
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
    /// Composites rectangles, arrows, and real CoreImage pixelate mosaics onto a cropped CGImage.
    public static func renderComposite(
        baseImage: CGImage,
        annotations: [AnnotationElement]
    ) -> CGImage {
        guard !annotations.isEmpty else { return baseImage }

        let width = baseImage.width
        let height = baseImage.height
        let colorSpace = baseImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return baseImage
        }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(baseImage, in: fullRect)

        // Precompute pixelated copy once if any mosaic strokes exist
        let mosaicSource: CGImage? = annotations.contains(where: { $0.tool == .mosaic })
            ? makePixelatedImage(from: baseImage, pixelScale: max(12, Double(min(width, height)) / 36.0))
            : nil

        let scaleFactor = max(1.0, CGFloat(width) / 600.0)

        for item in annotations {
            let p1 = CGPoint(x: item.startNormalized.x * CGFloat(width), y: item.startNormalized.y * CGFloat(height))
            let p2 = CGPoint(x: item.endNormalized.x * CGFloat(width), y: item.endNormalized.y * CGFloat(height))
            let rect = CGRect(
                x: min(p1.x, p2.x),
                y: min(p1.y, p2.y),
                width: abs(p2.x - p1.x),
                height: abs(p2.y - p1.y)
            )

            switch item.tool {
            case .none:
                break
            case .mosaic:
                if let mosaicImg = mosaicSource, rect.width > 2, rect.height > 2 {
                    ctx.saveGState()
                    ctx.clip(to: rect)
                    ctx.draw(mosaicImg, in: fullRect)
                    ctx.restoreGState()
                }
            case .rectangle:
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.systemRed.cgColor)
                ctx.setLineWidth(item.lineWidth * scaleFactor)
                ctx.setLineJoin(.round)
                ctx.stroke(rect)
                ctx.restoreGState()
            case .arrow:
                drawArrow(in: ctx, from: p1, to: p2, lineWidth: item.lineWidth * scaleFactor)
            }
        }

        return ctx.makeImage() ?? baseImage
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
        ctx.setStrokeColor(NSColor.systemRed.cgColor)
        ctx.setFillColor(NSColor.systemRed.cgColor)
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

    private static func makePixelatedImage(from cgImage: CGImage, pixelScale: Double) -> CGImage? {
        let ciImage = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(pixelScale, forKey: kCIInputScaleKey)
        guard let output = filter.outputImage else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(output, from: ciImage.extent)
    }
}
