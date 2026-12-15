// Draws the two apps' icons as vector shapes and saves them as Icons/App.icns and Icons/Wallpaper.icns, which build.sh copies into
// the apps. Run it from swift/ after changing the drawing: swift scripts/icons.swift
import AppKit

func colour(_ hex: Int) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
}

func gradient(_ colours: [Int]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colours.map(colour) as CFArray, locations: nil)!
}

/// Fills a path with a gradient from one point to another.
func fill(_ c: CGContext, _ path: CGPath, _ colours: [Int], from: CGPoint, to: CGPoint) {
    c.saveGState()
    c.addPath(path)
    c.clip()
    c.drawLinearGradient(gradient(colours), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
}

/// The disc as it looks from just above its plane: a flat ellipse across the front, and the far side bent up over the hole.
func brim() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: -78))

    for side in [1.0, -1.0] {   // out along the front, round the tip and up to the top; then the same backwards
        let curves: [[(Double, Double)]] = [
            [(0, -78), (200, -78), (384, -64), (384, -38)],
            [(384, -38), (384, -18), (336, -6), (290, 12)],
            [(290, 12), (244, 30), (222, 72), (200, 108)],
            [(200, 108), (160, 173), (84, 218), (0, 218)],
        ]
        let ordered = side > 0 ? curves : curves.reversed().map { $0.reversed() }

        for curve in ordered {
            let p = curve.map { CGPoint(x: side * $0.0, y: $0.1) }
            path.addCurve(to: p[3], control1: p[1], control2: p[2])
        }
    }

    path.closeSubpath()
    return path
}

/// The black hole: its shadow, the disc bent round it, and the thin arc of light from the disc's underside below. The side
/// coming towards you is brighter.
func hole(_ c: CGContext, at centre: CGPoint, scale: Double) {
    let light = [0xFFF6DC, 0xFFC15A, 0xF4602F, 0xC2315A]
    let left = CGPoint(x: -340, y: 0)
    let right = CGPoint(x: 340, y: 0)
    let shadow = CGPath(ellipseIn: CGRect(x: -148, y: -148, width: 296, height: 296), transform: nil)

    c.saveGState()
    c.translateBy(x: centre.x, y: centre.y)
    c.rotate(by: -0.55)
    c.scaleBy(x: scale, y: scale)

    c.setFillColor(colour(0x000000))
    c.addPath(shadow)
    c.fillPath()

    let arc = CGMutablePath()
    arc.addArc(center: .zero, radius: 200, startAngle: -2.52, endAngle: -0.62, clockwise: false)
    fill(c, arc.copy(strokingWithWidth: 30, lineCap: .round, lineJoin: .round, miterLimit: 1), light, from: left, to: right)
    fill(c, brim(), light, from: left, to: right)

    // the shadow again, above the disc's near side
    let above = CGMutablePath()
    above.move(to: CGPoint(x: -200, y: -10))
    above.addQuadCurve(to: CGPoint(x: 200, y: -10), control: CGPoint(x: 0, y: -38))
    above.addLine(to: CGPoint(x: 200, y: 200))
    above.addLine(to: CGPoint(x: -200, y: 200))
    above.closeSubpath()
    c.addPath(above)
    c.clip()
    c.addPath(shadow)
    c.fillPath()
    c.restoreGState()
}

/// The rounded square every Mac icon sits on (Apple's grid: 824 of 1024 points).
func tile(_ c: CGContext, _ colours: [Int]) {
    let shape = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
    fill(c, shape, colours, from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
}

func app(_ c: CGContext) {
    tile(c, [0x000000, 0x000000])
    hole(c, at: CGPoint(x: 512, y: 512), scale: 1)
}

func wallpaper(_ c: CGContext) {
    tile(c, [0x7C6CF2, 0x3A2A9C])

    c.setFillColor(colour(0xECE9FF))
    c.fill(CGRect(x: 462, y: 236, width: 100, height: 100))
    c.addPath(CGPath(roundedRect: CGRect(x: 372, y: 216, width: 280, height: 40), cornerWidth: 20, cornerHeight: 20, transform: nil))
    c.addPath(CGPath(roundedRect: CGRect(x: 192, y: 316, width: 640, height: 460), cornerWidth: 64, cornerHeight: 64, transform: nil))
    c.fillPath()

    let screen = CGPath(roundedRect: CGRect(x: 222, y: 346, width: 580, height: 400), cornerWidth: 38, cornerHeight: 38, transform: nil)
    fill(c, screen, [0x2A2350, 0x0B0918], from: CGPoint(x: 512, y: 746), to: CGPoint(x: 512, y: 346))
    hole(c, at: CGPoint(x: 512, y: 546), scale: 0.66)
}

func png(_ size: Int, _ draw: (CGContext) -> Void) -> Data {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)
    draw(c)
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

func save(_ name: String, _ draw: (CGContext) -> Void) throws {
    let files = FileManager.default
    let set = files.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).iconset")
    try files.createDirectory(at: set, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: set) }

    for points in [16, 32, 128, 256, 512] {
        try png(points, draw).write(to: set.appendingPathComponent("icon_\(points)x\(points).png"))
        try png(points * 2, draw).write(to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
    }

    try files.createDirectory(atPath: "Icons", withIntermediateDirectories: true)
    let pack = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                               arguments: ["-c", "icns", set.path, "-o", "Icons/\(name).icns"])
    pack.waitUntilExit()
    guard pack.terminationStatus == 0 else { fatalError("iconutil failed for \(name)") }
}

try save("App", app)
try save("Wallpaper", wallpaper)
