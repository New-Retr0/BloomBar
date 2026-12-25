#!/usr/bin/env swift
// Draws the app icon and packages it as an .icns.
//
//   swift scripts/make-icon.swift [mark.svg] out.icns [preview.png]
//
// With a mark SVG the icon carries that mark; without one it draws a neutral three-petal bloom, so a
// public build can ship an icon without the vendor's logo. macOS icon grid: the body is 824 of 1024 units.
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
let svgPath = args.first(where: { $0.hasSuffix(".svg") })
let outPath = args.first(where: { $0.hasSuffix(".icns") }) ?? "AppIcon.icns"
let previewPath = args.first(where: { $0.hasSuffix(".png") })
let mark = svgPath.flatMap { NSImage(contentsOfFile: $0) }

func drawMark(in rect: NSRect, color: NSColor) {
    if let svg = mark {
        let aspect = svg.size.width / max(svg.size.height, 1)
        var target = rect
        if aspect < rect.width / rect.height { target.size.width = rect.height * aspect; target.origin.x += (rect.width - target.width) / 2 }
        let tinted = NSImage(size: target.size, flipped: false) { r in
            svg.draw(in: r); color.setFill(); r.fill(using: .sourceAtop); return true
        }
        tinted.draw(in: target)
        return
    }
    color.setFill()
    let c = NSPoint(x: rect.midX, y: rect.midY - rect.height * 0.04)
    for angle in [0.0, 120.0, 240.0] {
        let petal = NSBezierPath(ovalIn: NSRect(x: -rect.width * 0.17, y: rect.height * 0.04, width: rect.width * 0.34, height: rect.height * 0.46))
        var t = AffineTransform(translationByX: c.x, byY: c.y); t.rotate(byDegrees: CGFloat(angle))
        petal.transform(using: t); petal.fill()
    }
}

func icon(pixels: Int) -> NSBitmapImageRep {
    let s = CGFloat(pixels)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 100 / 1024
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: body, xRadius: body.width * 0.2245, yRadius: body.width * 0.2245)

    // Soft drop shadow, then the body.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.38)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.shadowBlurRadius = s * 0.025
    shadow.set()
    NSColor.black.setFill(); path.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [NSColor(srgbRed: 0.17, green: 0.18, blue: 0.27, alpha: 1), NSColor(srgbRed: 0.045, green: 0.05, blue: 0.09, alpha: 1)])!
        .draw(in: path, angle: -90)
    // A faint top rim light, clipped to the body.
    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    NSColor.white.withAlphaComponent(0.10).setStroke(); path.lineWidth = max(1, s / 512); path.stroke()

    let markHeight = body.height * 0.50
    let markRect = NSRect(x: body.midX - markHeight / 2, y: body.midY - markHeight / 2, width: markHeight, height: markHeight)
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow(); glow.shadowColor = NSColor(srgbRed: 0.55, green: 0.58, blue: 1, alpha: 0.45)
    glow.shadowBlurRadius = s * 0.03; glow.shadowOffset = .zero; glow.set()
    drawMark(in: markRect, color: NSColor(srgbRed: 0.93, green: 0.94, blue: 1, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let sizes: [(String, Int)] = [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                              ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)]
for (name, px) in sizes {
    try icon(pixels: px).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
if let previewPath { try icon(pixels: 1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: previewPath)) }
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", outPath]
try task.run(); task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard task.terminationStatus == 0 else { print("iconutil failed"); exit(1) }
print("Wrote \(outPath)\(mark == nil ? " (neutral bloom — no mark SVG given)" : "")")
