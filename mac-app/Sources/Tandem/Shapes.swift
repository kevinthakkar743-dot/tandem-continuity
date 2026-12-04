import SwiftUI

/// Material 3 Expressive shapes (MaterialShapes) as rounded polygons, and morphs between
/// them, built the same way androidx.graphics.shapes builds them: polygon or star
/// vertices with circular corner rounding, sampled to a fixed point count so any two
/// shapes can be interpolated.
enum MShape: CaseIterable {
    case circle, cookie9, cookie4, clover4, sunny, softBurst, pentagon, pill, gem

    private static let samples = 240

    /// Outline points on a unit-radius shape centred at 0,0, starting at angle 0.
    var points: [CGPoint] { MShape.cache[self]! }

    private static let cache: [MShape: [CGPoint]] = {
        var c: [MShape: [CGPoint]] = [:]
        for s in MShape.allCases { c[s] = s.build() }
        return c
    }()

    private func build() -> [CGPoint] {
        switch self {
        case .circle: return (0 ..< Self.samples).map { i in
            let a = Double(i) / Double(Self.samples) * 2 * .pi
            return CGPoint(x: cos(a), y: sin(a))
        }
        case .cookie9: return Self.star(9, inner: 0.80, roundOuter: 0.32, roundInner: 0.32)
        case .cookie4: return Self.star(4, inner: 0.72, roundOuter: 0.55, roundInner: 0.4)
        case .clover4: return Self.star(4, inner: 0.35, roundOuter: 0.62, roundInner: 0.15)
        case .sunny: return Self.star(8, inner: 0.82, roundOuter: 0.16, roundInner: 0.16)
        case .softBurst: return Self.star(10, inner: 0.70, roundOuter: 0.14, roundInner: 0.10)
        case .pentagon: return Self.polygon(5, rounding: 0.28)
        case .gem: return Self.polygon(6, rounding: 0.3)
        case .pill: return Self.resample((0 ..< 360).map { i in
            // superellipse-ish capsule
            let a = Double(i) / 360 * 2 * .pi
            let x = cos(a), y = sin(a) * 0.62
            return CGPoint(x: x, y: y)
        })
        }
    }

    private static func polygon(_ n: Int, rounding: Double) -> [CGPoint] {
        let v = (0 ..< n).map { i -> CGPoint in
            let a = Double(i) / Double(n) * 2 * .pi - .pi / 2
            return CGPoint(x: cos(a), y: sin(a))
        }
        return rounded(v, radii: Array(repeating: rounding, count: n))
    }

    private static func star(_ n: Int, inner: Double, roundOuter: Double, roundInner: Double) -> [CGPoint] {
        var v: [CGPoint] = []
        var r: [Double] = []
        for i in 0 ..< n * 2 {
            let a = Double(i) / Double(n * 2) * 2 * .pi - .pi / 2
            let rad = i % 2 == 0 ? 1.0 : inner
            v.append(CGPoint(x: cos(a) * rad, y: sin(a) * rad))
            r.append(i % 2 == 0 ? roundOuter : roundInner)
        }
        return rounded(v, radii: r)
    }

    /// Polygon with circular corner rounding, then resampled evenly and normalised.
    private static func rounded(_ v: [CGPoint], radii: [Double]) -> [CGPoint] {
        let n = v.count
        var out: [CGPoint] = []
        func len(_ p: CGPoint) -> Double { hypot(p.x, p.y) }
        for i in 0 ..< n {
            let prev = v[(i - 1 + n) % n], cur = v[i], next = v[(i + 1) % n]
            let a = CGPoint(x: prev.x - cur.x, y: prev.y - cur.y), b = CGPoint(x: next.x - cur.x, y: next.y - cur.y)
            let la = len(a), lb = len(b)
            let ua = CGPoint(x: a.x / la, y: a.y / la), ub = CGPoint(x: b.x / lb, y: b.y / lb)
            let cosT = max(-1, min(1, ua.x * ub.x + ua.y * ub.y))
            let half = acos(cosT) / 2
            // Tangent distance, clamped so neighbouring roundings never overlap.
            var d = radii[i] / tan(half)
            d = min(d, la * 0.5, lb * 0.5)
            let r = d * tan(half)
            let t1 = CGPoint(x: cur.x + ua.x * d, y: cur.y + ua.y * d)
            let t2 = CGPoint(x: cur.x + ub.x * d, y: cur.y + ub.y * d)
            let bis = CGPoint(x: ua.x + ub.x, y: ua.y + ub.y)
            let lbis = len(bis)
            let center = CGPoint(x: cur.x + bis.x / lbis * (r / sin(half)), y: cur.y + bis.y / lbis * (r / sin(half)))
            var s = atan2(t1.y - center.y, t1.x - center.x)
            var e = atan2(t2.y - center.y, t2.x - center.x)
            // take the short way round
            var delta = e - s
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }
            e = s + delta
            let steps = 24
            for k in 0 ... steps {
                let ang = s + (e - s) * Double(k) / Double(steps)
                out.append(CGPoint(x: center.x + cos(ang) * r, y: center.y + sin(ang) * r))
            }
            s = e
        }
        return resample(out)
    }

    /// Even arc-length resampling, starting at the point nearest angle 0, normalised to radius ≤ 1.
    private static func resample(_ pts: [CGPoint]) -> [CGPoint] {
        var cum: [Double] = [0]
        for i in 1 ... pts.count {
            let a = pts[i - 1], b = pts[i % pts.count]
            cum.append(cum[i - 1] + hypot(b.x - a.x, b.y - a.y))
        }
        let total = cum.last!
        var res: [CGPoint] = []
        var j = 0
        for k in 0 ..< samples {
            let target = total * Double(k) / Double(samples)
            while j < pts.count - 1 && cum[j + 1] < target { j += 1 }
            let a = pts[j], b = pts[(j + 1) % pts.count]
            let seg = cum[j + 1] - cum[j]
            let t = seg > 0 ? (target - cum[j]) / seg : 0
            res.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        // start at angle ~0 so morphs line up
        let start = res.indices.min { abs(atan2(res[$0].y, res[$0].x)) < abs(atan2(res[$1].y, res[$1].x)) } ?? 0
        res = Array(res[start...] + res[..<start])
        let maxR = res.map { hypot($0.x, $0.y) }.max() ?? 1
        return res.map { CGPoint(x: $0.x / maxR, y: $0.y / maxR) }
    }
}

/// A shape that is `progress` of the way from `from` to `to`, rotated by `rotation` radians.
struct Morph: Shape {
    var from: MShape
    var to: MShape
    var progress: Double
    var rotation: Double = 0

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(progress, rotation) }
        set {
            progress = newValue.first
            rotation = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let a = from.points, b = to.points
        let r = min(rect.width, rect.height) / 2
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let cr = cos(rotation), sr = sin(rotation)
        var p = Path()
        for i in 0 ..< a.count {
            let x = a[i].x + (b[i].x - a[i].x) * progress
            let y = a[i].y + (b[i].y - a[i].y) * progress
            let pt = CGPoint(x: c.x + (x * cr - y * sr) * r, y: c.y + (x * sr + y * cr) * r)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

extension MShape {
    var shape: Morph { Morph(from: self, to: self, progress: 0) }
}

/// Material 3 Expressive LoadingIndicator: the active shape morphs through a sequence of
/// MaterialShapes while rotating, optionally inside a circular container.
struct LoadingIndicator: View {
    var size: CGFloat = 48
    var contained = false
    var color: Color?
    @ObservedObject private var p = Palette.shared

    private static let sequence: [MShape] = [.softBurst, .cookie9, .pentagon, .pill, .sunny, .cookie4, .gem]

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let step = 0.65
            let idx = Int(t / step)
            let f = (t / step) - Double(idx)
            let progress = Self.springEase(f)
            let from = Self.sequence[idx % Self.sequence.count]
            let to = Self.sequence[(idx + 1) % Self.sequence.count]
            let rotation = (Double(idx) + progress) * (.pi / 2) + t * 0.6
            ZStack {
                if contained {
                    Circle().fill(p.primaryContainer)
                }
                Morph(from: from, to: to, progress: progress, rotation: rotation)
                    .fill(color ?? (contained ? p.onPrimaryContainer : p.primary))
                    .padding(contained ? size * 0.2 : size * 0.06)
            }
            .frame(width: size, height: size)
        }
    }

    /// Fast-out spring with a small overshoot, like M3's expressive spatial spring.
    static func springEase(_ x: Double) -> Double {
        let t = min(max(x / 0.75, 0), 1)
        return 1 - exp(-6.5 * t) * cos(7.5 * t)
    }
}

/// A slowly morphing, glowing hero shape (Gemini / Android 17 style).
struct GlowShape<Content: View>: View {
    var size: CGFloat
    var shapes: [MShape] = [.cookie9, .clover4, .sunny, .cookie4]
    var period: Double = 2.4
    var glow: Double = 1
    @ViewBuilder var content: () -> Content
    @ObservedObject private var p = Palette.shared

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let idx = Int(t / period)
            let f = (t / period) - Double(idx)
            let progress = f < 0.55 ? 0 : LoadingIndicator.springEase((f - 0.55) / 0.45)
            let shape = Morph(from: shapes[idx % shapes.count], to: shapes[(idx + 1) % shapes.count],
                              progress: min(progress, 1.05), rotation: t * 0.25)
            ZStack {
                shape.fill(p.primary).blur(radius: size * 0.12).opacity(0.55 * glow)
                shape.fill(
                    RadialGradient(colors: [p.primary.opacity(0.85), p.primary], center: UnitPoint(x: 0.35, y: 0.3),
                                   startRadius: 0, endRadius: size * 0.7)
                )
                content()
            }
            .frame(width: size, height: size)
        }
    }
}

/// Android's share glyph (Material "share": three dots joined by two lines). SF Symbols
/// has nothing like it; Tandem uses it wherever something is sent to the phone.
struct ShareGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width, size.height) / 24
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            var lines = Path()
            lines.move(to: pt(8.6, 13.5)); lines.addLine(to: pt(15.4, 17.5))
            lines.move(to: pt(15.4, 6.5)); lines.addLine(to: pt(8.6, 10.5))
            ctx.stroke(lines, with: .foreground, style: StrokeStyle(lineWidth: 2 * k, lineCap: .round))
            for (x, y) in [(18.0, 5.0), (6.0, 12.0), (18.0, 19.0)] {
                ctx.fill(Path(ellipseIn: CGRect(x: (x - 3) * k, y: (y - 3) * k, width: 6 * k, height: 6 * k)), with: .foreground)
            }
        }
    }
}

/// An SF Symbol, or one of Tandem's own glyphs by name ("android.share").
struct Glyph: View {
    let name: String
    var size: CGFloat
    var weight: Font.Weight = .medium

    init(_ name: String, size: CGFloat, weight: Font.Weight = .medium) {
        self.name = name
        self.size = size
        self.weight = weight
    }

    var body: some View {
        if name == "android.share" {
            ShareGlyph().frame(width: size * 1.15, height: size * 1.15)
        } else {
            Image(systemName: name).font(.system(size: size, weight: weight))
        }
    }
}
