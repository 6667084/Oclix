#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

let fm = FileManager.default
let rootDir = URL(fileURLWithPath: fm.currentDirectoryPath)
let assetsDir = rootDir.appendingPathComponent("Resources/Assets", isDirectory: true)
let iconsetDir = assetsDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

try? fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> NSBitmapImageRep {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // macOS HIG icon inset (~9.7% margin for drop-shadow breathing room)
    let inset = s * 0.092
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = cardRect.width * 0.228

    // Soft outer shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.04, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    let bgPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.addPath(bgPath)
    ctx.setFillColor(NSColor(red: 0.08, green: 0.16, blue: 0.42, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip inside macOS squircle background
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(red: 0.06, green: 0.14, blue: 0.38, alpha: 1).cgColor,
        NSColor(red: 0.11, green: 0.34, blue: 0.82, alpha: 1).cgColor,
        NSColor(red: 0.04, green: 0.72, blue: 0.84, alpha: 1).cgColor
    ] as CFArray
    let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: cardRect.minX, y: cardRect.minY),
        end: CGPoint(x: cardRect.maxX, y: cardRect.maxY),
        options: []
    )

    // Subtle upper-left glass glow
    let glowColors = [
        NSColor.white.withAlphaComponent(0.28).cgColor,
        NSColor.white.withAlphaComponent(0.0).cgColor
    ] as CFArray
    let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: CGPoint(x: cardRect.minX + cardRect.width * 0.28, y: cardRect.maxY - cardRect.height * 0.22),
        startRadius: 0,
        endCenter: CGPoint(x: cardRect.minX + cardRect.width * 0.28, y: cardRect.maxY - cardRect.height * 0.22),
        endRadius: cardRect.width * 0.65,
        options: []
    )

    // Viewfinder corner brackets (OCR & Capture motif)
    let vfInset = cardRect.width * 0.155
    let vfRect = cardRect.insetBy(dx: vfInset, dy: vfInset)
    let arm = vfRect.width * 0.18
    ctx.saveGState()
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
    ctx.setLineWidth(s * 0.022)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Top-left
    ctx.move(to: CGPoint(x: vfRect.minX, y: vfRect.maxY - arm))
    ctx.addLine(to: CGPoint(x: vfRect.minX, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.minX + arm, y: vfRect.maxY))
    // Top-right
    ctx.move(to: CGPoint(x: vfRect.maxX - arm, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.maxY))
    ctx.addLine(to: CGPoint(x: vfRect.maxX, y: vfRect.maxY - arm))
    // Bottom-left
    ctx.move(to: CGPoint(x: vfRect.minX, y: vfRect.minY + arm))
    ctx.addLine(to: CGPoint(x: vfRect.minX, y: vfRect.minY))
    ctx.addLine(to: CGPoint(x: vfRect.minX + arm, y: vfRect.minY))
    ctx.strokePath()
    ctx.restoreGState()

    // Oculus (Optical Eye Lens) centered slightly upper-left
    let eyeCenter = CGPoint(x: s * 0.46, y: s * 0.54)
    let eyeRx = s * 0.22
    let eyeRy = s * 0.135

    ctx.saveGState()
    let eyePath = CGMutablePath()
    eyePath.move(to: CGPoint(x: eyeCenter.x - eyeRx, y: eyeCenter.y))
    eyePath.addQuadCurve(
        to: CGPoint(x: eyeCenter.x + eyeRx, y: eyeCenter.y),
        control: CGPoint(x: eyeCenter.x, y: eyeCenter.y + eyeRy * 1.95)
    )
    eyePath.addQuadCurve(
        to: CGPoint(x: eyeCenter.x - eyeRx, y: eyeCenter.y),
        control: CGPoint(x: eyeCenter.x, y: eyeCenter.y - eyeRy * 1.95)
    )
    eyePath.closeSubpath()

    ctx.setFillColor(NSColor.white.withAlphaComponent(0.18).cgColor)
    ctx.addPath(eyePath)
    ctx.fillPath()

    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
    ctx.setLineWidth(s * 0.026)
    ctx.addPath(eyePath)
    ctx.strokePath()

    // Iris ring
    let irisRadius = s * 0.088
    let irisRect = CGRect(
        x: eyeCenter.x - irisRadius,
        y: eyeCenter.y - irisRadius,
        width: irisRadius * 2,
        height: irisRadius * 2
    )
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.96).cgColor)
    ctx.fillEllipse(in: irisRect)

    let pupilRadius = s * 0.044
    let pupilRect = CGRect(
        x: eyeCenter.x - pupilRadius,
        y: eyeCenter.y - pupilRadius,
        width: pupilRadius * 2,
        height: pupilRadius * 2
    )
    ctx.setFillColor(NSColor(red: 0.08, green: 0.22, blue: 0.62, alpha: 1).cgColor)
    ctx.fillEllipse(in: pupilRect)

    // Catchlight glint
    let glintR = s * 0.017
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(in: CGRect(
        x: eyeCenter.x + pupilRadius * 0.22,
        y: eyeCenter.y + pupilRadius * 0.22,
        width: glintR * 2,
        height: glintR * 2
    ))
    ctx.restoreGState()

    // Click (Crisp Right-Click Cursor Arrow emerging from lower-right)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.025, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    let cursorPath = CGMutablePath()
    let tip = CGPoint(x: s * 0.565, y: s * 0.445)
    cursorPath.move(to: tip)
    cursorPath.addLine(to: CGPoint(x: s * 0.59, y: s * 0.225))
    cursorPath.addLine(to: CGPoint(x: s * 0.655, y: s * 0.285))
    cursorPath.addLine(to: CGPoint(x: s * 0.725, y: s * 0.195))
    cursorPath.addLine(to: CGPoint(x: s * 0.775, y: s * 0.238))
    cursorPath.addLine(to: CGPoint(x: s * 0.705, y: s * 0.328))
    cursorPath.addLine(to: CGPoint(x: s * 0.785, y: s * 0.352))
    cursorPath.closeSubpath()

    ctx.addPath(cursorPath)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillPath()
    ctx.addPath(cursorPath)
    ctx.setStrokeColor(NSColor(red: 0.08, green: 0.20, blue: 0.55, alpha: 0.9).cgColor)
    ctx.setLineWidth(s * 0.012)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // Subtle glass inner rim
    ctx.addPath(bgPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
    ctx.setLineWidth(s * 0.01)
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let sizes: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for item in sizes {
    let rep = renderIcon(size: item.px)
    if let png = rep.representation(using: .png, properties: [:]) {
        try png.write(to: iconsetDir.appendingPathComponent(item.name))
    }
}

// Export 512px PNG logo for README
let logoRep = renderIcon(size: 512)
if let logoPNG = logoRep.representation(using: .png, properties: [:]) {
    try logoPNG.write(to: assetsDir.appendingPathComponent("logo.png"))
}

// Compile .icns via iconutil
let icnsPath = assetsDir.appendingPathComponent("AppIcon.icns").path
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsPath]
try proc.run()
proc.waitUntilExit()

if proc.terminationStatus == 0 {
    try? fm.removeItem(at: iconsetDir)
    print("Generated AppIcon.icns and logo.png successfully.")
} else {
    fputs("iconutil failed with exit code \(proc.terminationStatus)\n", stderr)
    exit(1)
}
