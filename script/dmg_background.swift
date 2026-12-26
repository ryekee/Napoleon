// The installer and update window use the slide viewer from Napoleon's app icon.
// Run from the repository root with an output directory, or --update to refresh the asset.
import AppKit

let assets = URL(fileURLWithPath: "Resources/AppIcon.icon/Assets", isDirectory: true)

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
}

extension CGContext {
    func shade(_ rect: CGRect, _ radius: CGFloat, _ stops: [(CGFloat, CGColor)], horizontal: Bool = false) {
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: stops.map { $0.1 } as CFArray, locations: stops.map { $0.0 })!
        saveGState()
        addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        clip()
        let end = horizontal ? CGPoint(x: rect.maxX, y: rect.minY) : CGPoint(x: rect.minX, y: rect.maxY)
        drawLinearGradient(gradient, start: rect.origin, end: end, options: [])
        restoreGState()
    }

    func lightbox(_ rect: CGRect, radius: CGFloat) {
        shade(rect, radius, [(0, color(0x101012)), (0.36, color(0x292527)), (1, color(0x92877a))])
        shade(rect.insetBy(dx: 2, dy: 2), radius - 2,
              [(0, color(0x100c0a)), (0.45, color(0x745434)), (1, color(0xf0d9b5))])
        let lamp = rect.insetBy(dx: 7, dy: 7)
        shade(lamp, radius - 7, [(0, color(0xd39756)), (0.08, color(0xffdf9e)), (0.27, color(0xfff5dc)),
                                 (0.48, color(0xfffbf0)), (0.84, color(0xfff2d5)), (1, color(0xffd58a))])
        shade(lamp, radius - 7, [(0, color(0xad601a, 0.48)), (0.04, color(0xfab358, 0.26)),
                                 (0.17, color(0xffe6b2, 0)), (0.83, color(0xffe6b2, 0)),
                                 (0.96, color(0xfab358, 0.26)), (1, color(0xad601a, 0.48))], horizontal: true)
    }

    /// The originals share a 1024-point artboard. Draw in the same top-left coordinates as Finder.
    func iconLayer(_ name: String, center: CGPoint, size: CGFloat, anchor: CGPoint, opacity: CGFloat = 1) {
        let url = assets.appendingPathComponent(name + ".svg")
        guard let image = NSImage(contentsOf: url) else { fatalError("Missing icon layer: \(url.path)") }
        let x = center.x - anchor.x * size / 1024, y = center.y - anchor.y * size / 1024
        saveGState()
        translateBy(x: x, y: y + size)
        scaleBy(x: 1, y: -1)
        image.draw(in: CGRect(x: 0, y: 0, width: size, height: size), from: .zero,
                   operation: .sourceOver, fraction: opacity)
        restoreGState()
    }

    func drawInstaller() {
        // Finder may show a path bar. Keep all artwork within the first 320 points.
        lightbox(CGRect(x: 32, y: 21, width: 536, height: 228), radius: 44)
        // Finder supplies both icons and filenames. Do not bake copies into the background.
        saveGState()
        setLineCap(.round)
        setLineJoin(.round)
        setLineWidth(5)
        setStrokeColor(color(0x895021))
        move(to: CGPoint(x: 264, y: 130))
        addLine(to: CGPoint(x: 336, y: 130))
        move(to: CGPoint(x: 320, y: 114))
        addLine(to: CGPoint(x: 336, y: 130))
        addLine(to: CGPoint(x: 320, y: 146))
        strokePath()
        restoreGState()
        wheel(at: CGPoint(x: 300, y: 288), size: 284)
    }

    func wheel(at center: CGPoint, size: CGFloat) {
        for sign: CGFloat in [-1, 1] {
            for tick in 0...9 {
                let length: CGFloat = tick % 3 == 0 ? 10 : 5
                let x = center.x + sign * (size * 0.215 + 14 + CGFloat(tick * 6))
                setFillColor(color(0x060506, 0.8))
                fill(CGRect(x: x, y: center.y - length / 2, width: 1, height: length))
                setFillColor(color(0xffffff, 0.23))
                fill(CGRect(x: x + 1, y: center.y - length / 2, width: 1, height: length))
            }
        }
        iconLayer("05-Thumbwheel", center: center, size: size, anchor: CGPoint(x: 512, y: 905))
    }

    func drawUpdate() {
        lightbox(CGRect(x: 43, y: 24, width: 378, height: 116), radius: 26)
        for x in [132, 332] {
            iconLayer("02-Previous", center: CGPoint(x: x, y: 82), size: 168,
                      anchor: CGPoint(x: 440, y: 433), opacity: 0.68)
        }
        for layer in ["03-Selected", "04-Bicorne"] {
            iconLayer(layer, center: CGPoint(x: 232, y: 82), size: 200, anchor: CGPoint(x: 551, y: 530))
        }
        wheel(at: CGPoint(x: 232, y: 166), size: 184)
    }
}

func render(to url: URL, scale: Int, update: Bool) throws {
    // Allow bleed below the Finder window for varying title bar heights.
    let width = update ? 464 : 600, height = update ? 192 : 380
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = graphics
    let ctx = graphics.cgContext
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    ctx.shade(CGRect(x: 0, y: 0, width: width, height: height), 0,
              [(0, color(0x47464a)), (0.49, color(0x323033)), (1, color(0x1c1a1c))])
    if update { ctx.drawUpdate() } else { ctx.drawInstaller() }
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

let output = CommandLine.arguments[1]
if output == "--update" {
    try render(to: URL(fileURLWithPath: "Resources/Assets.xcassets/UpdateViewer.imageset/UpdateViewer@2x.png"),
               scale: 2, update: true)
} else {
    for scale in 1...2 {
        try render(to: URL(fileURLWithPath: output).appendingPathComponent(scale == 1 ? "bg.png" : "bg@2x.png"),
                   scale: scale, update: false)
    }
}
