#!/usr/bin/env swift
// Generates ClipboardPop's original artwork. Re-run after changing the drawing code:
//   swift scripts/make-artwork.swift
// Outputs:
//   ClipboardPop/Resources/AppIcon.icon/            Icon Composer document (layers + icon.json)
//   ClipboardPop/Resources/Assets.xcassets/MenuBarIcon*.imageset   vector template icons
//   docs/icon-1024.png                              flattened preview (README, DMG)
import AppKit

let root = URL(filePath: FileManager.default.currentDirectoryPath)
let iconDir = root.appending(path: "ClipboardPop/Resources/AppIcon.icon")
let iconAssets = iconDir.appending(path: "Assets")
let catalog = root.appending(path: "ClipboardPop/Resources/Assets.xcassets")
try? FileManager.default.createDirectory(at: iconAssets, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(at: root.appending(path: "docs"), withIntermediateDirectories: true)

// Palette: a warm, tactile clipboard (caramel board, crisp paper) on a calm solid background.
// Solid fills only; macOS adds the glass lighting.
let cream = NSColor(srgbRed: 0.955, green: 0.937, blue: 0.910, alpha: 1)       // light background
let espresso = NSColor(srgbRed: 0.135, green: 0.122, blue: 0.112, alpha: 1)    // dark background
let caramel = NSColor(srgbRed: 0.800, green: 0.520, blue: 0.320, alpha: 1)     // board
let caramelDark = NSColor(srgbRed: 0.700, green: 0.440, blue: 0.270, alpha: 1)
let paperWhite = NSColor(srgbRed: 0.992, green: 0.990, blue: 0.982, alpha: 1)  // sheet
let paperDim = NSColor(srgbRed: 0.900, green: 0.896, blue: 0.884, alpha: 1)
let ink = NSColor(srgbRed: 0.520, green: 0.540, blue: 0.590, alpha: 1)         // text lines
let steel = NSColor(srgbRed: 0.820, green: 0.830, blue: 0.855, alpha: 1)       // clip

func bitmap(_ size: Int, _ draw: (CGContext) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(NSGraphicsContext.current!.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func save(_ rep: NSBitmapImageRep, _ url: URL) {
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
    print("wrote \(url.path(percentEncoded: false).replacingOccurrences(of: root.path + "/", with: ""))")
}

// Geometry in a 1024 space (y up): a square, chunky board, an inset sheet and a clip on top.
let board = NSRect(x: 197, y: 170, width: 630, height: 630)
let paper = NSRect(x: 255, y: 228, width: 514, height: 494)
let clipRect = NSRect(x: 377, y: 742, width: 270, height: 122)

func boardPath() -> NSBezierPath { NSBezierPath(roundedRect: board, xRadius: 118, yRadius: 118) }
func paperPath() -> NSBezierPath { NSBezierPath(roundedRect: paper, xRadius: 46, yRadius: 46) }

func clipPath() -> NSBezierPath {
    let p = NSBezierPath(roundedRect: clipRect, xRadius: 46, yRadius: 46)
    p.append(NSBezierPath(ovalIn: NSRect(x: clipRect.midX - 25, y: clipRect.maxY - 66, width: 50, height: 50)))
    p.windingRule = .evenOdd
    return p
}

func linesPath() -> NSBezierPath {
    let p = NSBezierPath()
    let widths: [CGFloat] = [360, 404, 296, 380]
    for (i, w) in widths.enumerated() {
        let y = 610 - CGFloat(i) * 104
        p.append(NSBezierPath(roundedRect: NSRect(x: paper.minX + 55, y: y, width: w, height: 38), xRadius: 19, yRadius: 19))
    }
    return p
}

// MARK: Icon Composer layers
// Plain white masks; colour comes from each layer's solid fill in icon.json.

for stale in ["glyph.png", "pop.png"] { try? FileManager.default.removeItem(at: iconAssets.appending(path: stale)) }
save(bitmap(1024) { _ in NSColor.white.setFill(); boardPath().fill() }, iconAssets.appending(path: "board.png"))
save(bitmap(1024) { _ in NSColor.white.setFill(); paperPath().fill() }, iconAssets.appending(path: "paper.png"))
save(bitmap(1024) { _ in NSColor.white.setFill(); linesPath().fill() }, iconAssets.appending(path: "lines.png"))
save(bitmap(1024) { _ in NSColor.white.setFill(); clipPath().fill() }, iconAssets.appending(path: "clip.png"))

func srgb(_ c: NSColor, _ alpha: Double = 1) -> String {
    String(format: "extended-srgb:%.5f,%.5f,%.5f,%.5f", c.redComponent, c.greenComponent, c.blueComponent, alpha)
}

func layer(_ name: String, glass: Bool, light: NSColor, dark: NSColor, opacity: Double = 1) -> String {
    """
        {
          "fill-specializations" : [
            { "value" : { "solid" : "\(srgb(light))" } },
            { "appearance" : "dark", "value" : { "solid" : "\(srgb(dark))" } }
          ],
          "glass" : \(glass),
          "image-name" : "\(name).png",
          "name" : "\(name)",
          "opacity" : \(opacity)
        }
    """
}

let iconJSON = """
{
  "fill" : { "solid" : "\(srgb(cream))" },
  "fill-specializations" : [
    { "appearance" : "dark", "value" : { "solid" : "\(srgb(espresso))" } }
  ],
  "groups" : [
    {
      "layers" : [
\(layer("clip", glass: true, light: steel, dark: steel))
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.45 },
      "translucency" : { "enabled" : true, "value" : 0.2 }
    },
    {
      "layers" : [
\(layer("lines", glass: false, light: ink, dark: ink, opacity: 0.8)),
\(layer("paper", glass: false, light: paperWhite, dark: paperDim)),
\(layer("board", glass: true, light: caramel, dark: caramelDark))
      ],
      "shadow" : { "kind" : "neutral", "opacity" : 0.45 },
      "translucency" : { "enabled" : true, "value" : 0.15 }
    }
  ],
  "supported-platforms" : {
    "squares" : [ "macOS" ]
  }
}
"""
try! iconJSON.write(to: iconDir.appending(path: "icon.json"), atomically: true, encoding: .utf8)
print("wrote ClipboardPop/Resources/AppIcon.icon/icon.json")

// MARK: Flattened preview (README/DMG). An approximation: the real icon is rendered by macOS.

save(bitmap(1024) { ctx in
    let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.22).cgColor)
    cream.setFill(); squircle.fill()
    ctx.restoreGState()
    ctx.saveGState()
    squircle.addClip()
    ctx.translateBy(x: 100, y: 100)
    ctx.scaleBy(x: 824 / 1024, y: 824 / 1024)
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: NSColor.black.withAlphaComponent(0.22).cgColor)
    caramel.setFill(); boardPath().fill()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    paperWhite.setFill(); paperPath().fill()
    ink.withAlphaComponent(0.8).setFill(); linesPath().fill()
    ctx.setShadow(offset: CGSize(width: 0, height: -5), blur: 12, color: NSColor.black.withAlphaComponent(0.2).cgColor)
    steel.setFill(); clipPath().fill()
    ctx.restoreGState()
}, root.appending(path: "docs/icon-1024.png"))

// MARK: Menu-bar template icons (vector PDF, 18 × 18 pt)

enum Variant { case normal, paused, off }

func menuIcon(_ variant: Variant) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 18, height: 18)
    let consumer = CGDataConsumer(data: data as CFMutableData)!
    let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSColor.black.setStroke()
    NSColor.black.setFill()

    let body = NSBezierPath(roundedRect: NSRect(x: 2.4, y: 1.8, width: 13.2, height: 12.6), xRadius: 2.6, yRadius: 2.6)
    body.lineWidth = 1.5
    let clip = NSBezierPath(roundedRect: NSRect(x: 5.8, y: 12.8, width: 6.4, height: 3.0), xRadius: 1.2, yRadius: 1.2)

    switch variant {
    case .normal:
        // Square clipboard with three lines of text.
        body.stroke()
        clip.fill()
        for (i, w) in [7.6, 6.0, 7.0].enumerated() {
            NSBezierPath(roundedRect: NSRect(x: 5.2, y: 9.6 - Double(i) * 2.7, width: w, height: 1.3), xRadius: 0.65, yRadius: 0.65).fill()
        }
    case .paused:
        body.stroke()
        clip.fill()
        NSBezierPath(roundedRect: NSRect(x: 6.6, y: 5.1, width: 1.6, height: 6.0), xRadius: 0.8, yRadius: 0.8).fill()
        NSBezierPath(roundedRect: NSRect(x: 9.8, y: 5.1, width: 1.6, height: 6.0), xRadius: 0.8, yRadius: 0.8).fill()
    case .off:
        ctx.saveGState()
        let slashKnock = NSBezierPath(rect: box)
        let band = NSBezierPath()
        band.move(to: NSPoint(x: 0.6, y: 17.4)); band.line(to: NSPoint(x: 2.4, y: 17.4)); band.line(to: NSPoint(x: 17.4, y: 2.4))
        band.line(to: NSPoint(x: 17.4, y: 0.6)); band.line(to: NSPoint(x: 15.6, y: 0.6)); band.line(to: NSPoint(x: 0.6, y: 15.6)); band.close()
        slashKnock.append(band)
        slashKnock.windingRule = .evenOdd
        slashKnock.addClip()
        body.stroke()
        clip.fill()
        ctx.restoreGState()
        let slash = NSBezierPath()
        slash.move(to: NSPoint(x: 2.2, y: 16.2)); slash.line(to: NSPoint(x: 16.2, y: 2.2))
        slash.lineWidth = 1.5
        slash.lineCapStyle = .round
        slash.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    ctx.endPDFPage()
    ctx.closePDF()
    return data as Data
}

for (name, variant) in [("MenuBarIcon", Variant.normal), ("MenuBarIconPaused", .paused), ("MenuBarIconOff", .off)] {
    let set = catalog.appending(path: "\(name).imageset")
    try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    try! menuIcon(variant).write(to: set.appending(path: "\(name).pdf"))
    let contents = """
    {
      "images" : [ { "filename" : "\(name).pdf", "idiom" : "universal" } ],
      "info" : { "author" : "xcode", "version" : 1 },
      "properties" : { "preserves-vector-representation" : true, "template-rendering-intent" : "template" }
    }
    """
    try! contents.write(to: set.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
    print("wrote \(name).imageset")
}
try! "{\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n".write(to: catalog.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
