#!/usr/bin/env swift
// Draws the app icon in two variants, named by their tile colour:
//   AppIcon-black.icns   black tile, white bars
//   AppIcon-white.icns   white tile, black bars
// AppIcon.icns is a copy of the black one — the bundle's static icon.
//
// Which one gets used where is decided at runtime by AppIconAppearance, on
// contrast rather than on matching: the Dock is light in light mode, so the
// black tile is what stands out there, and vice versa.
//
// The same artwork ships in scrub and hush — one mark for both apps. Pure black
// and white, one glyph, no gradients or shadows.
//
//   swift tools/make-icon.swift <output-dir>
//
// Geometry is taken from Apple's own icons on macOS 26 (measured off
// Music.app's AppIcon.icns at 256px): the tile is 79.7% of the canvas, leaving a
// 10.15% margin, with a corner radius of 20.6% of the tile. macOS does not add
// that margin or mask the corners for you — even on 26, system apps ship the
// squircle drawn in, which is why it is drawn here.
import AppKit
import Foundation

let tileFraction: CGFloat = 0.797
let radiusFraction: CGFloat = 0.206

/// Apple's corners are a squircle — continuous curvature — not a circular arc.
/// Built as a superellipse: |x/a|^n + |y/b|^n = 1. n = 5 lands within a pixel of
/// the 20.6% corner radius measured off Apple's own icons (n was swept against a
/// real system icon to land there); blending the exponent
/// toward the radius (an earlier attempt) drops it near 2 and produces an
/// ellipse-cornered blob.
func squircle(in rect: NSRect) -> NSBezierPath {
    let n: CGFloat = 6.1
    let a = rect.width / 2, b = rect.height / 2
    let cx = rect.midX, cy = rect.midY

    let path = NSBezierPath()
    let steps = 1440
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = cx + a * pow(abs(ct), 2 / n) * (ct < 0 ? -1 : 1)
        let y = cy + b * pow(abs(st), 2 / n) * (st < 0 ? -1 : 1)
        if i == 0 { path.move(to: NSPoint(x: x, y: y)) } else { path.line(to: NSPoint(x: x, y: y)) }
    }
    path.close()
    return path
}

/// A level meter with the middle silenced — sound, nothing, sound. That is the
/// whole app in one shape, and unlike a slashed speaker it survives being drawn
/// at 16 points.
///
/// Five bars at every size. An earlier version dropped to three below 40pt to
/// avoid one-pixel bars, but three bars read as a letter H — and a 1px bar
/// snapped to the pixel grid in pure black on white is perfectly crisp anyway.
/// Everything is rounded to whole pixels for that reason; half-pixel bars are
/// what actually turns to mush, not thin ones.
func drawGlyph(in tile: NSRect, glyph: NSColor, tileColor: NSColor) {
    let unit = tile.width

    // Height fractions of the tile. The short middle bar is the silence.
    let heights: [CGFloat] = [0.34, 0.62, 0.10, 0.62, 0.34]
    let count = heights.count

    let span: CGFloat = 0.62
    let gutterRatio: CGFloat = 0.62                 // gutter as a fraction of bar width
    let barWidth = span / (CGFloat(count) + gutterRatio * CGFloat(count - 1))
    let gutter = barWidth * gutterRatio

    let pxBar = max(1, (unit * barWidth).rounded())
    let pxGutter = max(1, (unit * gutter).rounded())
    let totalWidth = pxBar * CGFloat(count) + pxGutter * CGFloat(count - 1)
    var x = (tile.midX - totalWidth / 2).rounded()

    glyph.setFill()
    for h in heights {
        let barHeight = max(pxBar, (unit * h).rounded())
        let y = (tile.midY - barHeight / 2).rounded()
        let rect = NSRect(x: x, y: y, width: pxBar, height: barHeight)
        // Rounded ends only where the radius is at least a pixel; below that it
        // rounds away to nothing and just softens the edges.
        let radius = pxBar >= 4 ? pxBar / 2 : 0
        let path = radius > 0
            ? NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            : NSBezierPath(rect: rect)
        path.fill()
        x += pxBar + pxGutter
    }
}

func drawIcon(size S: CGFloat, dark: Bool) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let tileColor = dark
        ? NSColor(srgbRed: 0.043, green: 0.043, blue: 0.043, alpha: 1)   // #0b0b0b
        : NSColor(srgbRed: 0.976, green: 0.976, blue: 0.976, alpha: 1)   // #f9f9f9
    let glyphColor = dark
        ? NSColor(srgbRed: 0.976, green: 0.976, blue: 0.976, alpha: 1)
        : NSColor(srgbRed: 0.055, green: 0.055, blue: 0.055, alpha: 1)

    let tileSize = (S * tileFraction).rounded()
    let origin = ((S - tileSize) / 2).rounded()
    let tile = NSRect(x: origin, y: origin, width: tileSize, height: tileSize)

    let shape = squircle(in: tile)
    tileColor.setFill()
    shape.fill()

    // The light tile needs an edge or it dissolves into a white background.
    if !dark {
        NSColor(srgbRed: 0.78, green: 0.78, blue: 0.78, alpha: 1).setStroke()
        shape.lineWidth = max(1, S * 0.004)
        shape.stroke()
    }

    shape.addClip()
    drawGlyph(in: tile, glyph: glyphColor, tileColor: tileColor)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "iconbuild")

let specs: [(String, CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

for (suffix, dark) in [("white", false), ("black", true)] {
    let set = outDir.appendingPathComponent("AppIcon-\(suffix).iconset")
    try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for (name, size) in specs {
        let rep = drawIcon(size: size, dark: dark)
        guard let data = rep.representation(using: .png, properties: [:]) else { continue }
        try data.write(to: set.appendingPathComponent("\(name).png"))
    }
    print("wrote \(set.lastPathComponent)")
}
