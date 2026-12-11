#!/usr/bin/env swift
// Draws the Minutes app icon (Security tint world) and writes Resources/AppIcon.icns.
// Provenance: this script is the icon's source; no generated or stock imagery is involved.
//
//   swift scripts/make-icon.swift            # from the project root
//
// The icon is the back of a sealed envelope: a cobalt security-tint body, a white flap,
// and a vermilion seal that doubles as the recording light.
import AppKit
import CoreGraphics

let cobalt = CGColor(srgbRed: 0.118, green: 0.227, blue: 0.620, alpha: 1)      // #1E3A9E
let cobaltDeep = CGColor(srgbRed: 0.078, green: 0.153, blue: 0.459, alpha: 1)  // #142775
let tintLine = CGColor(srgbRed: 0.200, green: 0.333, blue: 0.741, alpha: 1)    // #3355BD
let paper = CGColor(srgbRed: 0.957, green: 0.965, blue: 0.988, alpha: 1)       // #F4F6FC
let paperShade = CGColor(srgbRed: 0.851, green: 0.875, blue: 0.945, alpha: 1)  // #D9DFF1
let vermilion = CGColor(srgbRed: 0.847, green: 0.224, blue: 0.122, alpha: 1)   // #D8391F
let vermilionLight = CGColor(srgbRed: 0.937, green: 0.396, blue: 0.282, alpha: 1)

/// macOS icon grid: an 824pt superellipse body centred on a 1024 canvas.
func squircle(in rect: CGRect, n: Double = 5) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2
    let c = CGPoint(x: rect.midX, y: rect.midY)
    let steps = 720
    for i in 0...steps {
        let t = Double(i) / Double(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = c.x + a * CGFloat(copysign(pow(abs(ct), 2 / n), ct))
        let y = c.y + b * CGFloat(copysign(pow(abs(st), 2 / n), st))
        i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

func drawIcon(size px: Int) -> CGImage {
    let s = CGFloat(px) / 1024  // everything below is in 1024-space
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s, y: s)
    // Work top-down like a designer: flip so y grows downward.
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(in: body)

    // Drop shadow under the whole icon (standard macOS depth).
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.30))
    ctx.addPath(shape)
    ctx.setFillColor(cobalt)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    // Body: cobalt, slightly deeper toward the bottom, like ink settling in paper.
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [cobalt, cobaltDeep] as CFArray, locations: [0.35, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

    // Security tint: rows of fine waves. Dropped at tiny sizes where it would turn to mush.
    if px >= 64 {
        ctx.setStrokeColor(tintLine)
        ctx.setLineWidth(px >= 256 ? 3.2 : 5)
        let spacing: CGFloat = px >= 256 ? 17 : 26
        var y: CGFloat = 60
        var row = 0
        while y < 980 {
            let path = CGMutablePath()
            let phase: CGFloat = row % 2 == 0 ? 0 : .pi
            var x: CGFloat = 60
            path.move(to: CGPoint(x: x, y: y + 5 * sin(phase)))
            while x < 970 {
                x += 4
                path.addLine(to: CGPoint(x: x, y: y + 5 * sin(x / 34 * .pi + phase)))
            }
            ctx.addPath(path)
            ctx.strokePath()
            y += spacing
            row += 1
        }
    }

    // The flap: from the top corners down to a soft point at the centre.
    let apex = CGPoint(x: 512, y: 560)
    let flap = CGMutablePath()
    flap.move(to: CGPoint(x: 60, y: 60))
    flap.addLine(to: CGPoint(x: 964, y: 60))
    flap.addLine(to: CGPoint(x: 964, y: 150))
    flap.addLine(to: CGPoint(x: apex.x + 46, y: apex.y - 30))
    flap.addQuadCurve(to: CGPoint(x: apex.x - 46, y: apex.y - 30), control: CGPoint(x: apex.x, y: apex.y + 6))
    flap.addLine(to: CGPoint(x: 60, y: 150))
    flap.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 30, color: CGColor(srgbRed: 0.03, green: 0.06, blue: 0.2, alpha: 0.45))
    ctx.addPath(flap)
    ctx.setFillColor(paper)
    ctx.fillPath()
    ctx.restoreGState()

    // A faint fold shade so the flap reads as paper, not a flat triangle.
    ctx.saveGState()
    ctx.addPath(flap)
    ctx.clip()
    let shade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [paper, paperShade] as CFArray, locations: [0.4, 1])!
    ctx.drawLinearGradient(shade, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()

    ctx.restoreGState() // end body clip

    // The seal / recording light.
    let r: CGFloat = 78
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 22, color: CGColor(srgbRed: 0.25, green: 0.03, blue: 0.0, alpha: 0.45))
    ctx.setFillColor(vermilion)
    ctx.fillEllipse(in: CGRect(x: apex.x - r, y: apex.y - r - 8, width: 2 * r, height: 2 * r))
    ctx.restoreGState()
    if px >= 64 {
        ctx.setStrokeColor(vermilionLight)
        ctx.setLineWidth(7)
        let ri: CGFloat = 50
        ctx.strokeEllipse(in: CGRect(x: apex.x - ri, y: apex.y - ri - 8, width: 2 * ri, height: 2 * ri))
    }
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: url)
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Minutes-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try writePNG(drawIcon(size: base), to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try writePNG(drawIcon(size: base * 2), to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try writePNG(drawIcon(size: 1024), to: root.appendingPathComponent("Resources/AppIcon-1024.png"))

let out = root.appendingPathComponent("Resources/AppIcon.icns")
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try task.run()
task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard task.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(out.path) and Resources/AppIcon-1024.png")
