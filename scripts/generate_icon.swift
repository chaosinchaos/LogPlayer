import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count > 1 else { exit(1) }
let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])

func renderPNG(size: Int) -> Data? {
    let s = CGFloat(size)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let rect = CGRect(x: 0, y: 0, width: s, height: s)
    let inset = s * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = cardRect.width * 0.225
    let path = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    // Background obsidian gradient
    let bgColors = [
        CGColor(colorSpace: cs, components: [0.13, 0.14, 0.16, 1.0])!,
        CGColor(colorSpace: cs, components: [0.05, 0.055, 0.07, 1.0])!
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: s / 2, y: s), end: CGPoint(x: s / 2, y: 0), options: [])
    }

    // Bottom LUT color bar ribbon
    let barColors = [
        CGColor(colorSpace: cs, components: [1.0, 0.84, 0.04, 0.95])!,
        CGColor(colorSpace: cs, components: [1.0, 0.52, 0.08, 0.90])!,
        CGColor(colorSpace: cs, components: [0.15, 0.80, 0.56, 0.85])!
    ] as CFArray
    if let barGrad = CGGradient(colorsSpace: cs, colors: barColors, locations: [0.0, 0.5, 1.0]) {
        ctx.saveGState()
        let barRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: cardRect.width, height: cardRect.height * 0.15)
        ctx.clip(to: barRect)
        ctx.drawLinearGradient(barGrad, start: CGPoint(x: barRect.minX, y: barRect.midY), end: CGPoint(x: barRect.maxX, y: barRect.midY), options: [])
        ctx.restoreGState()
    }

    // Nikon-yellow play triangle
    let triSize = cardRect.width * 0.36
    let cx = s * 0.52
    let cy = s * 0.56
    let tri = CGMutablePath()
    tri.move(to: CGPoint(x: cx - triSize * 0.45, y: cy + triSize * 0.52))
    tri.addLine(to: CGPoint(x: cx + triSize * 0.56, y: cy))
    tri.addLine(to: CGPoint(x: cx - triSize * 0.45, y: cy - triSize * 0.52))
    tri.closeSubpath()

    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.015),
        blur: s * 0.06,
        color: CGColor(colorSpace: cs, components: [1.0, 0.84, 0.04, 0.45])!
    )
    ctx.setFillColor(CGColor(colorSpace: cs, components: [1.0, 0.84, 0.04, 1.0])!)
    ctx.addPath(tri)
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    // Crisp "LOG" label via CoreText
    if size >= 64 {
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, s * 0.11, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(colorSpace: cs, components: [0.94, 0.94, 0.96, 0.92])!
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, "LOG" as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.textPosition = CGPoint(x: (s - bounds.width) / 2.0, y: cardRect.minY + cardRect.height * 0.22)
        CTLineDraw(line, ctx)
    }

    ctx.restoreGState()

    // Outer subtle border
    ctx.addPath(path)
    ctx.setStrokeColor(CGColor(colorSpace: cs, components: [1.0, 1.0, 1.0, 0.16])!)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    guard let cgImg = ctx.makeImage() else { return nil }
    let mutableData = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
        return nil
    }
    CGImageDestinationAddImage(dest, cgImg, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return mutableData as Data
}

// Standard macOS ICNS PNG icon chunk types
let chunks: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024)
]

var payload = Data()
for (fourCC, px) in chunks {
    guard let png = renderPNG(size: px) else { continue }
    payload.append(contentsOf: fourCC.utf8)
    var chunkSize = UInt32(png.count + 8).bigEndian
    withUnsafeBytes(of: &chunkSize) { payload.append(contentsOf: $0) }
    payload.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
var totalSize = UInt32(payload.count + 8).bigEndian
withUnsafeBytes(of: &totalSize) { icns.append(contentsOf: $0) }
icns.append(payload)

try icns.write(to: outputURL)
