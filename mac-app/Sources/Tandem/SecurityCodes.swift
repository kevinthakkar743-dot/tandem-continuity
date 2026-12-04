import AppKit
import SwiftUI

/// Security codes from the phone (texts and emails with a one-time code): a card at the top
/// right with the code, Copy, and Fill (types it into the field you're in). By default the
/// code is also copied right away, kept out of clipboard managers, and cleared after 2 min.
/// Codes are never logged.
final class CodeMoment: ObservableObject {
    static let shared = CodeMoment()

    struct Item: Equatable {
        let id = UUID()
        let code: String
        let pkg: String
        let app: String
        let title: String
        let key: String
    }

    @Published private(set) var current: Item?
    @Published private(set) var copied = false
    @Published private(set) var filled = false
    /// Notifications whose code is on the card: no second, generic card for them.
    private var keys: [String: Date] = [:]

    static var autoCopy: Bool {
        UserDefaults.standard.object(forKey: "codes.autoCopy") as? Bool ?? true
    }

    func show(code: String, pkg: String, app: String, title: String, key: String) {
        keys[key] = Date()
        let item = Item(code: code, pkg: pkg, app: app, title: title, key: key)
        withAnimation(.m3Bouncy) {
            current = item
            copied = false
            filled = false
        }
        log("security code from \(app)") // never the code itself
        if Self.autoCopy { copy() }
        HeadsUp.shared.present()
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            if self?.current?.id == item.id { self?.dismiss() }
        }
    }

    /// True for a notification whose code is already on the card.
    func covers(_ key: String) -> Bool {
        guard let at = keys[key] else { return false }
        return Date().timeIntervalSince(at) < 120
    }

    func copy() {
        guard let item = current else { return }
        Phone.shared.copyQuietly(item.code, clearAfter: 120)
        withAnimation(.m3) { copied = true }
    }

    /// Types the code into the focused field of the app in front (this card doesn't take focus).
    func fill() {
        guard let item = current else { return }
        guard AXIsProcessTrusted() else {
            copy()
            HeadsUp.shared.info("Code copied", "Allow Tandem in Accessibility settings to fill codes for you.", action: "Open Settings") {
                Trackpad.requestPermission()
            }
            return
        }
        Self.type(item.code)
        withAnimation(.m3) { filled = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            if self?.current?.id == item.id { self?.dismiss() }
        }
    }

    func dismiss() {
        withAnimation(.m3) { current = nil }
        HeadsUp.shared.settle()
    }

    private static func type(_ text: String) {
        let source = CGEventSource(stateID: .hidSystemState)
        for unit in text.utf16 {
            var u = unit
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u)
                e?.post(tap: .cghidEventTap)
            }
            usleep(6000)
        }
    }
}

struct CodeCard: View {
    @ObservedObject var m = CodeMoment.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var hover = false

    var body: some View {
        if let item = m.current {
            HStack(spacing: 12) {
                ZStack {
                    MShape.cookie9.shape.fill(p.primaryContainer)
                    if let icon = phone.icons[item.pkg] {
                        Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "key.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(p.onPrimaryContainer)
                    }
                }
                .frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Security code")
                        .font(.gs(12)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
                    Text(Self.spaced(item.code))
                        .font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
                        .tracking(1.5).foregroundStyle(p.onSurface).lineLimit(1)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button(m.copied ? "Copied" : "Copy") { m.copy() }.buttonStyle(FilledButton(tonal: true))
                Button(m.filled ? "Filled" : "Fill") { m.fill() }.buttonStyle(FilledButton(tonal: false))
            }
            .padding(12)
            .glass(26)
            .overlay(alignment: .topLeading) {
                if hover {
                    Button { m.dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(p.onSurfaceVariant)
                            .frame(width: 20, height: 20).background(Circle().fill(p.cardHigh))
                    }
                    .buttonStyle(.plain).offset(x: -6, y: -6).transition(.opacity)
                }
            }
            .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
            .onHover { h in withAnimation(.m3) { hover = h } }
            .transition(.move(edge: .trailing).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
        }
    }

    /// "482913" reads as "482 913"; 4-5 digit codes as they are.
    static func spaced(_ code: String) -> String {
        guard code.count >= 6, code.allSatisfy(\.isNumber) else { return code }
        let mid = code.index(code.startIndex, offsetBy: code.count / 2)
        return code[..<mid] + "\u{2009}" + code[mid...]
    }
}
