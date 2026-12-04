// Draws the Tandem app icon: two linked rings, a landscape one (the Mac) and a portrait one
// (the phone), woven over and under, in Google's four colours on white. One geometry for
// both platforms (a 108-unit grid, as Android adaptive icons use):
//   swift tools/make-icon.swift <out.iconset>              Mac iconset (then iconutil)
//   swift tools/make-icon.swift <out.iconset> <res-dir>    also writes the Android vectors
import AppKit

let blue = "#4285F4", red = "#EA4335", yellow = "#FBBC04", green = "#34A853"
let stroke = 7.5, gap = 2.0

struct Ring { var x0, y0, x1, y1, r: Double }
let mac = Ring(x0: 28, y0: 29, x1: 70, y1: 59, r: 8)   // landscape: the Mac
let phone = Ring(x0: 54, y0: 41, x1: 80, y1: 79, r: 8) // portrait: the phone

func f(_ v: Double) -> String { String(format: "%.2f", v) }

/// Half a ring, clockwise, split at the top-left and bottom-right corners.
/// first: top + right edges; otherwise bottom + left.
func half(_ g: Ring, first: Bool) -> String {
    let c = g.r * 0.7071067811865476
    let tl = (g.x0 + g.r - c, g.y0 + g.r - c), br = (g.x1 - g.r + c, g.y1 - g.r + c)
    let a = "A\(f(g.r)),\(f(g.r)) 0 0 1 "
    if first {
        return "M\(f(tl.0)),\(f(tl.1)) \(a)\(f(g.x0 + g.r)),\(f(g.y0)) L\(f(g.x1 - g.r)),\(f(g.y0)) "
            + "\(a)\(f(g.x1)),\(f(g.y0 + g.r)) L\(f(g.x1)),\(f(g.y1 - g.r)) \(a)\(f(br.0)),\(f(br.1))"
    }
    return "M\(f(br.0)),\(f(br.1)) \(a)\(f(g.x1 - g.r)),\(f(g.y1)) L\(f(g.x0 + g.r)),\(f(g.y1)) "
        + "\(a)\(f(g.x0)),\(f(g.y1 - g.r)) L\(f(g.x0)),\(f(g.y0 + g.r)) \(a)\(f(tl.0)),\(f(tl.1))"
}

/// A short vertical piece of edge x around y, redrawn on top with a white gap around it:
/// the "over" side of a crossing. The coloured piece runs a little past the gap so no seam shows.
func over(x: Double, y: Double, extra: Double = 0) -> String {
    let h = stroke / 2 + extra
    return "M\(f(x)),\(f(y - h)) L\(f(x)),\(f(y + h))"
}

// The rings cross at (mac right edge, phone top) and (phone left edge, mac bottom).
// The Mac's ring passes over at the first and the phone's at the second, so they interlock.
let strokes: [(d: String, color: String, width: Double)] = [
    (half(mac, first: true), blue, stroke), (half(mac, first: false), green, stroke),
    (half(phone, first: true), yellow, stroke), (half(phone, first: false), red, stroke),
    (over(x: mac.x1, y: phone.y0), "#FFFFFF", stroke + 2 * gap), (over(x: mac.x1, y: phone.y0, extra: 1.5), blue, stroke),
    (over(x: phone.x0, y: mac.y1), "#FFFFFF", stroke + 2 * gap), (over(x: phone.x0, y: mac.y1, extra: 1.5), red, stroke),
]

// MARK: Mac

func markSVG() -> Data {
    let paths = strokes.map {
        "<path d=\"\($0.d)\" fill=\"none\" stroke=\"\($0.color)\" stroke-width=\"\(f($0.width))\" stroke-linecap=\"butt\"/>"
    }.joined(separator: "\n")
    return Data("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 108 108\" width=\"108\" height=\"108\">\n\(paths)\n</svg>".utf8)
}

func draw(_ px: Int, mark: NSImage) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    // macOS icon grid: 824/1024 body with ~185/1024 corner radius, a soft shadow below.
    let body = NSRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804)
    let shape = NSBezierPath(roundedRect: body, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.shadowBlurRadius = s * 0.025
    shadow.set()
    NSColor.white.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: .white, ending: NSColor(red: 0xF1 / 255, green: 0xF3 / 255, blue: 0xF4 / 255, alpha: 1))!
        .draw(in: shape, angle: -90)
    // The mark fills more of the Mac body than of an Android mask.
    let side = body.width * 1.2
    mark.draw(in: NSRect(x: body.midX - side / 2, y: body.midY - side / 2, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
guard let mark = NSImage(data: markSVG()) else { fatalError("couldn't render the mark") }
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px, mark: mark).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}

// MARK: Android

if CommandLine.arguments.count > 2 {
    let res = CommandLine.arguments[2]
    // Scaled down around the centre: launcher masks show less than the Mac body does.
    func vector(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <!-- Generated by tools/make-icon.swift -->
        <vector xmlns:android="http://schemas.android.com/apk/res/android"
            android:width="108dp" android:height="108dp"
            android:viewportWidth="108" android:viewportHeight="108">
            <group android:pivotX="54" android:pivotY="54" android:scaleX="0.86" android:scaleY="0.86">
        \(body)
            </group>
        </vector>

        """
    }
    func path(_ d: String, _ color: String, _ width: Double) -> String {
        "        <path android:pathData=\"\(d)\" android:strokeColor=\"#FF\(color.dropFirst())\" android:strokeWidth=\"\(f(width))\" android:strokeLineCap=\"butt\" />"
    }
    let fg = strokes.map { path($0.d, $0.color, $0.width) }.joined(separator: "\n")
    // Themed icons tint one shape: both rings whole, no weave.
    let mono = [half(mac, first: true), half(mac, first: false), half(phone, first: true), half(phone, first: false)]
        .map { path($0, "#000000", stroke) }.joined(separator: "\n")
    try! vector(fg).write(toFile: "\(res)/drawable/ic_launcher_fg.xml", atomically: true, encoding: .utf8)
    try! vector(mono).write(toFile: "\(res)/drawable/ic_launcher_mono.xml", atomically: true, encoding: .utf8)
}
