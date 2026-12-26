#!/usr/bin/env swift
// Generates platform-specific app icons from a single square source image.
//
// Usage:
//   swift scripts/generate_app_icons.swift [source.png]
//
// Defaults to assets/app_icon_source.png in the current directory.
// macOS icons follow the Big Sur+ grid: 1024x1024 canvas, 824x824 rounded
// artwork (radius 185.4) centered with transparent padding and a soft shadow.
// iOS and Android legacy icons are opaque full-bleed squares (the OS masks
// them); Android also gets adaptive foreground layers and round legacy icons.
// Windows gets a multi-resolution PNG-compressed .ico; Linux gets a PNG.

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let fileManager = FileManager.default
let cwd = URL(fileURLWithPath: fileManager.currentDirectoryPath)
let sourceURL = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : cwd.appendingPathComponent("assets/app_icon_source.png")

guard let sourceRef = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let sourceImage = CGImageSourceCreateImageAtIndex(sourceRef, 0, nil) else {
    fputs("Failed to load source image: \(sourceURL.path)\n", stderr)
    exit(1)
}

let rgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

func makeContext(_ width: Int, alpha: Bool) -> CGContext {
    let info: UInt32 = alpha
        ? CGImageAlphaInfo.premultipliedLast.rawValue
        : CGImageAlphaInfo.noneSkipLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: width,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: rgb,
        bitmapInfo: info
    ) else {
        fatalError("Failed to create \(width)x\(width) context")
    }
    ctx.interpolationQuality = .high
    return ctx
}

func resize(_ image: CGImage, to size: Int, alpha: Bool) -> CGImage {
    let ctx = makeContext(size, alpha: alpha)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return ctx.makeImage()!
}

/// Full-bleed opaque square used by iOS and legacy Android icons.
func makeFullBleedMaster() -> CGImage {
    let ctx = makeContext(1024, alpha: false)
    ctx.draw(sourceImage, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    return ctx.makeImage()!
}

/// Rounded-square master for macOS (inset 100, radius 185.4 on 1024 canvas).
func makeRoundedMaster(
    inset: CGFloat,
    cornerRadius: CGFloat,
    withShadow: Bool
) -> CGImage {
    let size = 1024
    let s = CGFloat(size)
    let ctx = makeContext(size, alpha: true)
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))
    let body = CGRect(
        x: inset,
        y: inset,
        width: s - inset * 2,
        height: s - inset * 2
    )
    let path = CGPath(
        roundedRect: body,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )
    if withShadow {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -10),
            blur: 28,
            color: CGColor(
                colorSpace: rgb,
                components: [0, 0, 0, 0.32]
            )!
        )
        ctx.addPath(path)
        ctx.setFillColor(CGColor(colorSpace: rgb, components: [0, 0, 0, 1])!)
        ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.draw(sourceImage, in: body)
    ctx.restoreGState()
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    try? fileManager.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        fatalError("Failed to create PNG destination: \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to write PNG: \(url.path)")
    }
}

func writeUInt16LE(_ value: UInt16, into data: inout Data) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
}

func writeUInt32LE(_ value: UInt32, into data: inout Data) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
}

func pngData(_ image: CGImage) -> Data {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(
        data as CFMutableData,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        fatalError("Failed to create PNG data destination")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to encode PNG data")
    }
    return data as Data
}

func writeICO(_ images: [(Int, CGImage)], to url: URL) {
    try? fileManager.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let encoded = images.map { ($0.0, pngData($0.1)) }
    var out = Data()
    writeUInt16LE(0, into: &out) // reserved
    writeUInt16LE(1, into: &out) // type = icon
    writeUInt16LE(UInt16(encoded.count), into: &out)
    var offset = 6 + encoded.count * 16
    for (size, png) in encoded {
        out.append(UInt8(size == 256 ? 0 : size))
        out.append(UInt8(size == 256 ? 0 : size))
        out.append(0) // color count
        out.append(0) // reserved
        writeUInt16LE(1, into: &out) // planes
        writeUInt16LE(32, into: &out) // bit count
        writeUInt32LE(UInt32(png.count), into: &out)
        writeUInt32LE(UInt32(offset), into: &out)
        offset += png.count
    }
    for (_, png) in encoded {
        out.append(png)
    }
    try! out.write(to: url)
}

// ---- masters ----
let fullBleed = makeFullBleedMaster()

// macOS Big Sur+ icon grid: 824x824 rounded square centered on 1024 canvas,
// corner radius 185.4, plus a subtle transparent margin/shadow.
let macMaster = makeRoundedMaster(inset: 100, cornerRadius: 185.4, withShadow: true)

// Rounded desktop icon used by Windows/Linux (tighter margin, no shadow).
let desktopMaster = makeRoundedMaster(inset: 42, cornerRadius: 212, withShadow: false)

// ---- macOS AppIcon.appiconset ----
let macDir = cwd.appendingPathComponent("macos/Runner/Assets.xcassets/AppIcon.appiconset")
for size in [16, 32, 64, 128, 256, 512, 1024] {
    let img = size == 1024 ? macMaster : resize(macMaster, to: size, alpha: true)
    writePNG(img, to: macDir.appendingPathComponent("app_icon_\(size).png"))
}

// ---- iOS AppIcon.appiconset (opaque, no alpha) ----
let iosDir = cwd.appendingPathComponent("ios/Runner/Assets.xcassets/AppIcon.appiconset")
let iosIcons: [(String, Int)] = [
    ("Icon-App-20x20@1x.png", 20),
    ("Icon-App-20x20@2x.png", 40),
    ("Icon-App-20x20@3x.png", 60),
    ("Icon-App-29x29@1x.png", 29),
    ("Icon-App-29x29@2x.png", 58),
    ("Icon-App-29x29@3x.png", 87),
    ("Icon-App-40x40@1x.png", 40),
    ("Icon-App-40x40@2x.png", 80),
    ("Icon-App-40x40@3x.png", 120),
    ("Icon-App-60x60@2x.png", 120),
    ("Icon-App-60x60@3x.png", 180),
    ("Icon-App-76x76@1x.png", 76),
    ("Icon-App-76x76@2x.png", 152),
    ("Icon-App-83.5x83.5@2x.png", 167),
    ("Icon-App-1024x1024@1x.png", 1024),
]
for (name, size) in iosIcons {
    let img = size == 1024 ? fullBleed : resize(fullBleed, to: size, alpha: false)
    writePNG(img, to: iosDir.appendingPathComponent(name))
}

// ---- Android legacy, round and adaptive foreground icons ----
let resDir = cwd.appendingPathComponent("android/app/src/main/res")
let androidDensities: [(String, Int, Int)] = [
    ("mdpi", 48, 108),
    ("hdpi", 72, 162),
    ("xhdpi", 96, 216),
    ("xxhdpi", 144, 324),
    ("xxxhdpi", 192, 432),
]
for (density, legacySize, fgSize) in androidDensities {
    let dir = resDir.appendingPathComponent("mipmap-\(density)")
    writePNG(
        legacySize == 1024 ? fullBleed : resize(fullBleed, to: legacySize, alpha: false),
        to: dir.appendingPathComponent("ic_launcher.png")
    )
    // Legacy round icon: opaque artwork clipped to a circle with transparent corners.
    let roundCtx = makeContext(legacySize, alpha: true)
    let rect = CGRect(x: 0, y: 0, width: legacySize, height: legacySize)
    roundCtx.addEllipse(in: rect)
    roundCtx.clip()
    roundCtx.draw(resize(fullBleed, to: legacySize, alpha: false), in: rect)
    writePNG(roundCtx.makeImage()!, to: dir.appendingPathComponent("ic_launcher_round.png"))

    // Adaptive foreground: 108dp canvas with the 72dp visible square centered.
    let fgCtx = makeContext(fgSize, alpha: true)
    let side = CGFloat(fgSize) * 72.0 / 108.0
    let fgRect = CGRect(
        x: (CGFloat(fgSize) - side) / 2,
        y: (CGFloat(fgSize) - side) / 2,
        width: side,
        height: side
    )
    fgCtx.draw(sourceImage, in: fgRect)
    writePNG(fgCtx.makeImage()!, to: dir.appendingPathComponent("ic_launcher_foreground.png"))
}

// ---- Windows ICO (multi-resolution PNG frames) ----
let winIco = cwd.appendingPathComponent("windows/runner/resources/app_icon.ico")
let winSizes = [16, 24, 32, 48, 64, 128, 256]
let winFrames = winSizes.map { size -> (Int, CGImage) in
    (size, resize(desktopMaster, to: size, alpha: true))
}
writeICO(winFrames, to: winIco)

// ---- Linux window/application icon ----
let linuxIcon = cwd.appendingPathComponent("linux/runner/resources/app_icon.png")
writePNG(resize(desktopMaster, to: 512, alpha: true), to: linuxIcon)

print("Generated macOS, iOS, Android, Windows and Linux app icons from \(sourceURL.lastPathComponent)")
