import AppKit
import ImageIO
import SwiftUI

/// Material You on the Mac: a tonal palette generated from the desktop wallpaper's
/// dominant hue, the way Android derives its colors from the wallpaper. Panels are
/// real behind-window blur tinted with these tones.
final class Palette: ObservableObject {
    static let shared = Palette()

    @Published private(set) var hue: Double = 0.6
    @Published private(set) var dark = true

    private init() {
        refresh()
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen), let h = Self.dominantHue(url) {
            hue = h
        }
    }

    /// Saturation- and brightness-weighted hue average over a 48 px thumbnail.
    static func dominantHue(_ url: URL) -> Double? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 48,
              ] as CFDictionary) else { return nil }
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var x = 0.0, y = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = NSColor(red: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1)
            var hh: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&hh, saturation: &s, brightness: &b, alpha: &a)
            let weight = Double(s * s * b)
            x += cos(Double(hh) * 2 * .pi) * weight
            y += sin(Double(hh) * 2 * .pi) * weight
        }
        if abs(x) + abs(y) < 0.5 { return nil } // greyscale wallpaper: keep the current hue
        var hue = atan2(y, x) / (2 * .pi)
        if hue < 0 { hue += 1 }
        return hue
    }

    private func tone(_ s: Double, _ b: Double, _ a: Double = 1) -> Color {
        Color(hue: hue, saturation: s, brightness: b, opacity: a)
    }

    // Material roles, dark and light, as HSB tones of the seed hue.
    var primary: Color { dark ? tone(0.38, 0.98) : tone(0.85, 0.58) }
    var onPrimary: Color { dark ? tone(0.9, 0.3) : .white }
    var primaryContainer: Color { dark ? tone(0.55, 0.42) : tone(0.22, 0.97) }
    var onPrimaryContainer: Color { dark ? tone(0.15, 1) : tone(0.9, 0.22) }
    var secondaryContainer: Color { dark ? tone(0.28, 0.36, 0.9) : tone(0.14, 0.95, 0.9) }
    var onSecondaryContainer: Color { dark ? tone(0.1, 0.95) : tone(0.6, 0.2) }
    var onSurface: Color { dark ? tone(0.04, 0.97) : tone(0.5, 0.12) }
    var onSurfaceVariant: Color { dark ? tone(0.1, 0.8) : tone(0.3, 0.32) }
    /// Glass tint laid over the blur.
    var glass: Color { dark ? tone(0.5, 0.2, 0.62) : tone(0.16, 0.93, 0.62) }
    /// Cards inside glass panels.
    var card: Color { dark ? tone(0.38, 0.34, 0.55) : tone(0.08, 1, 0.6) }
    var cardHigh: Color { dark ? tone(0.32, 0.42, 0.6) : tone(0.05, 1, 0.85) }
    var outline: Color { dark ? tone(0.15, 1, 0.12) : tone(0.3, 0.3, 0.12) }
}

// MARK: - type

enum Fonts {
    static func register() {
        if let url = Bundle.main.url(forResource: "google_sans_flex", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Font {
    /// Google Sans Flex at a size and weight (falls back to the system font if missing).
    static func gs(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .medium: name = "Medium"
        case .semibold: name = "SemiBold"
        case .bold, .heavy, .black: name = "Bold"
        case .light, .thin, .ultraLight: name = "Light"
        default: name = "Regular"
        }
        return .custom("GoogleSansFlex-\(name)", size: size)
    }
}

func nsFont(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    let traits: [NSFontDescriptor.TraitKey: Any] = [.weight: weight]
    let d = NSFontDescriptor(fontAttributes: [.family: "Google Sans Flex", .traits: traits])
    if let f = NSFont(descriptor: d, size: size), f.familyName == "Google Sans Flex" { return f }
    return .systemFont(ofSize: size, weight: weight)
}

// MARK: - glass

/// Behind-window blur (what Googlebook's panels are), tinted with the palette.
struct Glass: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// Offscreen snapshots can't render NSViews (blur, scroll views).
var snapshotting = false

struct GlassBackground: ViewModifier {
    @ObservedObject var p = Palette.shared
    var radius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(p.glass)
            .background { if !snapshotting { Glass() } }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

extension View {
    func glass(_ radius: CGFloat = 28) -> some View { modifier(GlassBackground(radius: radius)) }
}

/// Material 3 standard spring.
extension Animation {
    static let m3 = Animation.spring(response: 0.42, dampingFraction: 0.82)
    static let m3Fast = Animation.spring(response: 0.3, dampingFraction: 0.86)
    static let m3Bouncy = Animation.spring(response: 0.5, dampingFraction: 0.62)
}
