import SwiftUI

/// Android 16/17's status-bar battery: the percentage inside a rounded body, the level
/// shown by the fill, green with a bolt while charging, red when low.
struct AndroidBattery: View {
    let level: Int
    var charging = false
    var vertical = false
    var height: CGFloat = 22
    /// Number size relative to the body height.
    var digits: CGFloat = 0.7
    @ObservedObject private var p = Palette.shared

    private var fill: Color {
        if charging { return Color(red: 0.20, green: 0.78, blue: 0.35) }
        if level <= 20 { return Color(red: 0.92, green: 0.26, blue: 0.21) }
        return p.onSurface
    }

    private var digitColor: Color {
        charging || level <= 20 ? .black.opacity(0.85) : (p.dark ? .black : .white)
    }

    var body: some View {
        let frac = CGFloat(max(0, min(100, level))) / 100
        let bodyW = vertical ? height * 0.58 : height * 1.9
        let bodyH = vertical ? height : height
        let r = min(bodyW, bodyH) * 0.28
        HStack(spacing: 1.5) {
            ZStack {
                if vertical {
                    VStack(spacing: height * 0.04) {
                        Capsule().fill(p.onSurface.opacity(0.35)).frame(width: bodyW * 0.42, height: height * 0.07)
                        battery(frac, bodyW, bodyH * 0.89, r)
                    }
                } else {
                    HStack(spacing: height * 0.06) {
                        battery(frac, bodyW, bodyH, r)
                        Capsule().fill(p.onSurface.opacity(0.35)).frame(width: height * 0.1, height: bodyH * 0.38)
                    }
                }
            }
            if charging {
                Image(systemName: "bolt.fill").font(.system(size: height * (vertical ? 0.34 : 0.55), weight: .black))
                    .foregroundStyle(p.onSurface)
            }
        }
        .animation(.m3, value: level)
        .animation(.m3, value: charging)
    }

    private func battery(_ frac: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(p.onSurface.opacity(0.32))
            GeometryReader { g in
                // Fill grows left→right (horizontal) or bottom→top (vertical).
                let rect = vertical ? CGRect(x: 0, y: g.size.height * (1 - frac), width: g.size.width, height: g.size.height * frac)
                    : CGRect(x: 0, y: 0, width: g.size.width * frac, height: g.size.height)
                Rectangle().fill(fill).frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
            }
            .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
            Text("\(level)")
                .font(Font(nsFont(vertical ? h * 0.4 : h * digits, .heavy)))
                .monospacedDigit()
                .minimumScaleFactor(0.5)
                .foregroundStyle(level >= 35 || vertical ? digitColor : p.onSurface)
                .contentTransition(.numericText())
        }
        .frame(width: w, height: h)
    }
}
