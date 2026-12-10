// Composes Sheets' App Store screenshots from raw simulator captures.
// The phone frame, caption tile, and type are the single-phone tiles from Dime's
// scripts/appstore-screenshots/compose.swift. Sheets skips the two-phone hero and the Duo cover.
//
// Usage: compose <locale> <raw dir with iphone/ and ipad/> <output dir> <captions.json>
// iPhone tiles use Dime's 1290x2796 canvas, exported at 1320x2868.
// iPad tiles use the same caption and symbol tile on a 2064x2752 canvas, with a thin iPad bezel.

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 5 else {
    FileHandle.standardError.write("Usage: compose <locale> <raw dir> <output dir> <captions.json>\n".data(using: .utf8)!)
    exit(2)
}
let locale = arguments[1]
let rawDir = arguments[2]
let outDir = arguments[3]

struct TileCaption: Decodable {
    let raw: String
    let title: String
    let symbols: [String]
    let symbol: String
    let tile: String
    let output: String
}

let allCaptions = try JSONDecoder().decode([String: [TileCaption]].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[4])))
guard let captions = allCaptions[locale] else {
    FileHandle.standardError.write("No captions for \(locale)\n".data(using: .utf8)!)
    exit(1)
}

let canvasW: CGFloat = 1290
let canvasH: CGFloat = 2796
// App Store Connect's 6.9-inch iPhone size (iPhone 16 Pro Max and iPhone 17 Pro Max).
let exportSize = CGSize(width: 1320, height: 2868)
let ink = NSColor(srgbRed: 0.15, green: 0.15, blue: 0.15, alpha: 1)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func hex(_ s: String) -> NSColor {
    let v = Int(s.dropFirst(), radix: 16)!
    return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

/// Approximates Apple's continuous ("squircle") corners.
func continuousRect(_ r: CGRect, radius: CGFloat) -> CGPath {
    let t: CGFloat = 0.64
    let radius = min(radius * 1.28, min(r.width, r.height) / 2)
    let p = CGMutablePath()
    func corner(_ s: CGPoint, _ c: CGPoint, _ e: CGPoint) {
        p.addLine(to: s)
        p.addCurve(to: e, control1: CGPoint(x: s.x + (c.x - s.x) * t, y: s.y + (c.y - s.y) * t), control2: CGPoint(x: e.x + (c.x - e.x) * t, y: e.y + (c.y - e.y) * t))
    }
    p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
    corner(CGPoint(x: r.maxX - radius, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.minY + radius))
    corner(CGPoint(x: r.maxX, y: r.maxY - radius), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.maxX - radius, y: r.maxY))
    corner(CGPoint(x: r.minX + radius, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY - radius))
    corner(CGPoint(x: r.minX, y: r.minY + radius), CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.minX + radius, y: r.minY))
    p.closeSubpath()
    return p
}

func fillGradient(_ ctx: CGContext, path: CGPath, colors: [NSColor], locations: [CGFloat], from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: cs, colors: colors.map(\.cgColor) as CFArray, locations: locations)!
    ctx.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func loadImage(_ path: String) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

func requireImage(_ path: String) -> CGImage {
    guard let image = loadImage(path) else {
        FileHandle.standardError.write("Missing capture: \(path)\n".data(using: .utf8)!)
        exit(1)
    }
    return image
}

/// Draws into a y-down canvas.
func drawImage(width: Int, height: Int, opaque: Bool = false, _ body: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue)!
    ctx.interpolationQuality = .high
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    body(ctx)
    NSGraphicsContext.current = nil
    return ctx.makeImage()!
}

func save(_ image: CGImage, _ name: String) {
    let path = "\(outDir)/\(name)"
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        FileHandle.standardError.write("Could not write \(path)\n".data(using: .utf8)!)
        exit(1)
    }
    print("wrote", path)
}

func export(_ image: CGImage, _ name: String, _ size: CGSize) {
    let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
    let w = CGFloat(image.width) * scale
    let h = CGFloat(image.height) * scale
    let scaled = drawImage(width: Int(size.width), height: Int(size.height), opaque: true) { ctx in
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
    }
    save(scaled, "\(name)-\(Int(size.width))x\(Int(size.height)).png")
}

func bottomIsDark(_ image: CGImage) -> Bool {
    let w = 64, h = 8
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(image.cropping(to: CGRect(x: image.width / 4, y: image.height - 40, width: image.width / 2, height: 30))!, in: CGRect(x: 0, y: 0, width: w, height: h))
    var sum = 0.0
    for i in stride(from: 0, to: px.count, by: 4) {
        sum += 0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])
    }
    return sum / Double(w * h) < 110
}

func fittedFont(_ lines: [String], size: CGFloat, weight: NSFont.Weight, maxWidth: CGFloat) -> NSFont {
    var size = size
    while size > 40 {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let widest = lines.map { NSAttributedString(string: $0, attributes: [.font: font, .kern: -0.5]).size().width }.max() ?? 0
        if widest <= maxWidth { return font }
        size -= 2
    }
    return NSFont.systemFont(ofSize: size, weight: weight)
}

struct Tile {
    let raw: String
    let title: String
    let symbols: [String]
    let symbolColor: NSColor
    let tileColor: NSColor
}

func drawTileHeader(_ ctx: CGContext, _ tile: Tile, width: CGFloat, tileTop: CGFloat, capTop: CGFloat) {
    let tileRect = CGRect(x: (width - 128) / 2, y: tileTop, width: 128, height: 128)
    ctx.addPath(continuousRect(tileRect, radius: 30))
    ctx.setFillColor(tile.tileColor.cgColor)
    ctx.fillPath()

    guard let base = tile.symbols.lazy.compactMap({ NSImage(systemSymbolName: $0, accessibilityDescription: nil) }).first else {
        FileHandle.standardError.write("No SF Symbol for \(tile.title)\n".data(using: .utf8)!)
        exit(1)
    }
    let template = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 80, weight: .semibold))!
    let scale = min(80 / template.size.width, 80 / template.size.height)
    let sw = template.size.width * scale, sh = template.size.height * scale
    let symbol = NSImage(size: NSSize(width: sw, height: sh), flipped: false) { rect in
        template.draw(in: rect)
        tile.symbolColor.setFill()
        rect.fill(using: .sourceIn)
        return true
    }
    symbol.draw(in: CGRect(x: tileRect.midX - sw / 2, y: tileRect.midY - sh / 2, width: sw, height: sh), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)

    let font = fittedFont([tile.title], size: 96, weight: .medium, maxWidth: width - 120)
    let title = NSAttributedString(string: tile.title, attributes: [.font: font, .foregroundColor: ink, .kern: -0.5])
    let tw = title.size().width
    let lineTop = capTop - (font.ascender - font.capHeight) + (96 - font.pointSize) * 0.35
    title.draw(with: CGRect(x: (width - tw) / 2, y: lineTop, width: tw + 10, height: 200), options: [.usesLineFragmentOrigin], context: nil)
}

func renderIPhoneTile(_ tile: Tile) -> CGImage {
    let shot = requireImage("\(rawDir)/iphone/\(tile.raw)")
    return drawImage(width: Int(canvasW), height: Int(canvasH), opaque: true) { ctx in
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
        drawTileHeader(ctx, tile, width: canvasW, tileTop: 152, capTop: 356)

        let screenW: CGFloat = 954, screenH: CGFloat = 2072, bezel: CGFloat = 34
        let body = CGRect(x: (canvasW - screenW) / 2 - bezel, y: 540, width: screenW + bezel * 2, height: screenH + bezel * 2)
        let screen = body.insetBy(dx: bezel, dy: bezel)
        let bodyRadius: CGFloat = 156
        let metalStops: [CGFloat] = [0, 0.25, 0.5, 0.75, 1]

        func button(_ x: CGFloat, _ y0: CGFloat, _ y1: CGFloat) {
            let r = CGRect(x: x, y: body.minY + body.height * y0, width: 14, height: body.height * (y1 - y0))
            fillGradient(ctx, path: CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil), colors: [hex("#2C2C2E"), hex("#8E8E93"), hex("#3A3A3C")], locations: [0, 0.5, 1], from: CGPoint(x: r.minX, y: 0), to: CGPoint(x: r.maxX, y: 0))
        }
        button(body.minX - 7, 0.165, 0.205)
        button(body.minX - 7, 0.255, 0.33)
        button(body.minX - 7, 0.355, 0.43)
        button(body.maxX - 7, 0.27, 0.40)

        let outer = continuousRect(body, radius: bodyRadius)
        fillGradient(ctx, path: outer, colors: [hex("#4A4A4E"), hex("#B8B8BD"), hex("#3A3A3C"), hex("#A1A1A6"), hex("#4A4A4E")], locations: metalStops, from: body.origin, to: CGPoint(x: body.maxX, y: body.maxY))
        fillGradient(ctx, path: continuousRect(body.insetBy(dx: 5, dy: 5), radius: bodyRadius - 5), colors: [hex("#2C2C2E"), hex("#6C6C70"), hex("#1C1C1E"), hex("#5A5A5E"), hex("#2C2C2E")], locations: metalStops, from: body.origin, to: CGPoint(x: body.maxX, y: body.maxY))
        ctx.addPath(continuousRect(body.insetBy(dx: 11, dy: 11), radius: bodyRadius - 11))
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.addPath(outer)
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.28).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        ctx.saveGState()
        ctx.addPath(continuousRect(screen, radius: bodyRadius - bezel))
        ctx.clip()
        NSImage(cgImage: shot, size: NSSize(width: shot.width, height: shot.height)).draw(in: screen, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        ctx.restoreGState()

        let island = CGRect(x: screen.midX - 135, y: screen.minY + 28, width: 270, height: 79)
        ctx.addPath(CGPath(roundedRect: island, cornerWidth: 39.5, cornerHeight: 39.5, transform: nil))
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        let lens = CGRect(x: island.maxX - 53, y: island.midY - 13, width: 26, height: 26)
        ctx.setFillColor(hex("#14141F").cgColor)
        ctx.fillEllipse(in: lens)
        ctx.setFillColor(hex("#26263A").cgColor)
        ctx.fillEllipse(in: lens.insetBy(dx: 7, dy: 7))

        let indicator = CGRect(x: screen.midX - 145, y: screen.maxY - 28, width: 290, height: 11)
        ctx.addPath(CGPath(roundedRect: indicator, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil))
        ctx.setFillColor(bottomIsDark(shot) ? NSColor(white: 1, alpha: 0.9).cgColor : NSColor(white: 0, alpha: 0.85).cgColor)
        ctx.fillPath()
    }
}

/// Same caption tile as the iPhone set. The bezel is a thin iPad edge: no Dynamic Island
/// and no extra home indicator, because the capture already includes both.
func renderIPadTile(_ tile: Tile) -> CGImage {
    let shot = requireImage("\(rawDir)/ipad/\(tile.raw)")
    let canvasW: CGFloat = 2064
    let canvasH: CGFloat = 2752
    return drawImage(width: Int(canvasW), height: Int(canvasH), opaque: true) { ctx in
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
        drawTileHeader(ctx, tile, width: canvasW, tileTop: 96, capTop: 300)

        let bezel: CGFloat = 20
        let top: CGFloat = 500
        let bottomMargin: CGFloat = 56
        let maxBodyW = canvasW - 160
        let maxBodyH = canvasH - top - bottomMargin
        let aspect = CGFloat(shot.width) / CGFloat(shot.height)
        var screenH = maxBodyH - bezel * 2
        var screenW = screenH * aspect
        if screenW + bezel * 2 > maxBodyW {
            screenW = maxBodyW - bezel * 2
            screenH = screenW / aspect
        }
        let body = CGRect(
            x: (canvasW - screenW) / 2 - bezel,
            y: top,
            width: screenW + bezel * 2,
            height: screenH + bezel * 2
        )
        let screen = body.insetBy(dx: bezel, dy: bezel)
        let bodyRadius: CGFloat = 52

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 22), blur: 36, color: NSColor(white: 0, alpha: 0.16).cgColor)
        ctx.addPath(continuousRect(body, radius: bodyRadius))
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        fillGradient(
            ctx,
            path: continuousRect(body, radius: bodyRadius),
            colors: [hex("#6E6E73"), hex("#1C1C1E"), hex("#3A3A3C")],
            locations: [0, 0.5, 1],
            from: CGPoint(x: body.minX, y: body.minY),
            to: CGPoint(x: body.maxX, y: body.minY)
        )
        ctx.addPath(continuousRect(body.insetBy(dx: 3, dy: 3), radius: bodyRadius - 3))
        ctx.setFillColor(hex("#0B0B0C").cgColor)
        ctx.fillPath()

        ctx.saveGState()
        ctx.addPath(continuousRect(screen, radius: max(bodyRadius - bezel, 28)))
        ctx.clip()
        NSImage(cgImage: shot, size: NSSize(width: shot.width, height: shot.height)).draw(in: screen, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        ctx.restoreGState()

        ctx.addPath(continuousRect(body, radius: bodyRadius))
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.22).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
    }
}

try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

for caption in captions {
    let tile = Tile(
        raw: caption.raw,
        title: caption.title,
        symbols: caption.symbols,
        symbolColor: hex(caption.symbol),
        tileColor: hex(caption.tile)
    )
    export(renderIPhoneTile(tile), caption.output, exportSize)
    export(renderIPadTile(tile), "ipad-\(caption.output)", CGSize(width: 2064, height: 2752))
}
