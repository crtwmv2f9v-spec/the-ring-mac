#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: make_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
    let s = CGFloat(pixelSize)

    // macOS squircle background
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
    ctx.addPath(bgPath)
    ctx.clip()

    let colors = [
        CGColor(red: 0.09, green: 0.12, blue: 0.20, alpha: 1.0),
        CGColor(red: 0.05, green: 0.06, blue: 0.11, alpha: 1.0)
    ] as CFArray
    let space = CGColorSpaceCreateDeviceRGB()
    if let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s * 0.2, y: s * 0.95),
            end: CGPoint(x: s * 0.85, y: s * 0.05),
            options: []
        )
    }

    let center = CGPoint(x: s * 0.5, y: s * 0.5)

    // Outer dashed orbit ring
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 0.50, green: 0.75, blue: 1.0, alpha: 0.30))
    ctx.setLineWidth(s * 0.018)
    ctx.setLineDash(phase: 0, lengths: [s * 0.05, s * 0.04])
    ctx.addArc(center: center, radius: s * 0.34, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // Main luminous ring track
    ctx.setStrokeColor(CGColor(red: 0.22, green: 0.42, blue: 0.85, alpha: 0.45))
    ctx.setLineWidth(s * 0.085)
    ctx.addArc(center: center, radius: s * 0.22, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()

    // Highlight active sector arc
    ctx.setStrokeColor(CGColor(red: 0.35, green: 0.78, blue: 1.0, alpha: 0.98))
    ctx.setLineWidth(s * 0.088)
    ctx.setLineCap(.round)
    ctx.addArc(center: center, radius: s * 0.22, startAngle: .pi * 0.18, endAngle: .pi * 0.82, clockwise: false)
    ctx.strokePath()

    // Orbiting task nodes
    let nodeAngles: [CGFloat] = [0.5 * .pi, 1.15 * .pi, 1.85 * .pi]
    for (idx, a) in nodeAngles.enumerated() {
        let nr: CGFloat = idx == 0 ? s * 0.062 : s * 0.046
        let pt = CGPoint(x: center.x + cos(a) * s * 0.34, y: center.y + sin(a) * s * 0.34)
        ctx.setFillColor(idx == 0
            ? CGColor(red: 0.36, green: 0.82, blue: 1.0, alpha: 1.0)
            : CGColor(red: 0.78, green: 0.86, blue: 1.0, alpha: 0.82))
        ctx.fillEllipse(in: CGRect(x: pt.x - nr, y: pt.y - nr, width: nr * 2, height: nr * 2))
    }

    // Center hub
    let hubR = s * 0.095
    ctx.setFillColor(CGColor(red: 0.94, green: 0.97, blue: 1.0, alpha: 0.96))
    ctx.fillEllipse(in: CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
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

for (name, px) in specs {
    if let data = renderIcon(pixelSize: px) {
        try data.write(to: iconsetURL.appendingPathComponent(name))
    }
}
