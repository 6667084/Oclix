import AppKit
import CoreImage
import CoreText
import Foundation
import OclixCore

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

public enum AnnotationRenderer {
    // CIContext is documented by Apple as thread-safe for concurrent rendering
    nonisolated(unsafe) private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public static let colorPresets: [String] = [
        "#FF3B30", // Red
        "#FF9500", // Orange
        "#FFCC00", // Yellow
        "#34C759", // Green
        "#007AFF", // Blue
        "#AF52DE", // Purple
        "#FFFFFF", // White
        "#1C1C1E"  // Near-Black
    ]

    public static let emojiPresets: [String] = [
        "😀", "😂", "😍", "🤔", "😎", "😭",
        "👍", "👎", "👏", "🙏", "👌", "✍️",
        "🔥", "✨", "⭐", "❤️", "💡", "📌",
        "✅", "❌", "⚠️", "🚀", "👀", "🎉"
    ]

    public static func cgColor(fromHex hex: String, alpha: CGFloat = 1.0) -> CGColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&rgb) else {
            return CGColor(srgbRed: 1.0, green: 0.23, blue: 0.19, alpha: alpha)
        }
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    public static func color(fromHex hex: String, alpha: CGFloat = 1.0) -> NSColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&rgb) else {
            return NSColor(red: 1.0, green: 0.23, blue: 0.19, alpha: alpha)
        }
        let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgb & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    /// Thread-safe CoreText font resolution safe to call both on MainActor (live preview) and off-main (export).
    public static func resolveCTFont(family: String, size: CGFloat, bold: Bool = false) -> CTFont {
        let clampedSize = max(8, size)
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: trimmed as CFString]
            let desc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
            let candidate = CTFontCreateWithFontDescriptor(desc, clampedSize, nil)
            let resolvedFamily = CTFontCopyFamilyName(candidate) as String
            if resolvedFamily.caseInsensitiveCompare(trimmed) == .orderedSame {
                return candidate
            }
            let byName = CTFontCreateWithName(trimmed as CFString, clampedSize, nil)
            let resolvedName = CTFontCopyPostScriptName(byName) as String
            if !resolvedName.isEmpty {
                return byName
            }
        }
        if let uiFont = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, clampedSize, nil) {
            return uiFont
        }
        return CTFontCreateWithName("HelveticaNeue" as CFString, clampedSize, nil)
    }

    public static func resolveFont(family: String, size: CGFloat, weight: NSFont.Weight = .medium) -> NSFont {
        let bold = (weight.rawValue >= NSFont.Weight.semibold.rawValue)
        return resolveCTFont(family: family, size: size, bold: bold) as NSFont
    }

    public static func textAttributes(
        for item: AnnotationElement,
        pixelScale: CGFloat
    ) -> [NSAttributedString.Key: Any] {
        let font = resolveFont(family: item.fontFamily, size: item.fontSize * pixelScale, weight: .semibold)
        let color = color(fromHex: item.strokeHex)
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -1 * pixelScale)
        shadow.shadowBlurRadius = 2.0 * pixelScale
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)

        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .shadow: shadow
        ]
        if item.isUnderlined {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            attrs[.underlineColor] = color
        }
        return attrs
    }

    /// Computes the exact single-line CoreText line height used by `drawCoreText` and `measureTextSize`.
    public static func singleLineHeight(family: String, size: CGFloat, pixelScale: CGFloat = 1.0) -> CGFloat {
        let font = resolveCTFont(family: family, size: size * pixelScale, bold: true)
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let leading = CTFontGetLeading(font)
        return max(CTFontGetSize(font) * 1.15, ascent + descent + leading)
    }

    /// Measures the exact typographic bounding size for a `.text` annotation using CoreText,
    /// matching `drawCoreText` line-height and glyph advance metrics.
    public static func measureTextSize(for item: AnnotationElement, pixelScale: CGFloat = 1.0) -> CGSize {
        guard item.tool == .text, !item.text.isEmpty else { return .zero }
        let font = resolveCTFont(family: item.fontFamily, size: item.fontSize * pixelScale, bold: true)
        let lines = item.text.components(separatedBy: .newlines)
        let attrs: [CFString: Any] = [kCTFontAttributeName: font]
        var maxWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        for lineText in lines {
            let cfAttr = CFAttributedStringCreate(nil, lineText as CFString, attrs as CFDictionary)
            guard let cfAttr else { continue }
            let ctLine = CTLineCreateWithAttributedString(cfAttr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
            let lh = max(CTFontGetSize(font) * 1.15, ascent + descent + leading)
            maxWidth = max(maxWidth, w)
            totalHeight += lh
        }
        return CGSize(width: max(12.0, maxWidth), height: max(14.0, totalHeight))
    }

    /// Renders ONLY privacy redactions (`.mosaic`) as 100% opaque solid blocks (zero derived pixels)
    /// so redacted content can NEVER leak into Vision OCR or online translation engines.
    public static func renderPrivacyRedactedOnly(
        baseImage: CGImage,
        annotations: [AnnotationElement]
    ) throws -> CGImage {
        let imageSize = CGSize(width: baseImage.width, height: baseImage.height)
        let redactions = annotations.filter {
            $0.tool == .mosaic && AnnotationGeometry.intersectsSelection($0, selectionSize: imageSize)
        }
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

    /// Composites all screenshot annotations (shapes, pen, highlighter, text with system font & underline,
    /// emojis, sequence badges, and mosaic/blur/privacy redactions) onto a cropped CGImage.
    public static func renderComposite(
        baseImage: CGImage,
        annotations: [AnnotationElement],
        logicalSelectionSize: CGSize? = nil
    ) throws -> CGImage {
        let imageSize = CGSize(width: baseImage.width, height: baseImage.height)
        let visibleAnnotations = annotations.filter { AnnotationGeometry.intersectsSelection($0, selectionSize: imageSize) }
        guard !visibleAnnotations.isEmpty else { return baseImage }

        let (ctx, width, height) = try makeSafeRGBContext(width: baseImage.width, height: baseImage.height)
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.draw(baseImage, in: fullRect)

        let hasPrivacyRedaction = visibleAnnotations.contains(where: { $0.tool == .mosaic && $0.mosaicStyle == .solidPrivacy })
        let pixelScale: CGFloat
        if let logical = logicalSelectionSize, logical.width > 1 {
            pixelScale = max(1.0, CGFloat(width) / logical.width)
        } else {
            pixelScale = max(1.0, CGFloat(width) / 600.0)
        }

        for item in visibleAnnotations {
            try drawElement(
                item,
                in: ctx,
                canvasRect: fullRect,
                baseImage: baseImage,
                pixelScale: pixelScale,
                strictPrivacyRedaction: true
            )
        }

        guard let output = ctx.makeImage() else {
            throw hasPrivacyRedaction ? AnnotationRenderError.redactionFailed : AnnotationRenderError.imageExportFailed
        }
        return output
    }

    /// Draws an annotation element inside either an offscreen pixel CGContext (export) or live NSView CGContext (preview).
    public static func drawElement(
        _ item: AnnotationElement,
        in ctx: CGContext,
        canvasRect: CGRect,
        baseImage: CGImage?,
        pixelScale: CGFloat,
        strictPrivacyRedaction: Bool
    ) throws {
        let p1 = CGPoint(
            x: canvasRect.minX + item.startNormalized.x * canvasRect.width,
            y: canvasRect.minY + item.startNormalized.y * canvasRect.height
        )
        let p2 = CGPoint(
            x: canvasRect.minX + item.endNormalized.x * canvasRect.width,
            y: canvasRect.minY + item.endNormalized.y * canvasRect.height
        )
        let rect = CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
        let strokeColor = cgColor(fromHex: item.strokeHex)
        let lw = max(1.0, item.lineWidth * pixelScale)

        switch item.tool {
        case .none:
            break

        case .mosaic:
            switch item.mosaicStyle {
            case .solidPrivacy:
                if strictPrivacyRedaction {
                    let redactionRect = try outwardRedactionPixelRect(
                        for: item,
                        width: Int(canvasRect.width),
                        height: Int(canvasRect.height)
                    )
                    drawOpaqueRedactionBlock(in: ctx, rect: redactionRect)
                } else {
                    ctx.saveGState()
                    ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 1.0))
                    ctx.fill(rect)
                    ctx.setStrokeColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.75))
                    ctx.setLineDash(phase: 0, lengths: [4, 4])
                    ctx.stroke(rect)
                    ctx.restoreGState()
                }

            case .pixelate:
                let clippedNorm = normalizedRect(for: item).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                guard !clippedNorm.isNull, !clippedNorm.isEmpty else { return }
                let visibleRect = CGRect(
                    x: canvasRect.minX + clippedNorm.minX * canvasRect.width,
                    y: canvasRect.minY + clippedNorm.minY * canvasRect.height,
                    width: clippedNorm.width * canvasRect.width,
                    height: clippedNorm.height * canvasRect.height
                )
                guard visibleRect.width >= 2, visibleRect.height >= 2 else {
                    if strictPrivacyRedaction { throw AnnotationRenderError.redactionFailed }
                    return
                }
                if let base = baseImage,
                   let filtered = makeFilteredRegion(
                    baseImage: base,
                    normalizedRect: clippedNorm,
                    style: .pixelate,
                    intensity: max(6.0, item.mosaicBlockSize * pixelScale)
                   ) {
                    let drawRect = CGRect(
                        x: canvasRect.minX + filtered.normalizedRect.minX * canvasRect.width,
                        y: canvasRect.minY + filtered.normalizedRect.minY * canvasRect.height,
                        width: filtered.normalizedRect.width * canvasRect.width,
                        height: filtered.normalizedRect.height * canvasRect.height
                    )
                    ctx.saveGState()
                    ctx.interpolationQuality = .none
                    ctx.draw(filtered.image, in: drawRect)
                    ctx.restoreGState()
                } else {
                    drawCheckerboardFallback(in: ctx, rect: visibleRect, cellSize: max(6, item.mosaicBlockSize * pixelScale * 0.6))
                }

            case .blur:
                let clippedNorm = normalizedRect(for: item).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                guard !clippedNorm.isNull, !clippedNorm.isEmpty else { return }
                let visibleRect = CGRect(
                    x: canvasRect.minX + clippedNorm.minX * canvasRect.width,
                    y: canvasRect.minY + clippedNorm.minY * canvasRect.height,
                    width: clippedNorm.width * canvasRect.width,
                    height: clippedNorm.height * canvasRect.height
                )
                guard visibleRect.width >= 2, visibleRect.height >= 2 else {
                    if strictPrivacyRedaction { throw AnnotationRenderError.redactionFailed }
                    return
                }
                if let base = baseImage,
                   let filtered = makeFilteredRegion(
                    baseImage: base,
                    normalizedRect: clippedNorm,
                    style: .blur,
                    intensity: max(6.0, item.mosaicBlockSize * pixelScale * 0.9)
                   ) {
                    let drawRect = CGRect(
                        x: canvasRect.minX + filtered.normalizedRect.minX * canvasRect.width,
                        y: canvasRect.minY + filtered.normalizedRect.minY * canvasRect.height,
                        width: filtered.normalizedRect.width * canvasRect.width,
                        height: filtered.normalizedRect.height * canvasRect.height
                    )
                    ctx.saveGState()
                    ctx.draw(filtered.image, in: drawRect)
                    ctx.restoreGState()
                } else {
                    ctx.saveGState()
                    ctx.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 0.65))
                    ctx.fill(visibleRect)
                    ctx.restoreGState()
                }
            }

        case .rectangle:
            ctx.saveGState()
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(lw)
            ctx.setLineJoin(.round)
            ctx.stroke(rect)
            ctx.restoreGState()

        case .ellipse:
            ctx.saveGState()
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(lw)
            ctx.strokeEllipse(in: rect)
            ctx.restoreGState()

        case .line:
            ctx.saveGState()
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(lw)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()
            ctx.restoreGState()

        case .arrow:
            drawArrow(in: ctx, from: p1, to: p2, lineWidth: lw, color: strokeColor)

        case .pen:
            let pts = item.pointsNormalized.map {
                CGPoint(
                    x: canvasRect.minX + $0.x * canvasRect.width,
                    y: canvasRect.minY + $0.y * canvasRect.height
                )
            }
            drawSmoothStroke(in: ctx, points: pts, color: strokeColor, lineWidth: lw)

        case .highlighter:
            let pts = item.pointsNormalized.map {
                CGPoint(
                    x: canvasRect.minX + $0.x * canvasRect.width,
                    y: canvasRect.minY + $0.y * canvasRect.height
                )
            }
            let hiColor = cgColor(fromHex: item.strokeHex, alpha: 0.36)
            drawSmoothStroke(in: ctx, points: pts, color: hiColor, lineWidth: max(12.0 * pixelScale, lw * 4.2))

        case .number:
            let radius = AnnotationGeometry.numberBadgeRadius(for: item) * pixelScale
            let circleRect = CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
            ctx.saveGState()
            ctx.setFillColor(strokeColor)
            ctx.fillEllipse(in: circleRect)
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.setLineWidth(max(1.5, 1.8 * pixelScale))
            ctx.strokeEllipse(in: circleRect)
            ctx.restoreGState()

            let labelColor = item.strokeHex.uppercased() == "#FFFFFF"
                ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
                : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            let font = resolveCTFont(family: "", size: radius * 1.15, bold: true)
            drawCoreText(
                "\(item.sequenceNumber)",
                at: p1,
                font: font,
                color: labelColor,
                underlined: false,
                shadowScale: 0,
                centered: true,
                in: ctx
            )

        case .text:
            let trimmed = item.text
            guard !trimmed.isEmpty else { return }
            let font = resolveCTFont(family: item.fontFamily, size: item.fontSize * pixelScale, bold: true)
            drawCoreText(
                trimmed,
                at: p1,
                font: font,
                color: strokeColor,
                underlined: item.isUnderlined,
                shadowScale: pixelScale,
                centered: false,
                in: ctx
            )

        case .emoji:
            let emojiStr = item.text
            guard !emojiStr.isEmpty else { return }
            let font = resolveCTFont(family: "Apple Color Emoji", size: max(14, item.fontSize * pixelScale), bold: false)
            drawCoreText(
                emojiStr,
                at: p1,
                font: font,
                color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                underlined: false,
                shadowScale: 0,
                centered: true,
                in: ctx
            )
        }
    }

    /// 100% thread-safe CoreText renderer (zero `NSGraphicsContext` / `NSString.draw` main-thread mutations).
    private static func drawCoreText(
        _ text: String,
        at point: CGPoint,
        font: CTFont,
        color: CGColor,
        underlined: Bool,
        shadowScale: CGFloat,
        centered: Bool,
        in ctx: CGContext
    ) {
        let lines = text.components(separatedBy: .newlines)
        guard !lines.isEmpty else { return }

        var attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        if underlined {
            attrs[kCTUnderlineStyleAttributeName] = CTUnderlineStyle.single.rawValue
            attrs[kCTUnderlineColorAttributeName] = color
        }

        ctx.saveGState()
        ctx.textMatrix = .identity
        if shadowScale > 0 {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -1 * shadowScale),
                blur: 2.0 * shadowScale,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45)
            )
        }

        var cursorY = point.y
        for (idx, lineText) in lines.enumerated() {
            let cfAttr = CFAttributedStringCreate(nil, lineText as CFString, attrs as CFDictionary)
            guard let cfAttr else { continue }
            let ctLine = CTLineCreateWithAttributedString(cfAttr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
            let lineHeight = max(CTFontGetSize(font) * 1.15, ascent + descent + leading)

            let xPos: CGFloat
            let baselineY: CGFloat
            if centered {
                xPos = point.x - width * 0.5
                baselineY = point.y - (ascent - descent) * 0.5 - CGFloat(idx) * lineHeight
            } else {
                xPos = point.x
                baselineY = (idx == 0) ? (cursorY + descent) : (cursorY - lineHeight + descent)
                cursorY = baselineY - descent
            }

            ctx.textPosition = CGPoint(x: xPos, y: baselineY)
            CTLineDraw(ctLine, ctx)
        }

        ctx.restoreGState()
    }

    private static func drawSmoothStroke(
        in ctx: CGContext,
        points: [CGPoint],
        color: CGColor,
        lineWidth: CGFloat
    ) {
        guard !points.isEmpty else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if points.count == 1 {
            let r = lineWidth / 2
            ctx.fillEllipse(in: CGRect(x: points[0].x - r, y: points[0].y - r, width: r * 2, height: r * 2))
            ctx.restoreGState()
            return
        }

        ctx.beginPath()
        ctx.move(to: points[0])
        if points.count == 2 {
            ctx.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(
                    x: (points[i].x + points[i + 1].x) * 0.5,
                    y: (points[i].y + points[i + 1].y) * 0.5
                )
                ctx.addQuadCurve(to: mid, control: points[i])
            }
            if let last = points.last {
                ctx.addLine(to: last)
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func normalizedRect(for item: AnnotationElement) -> CGRect {
        CGRect(
            x: min(item.startNormalized.x, item.endNormalized.x),
            y: min(item.startNormalized.y, item.endNormalized.y),
            width: abs(item.endNormalized.x - item.startNormalized.x),
            height: abs(item.endNormalized.y - item.startNormalized.y)
        )
    }

    private static func makeFilteredRegion(
        baseImage: CGImage,
        normalizedRect: CGRect,
        style: MosaicStyle,
        intensity: CGFloat
    ) -> (image: CGImage, normalizedRect: CGRect)? {
        let imgW = CGFloat(baseImage.width)
        let imgH = CGFloat(baseImage.height)
        guard imgW >= 2, imgH >= 2 else { return nil }
        // CGImage.cropping uses TOP-LEFT origin; normalizedRect uses AppKit BOTTOM-LEFT origin
        let topLeftCrop = CGRect(
            x: floor(normalizedRect.minX * imgW),
            y: floor((1.0 - normalizedRect.maxY) * imgH),
            width: ceil(normalizedRect.width * imgW),
            height: ceil(normalizedRect.height * imgH)
        ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))

        guard !topLeftCrop.isNull, topLeftCrop.width >= 2, topLeftCrop.height >= 2,
              let cropped = baseImage.cropping(to: topLeftCrop) else {
            return nil
        }

        let exactNormalized = CGRect(
            x: topLeftCrop.minX / imgW,
            y: (imgH - topLeftCrop.maxY) / imgH,
            width: topLeftCrop.width / imgW,
            height: topLeftCrop.height / imgH
        )

        let ciInput = CIImage(cgImage: cropped)
        let extent = ciInput.extent
        let output: CIImage?

        switch style {
        case .pixelate:
            let filter = CIFilter(name: "CIPixellate")
            filter?.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter?.setValue(max(4.0, intensity), forKey: kCIInputScaleKey)
            filter?.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
            output = filter?.outputImage?.cropped(to: extent)
        case .blur:
            let filter = CIFilter(name: "CIGaussianBlur")
            filter?.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
            filter?.setValue(max(4.0, intensity), forKey: kCIInputRadiusKey)
            output = filter?.outputImage?.cropped(to: extent)
        case .solidPrivacy:
            return nil
        }

        guard let finalCI = output, let rendered = ciContext.createCGImage(finalCI, from: extent) else {
            return nil
        }
        return (rendered, exactNormalized)
    }

    private static func drawCheckerboardFallback(in ctx: CGContext, rect: CGRect, cellSize: CGFloat) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let step = max(6, cellSize)
        var row = 0
        var y = rect.minY
        while y < rect.maxY {
            var col = 0
            var x = rect.minX
            while x < rect.maxX {
                let isLight = (row + col) % 2 == 0
                ctx.setFillColor(
                    isLight
                        ? CGColor(srgbRed: 0.72, green: 0.72, blue: 0.72, alpha: 0.88)
                        : CGColor(srgbRed: 0.42, green: 0.42, blue: 0.42, alpha: 0.88)
                )
                ctx.fill(CGRect(x: x, y: y, width: step, height: step))
                x += step
                col += 1
            }
            y += step
            row += 1
        }
        ctx.restoreGState()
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

    public static func drawArrow(
        in ctx: CGContext,
        from start: CGPoint,
        to end: CGPoint,
        lineWidth: CGFloat,
        color: CGColor = CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 1.0)
    ) {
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
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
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
}
