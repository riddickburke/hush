#!/usr/bin/env swift
// Draws assets/AppIcon.icns — a rounded square with a muted-speaker glyph.
// Regenerable from the repo alone; no design tool in the loop.
import AppKit
import Foundation

func drawIcon(size S: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx

    // macOS icon art sits inside the canvas with a margin; the OS does not add one.
    let pad = S * 0.085
    let tile = NSRect(x: pad, y: pad, width: S - pad * 2, height: S - pad * 2)
    // Apple's app-icon corner radius is very close to 22.4% of the tile.
    let radius = tile.width * 0.224
    let shape = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.42, green: 0.55, blue: 0.98, alpha: 1),
        NSColor(srgbRed: 0.32, green: 0.36, blue: 0.86, alpha: 1),
    ])!
    gradient.draw(in: shape, angle: -90)

    // Soft highlight along the top edge, the way system icons catch light.
    shape.setClip()
    // Spans the whole tile: a gradient stopping halfway leaves a visible seam
    // across the artwork.
    if let sheen = NSGradient(colors: [
        NSColor.white.withAlphaComponent(0.20),
        NSColor.white.withAlphaComponent(0.0),
    ]) {
        sheen.draw(in: tile, angle: -90)
    }

    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx

    let glyphBox = tile.insetBy(dx: tile.width * 0.235, dy: tile.height * 0.265)
    if let symbol = NSImage(systemSymbolName: "speaker.slash.fill", accessibilityDescription: nil) {
        let config = NSImage.SymbolConfiguration(pointSize: glyphBox.height, weight: .semibold)
        if let sized = symbol.withSymbolConfiguration(config) {
            let s2 = sized.size
            let scale = min(glyphBox.width / s2.width, glyphBox.height / s2.height)
            let drawn = NSSize(width: s2.width * scale, height: s2.height * scale)
            let origin = NSPoint(x: glyphBox.midX - drawn.width / 2, y: glyphBox.midY - drawn.height / 2)
            let target = NSRect(origin: origin, size: drawn)

            // Tint in a scratch image. Doing the fill-then-destinationIn dance
            // directly in the icon's context paints the fill over the background
            // and leaves a white box behind the glyph.
            let tinted = NSImage(size: drawn)
            tinted.lockFocus()
            let local = NSRect(origin: .zero, size: drawn)
            NSColor.white.setFill()
            local.fill()
            sized.draw(in: local, from: .zero, operation: .destinationIn, fraction: 1)
            tinted.unlockFocus()
            tinted.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
        }
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let specs: [(String, CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

for (name, size) in specs {
    let rep = drawIcon(size: size)
    guard let data = rep.representation(using: .png, properties: [:]) else { continue }
    try data.write(to: out.appendingPathComponent("\(name).png"))
}
print("wrote \(specs.count) pngs to \(out.path)")
