#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Generates Resources/AppIcon.icns for NekoRobloxInstances by Uppercasehaha.
// Minimal white cat silhouette on a pure-black squircle.
// Usage (from the project root): swift scripts/make-icon.swift

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
let resources = root.appendingPathComponent("Resources", isDirectory: true)
let iconset = resources.appendingPathComponent("AppIcon.iconset", isDirectory: true)
let output = resources.appendingPathComponent("AppIcon.icns")

func renderIcon(pixelSize: Int) -> CGImage {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    let scale = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    let black = CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1])!
    let border = CGColor(colorSpace: colorSpace, components: [0.22, 0.22, 0.22, 1])!
    let white = CGColor(colorSpace: colorSpace, components: [0.96, 0.96, 0.96, 1])!

    // Pure-black rounded tile.
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.setFillColor(black)
    ctx.addPath(tile)
    ctx.fillPath()

    let innerBorder = CGPath(roundedRect: CGRect(x: 104, y: 104, width: 816, height: 816), cornerWidth: 182, cornerHeight: 182, transform: nil)
    ctx.setStrokeColor(border)
    ctx.setLineWidth(8)
    ctx.addPath(innerBorder)
    ctx.strokePath()

    // Cat ears.
    ctx.setFillColor(white)
    ctx.setStrokeColor(white)
    ctx.setLineWidth(30)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)

    // Cat ears. The cat's combined bounds are y = 232...861, so shift the
    // whole cat down by 34.5 to center it vertically inside the tile (center y = 512).
    ctx.translateBy(x: 0, y: -34.5)
    for points in [
        [CGPoint(x: 282, y: 612), CGPoint(x: 303, y: 846), CGPoint(x: 462, y: 678)],
        [CGPoint(x: 742, y: 612), CGPoint(x: 721, y: 846), CGPoint(x: 562, y: 678)]
    ] {
        let path = CGMutablePath()
        path.move(to: points[0])
        path.addLine(to: points[1])
        path.addLine(to: points[2])
        path.closeSubpath()
        ctx.addPath(path)
        ctx.drawPath(using: .fillStroke)
    }

    // Cat head.
    let head = CGPath(ellipseIn: CGRect(x: 242, y: 232, width: 540, height: 462), transform: nil)
    ctx.addPath(head)
    ctx.fillPath()

    // Eyes and nose cut out in black.
    ctx.setFillColor(black)
    ctx.setStrokeColor(black)
    let leftEye = CGPath(roundedRect: CGRect(x: 383, y: 452, width: 48, height: 78), cornerWidth: 24, cornerHeight: 24, transform: nil)
    let rightEye = CGPath(roundedRect: CGRect(x: 593, y: 452, width: 48, height: 78), cornerWidth: 24, cornerHeight: 24, transform: nil)
    ctx.addPath(leftEye)
    ctx.fillPath()
    ctx.addPath(rightEye)
    ctx.fillPath()

    let nose = CGMutablePath()
    nose.move(to: CGPoint(x: 494, y: 416))
    nose.addLine(to: CGPoint(x: 530, y: 416))
    nose.addLine(to: CGPoint(x: 512, y: 388))
    nose.closeSubpath()
    ctx.setLineWidth(8)
    ctx.setLineJoin(.round)
    ctx.addPath(nose)
    ctx.drawPath(using: .fillStroke)

    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cannot create PNG at \(url.path)"])
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "make-icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Cannot write PNG at \(url.path)"])
    }
}

try fm.createDirectory(at: resources, withIntermediateDirectories: true)
if fm.fileExists(atPath: iconset.path) {
    try fm.removeItem(at: iconset)
}
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

let entries: [(String, Int)] = [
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

var cache: [Int: CGImage] = [:]
for (name, size) in entries {
    let image = cache[size] ?? renderIcon(pixelSize: size)
    cache[size] = image
    try writePNG(image, to: iconset.appendingPathComponent(name))
}

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
    throw NSError(domain: "make-icon", code: 3, userInfo: [NSLocalizedDescriptionKey: "iconutil failed"])
}
try? fm.removeItem(at: iconset)
let size = (try? fm.attributesOfItem(atPath: output.path)[.size] as? Int) ?? 0
print("Wrote \(output.path) (\(size) bytes)")
