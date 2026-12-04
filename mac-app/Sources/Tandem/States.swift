import AppKit
import SwiftUI

/// Tandem's state language (DESIGN-STATES.md): one orb whose *shape* carries the meaning
/// and morphs between states, plus panel / banner / chip layouts and strict copy.
enum StateTone: Equatable {
    case idle, working, success, attention, error, offline

    var shape: MShape {
        switch self {
        case .idle, .offline: .circle
        case .working: .cookie9
        case .success: .cookie9
        case .attention: .sunny
        case .error: .softBurst
        }
    }
}

struct StateOrb: View {
    var tone: StateTone
    var symbol: String? = nil
    var size: CGFloat = 88
    @ObservedObject private var p = Palette.shared
    @State private var from: MShape = .circle
    @State private var to: MShape = .circle
    @State private var progress: Double = 1
    @State private var pop: CGFloat = 1
    @State private var shake: CGFloat = 0
    @State private var tilt: Double = 0
    @State private var breathe = false

    private var fill: Color {
        switch tone {
        case .idle, .offline: p.cardHigh
        case .working: p.primaryContainer
        case .success: p.primary
        case .attention: p.dark ? Color(hue: (p.hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.35, brightness: 0.4) : Color(hue: (p.hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.25, brightness: 0.95)
        case .error: p.dark ? Color(red: 0.42, green: 0.13, blue: 0.14) : Color(red: 1, green: 0.85, blue: 0.84)
        }
    }

    private var ink: Color {
        switch tone {
        case .idle, .offline: p.onSurfaceVariant
        case .working: p.primary
        case .success: p.onPrimary
        case .attention: p.onSurface
        case .error: p.dark ? Color(red: 1, green: 0.85, blue: 0.84) : Color(red: 0.55, green: 0.05, blue: 0.05)
        }
    }

    var body: some View {
        ZStack {
            if tone == .working {
                LoadingIndicator(size: size, contained: true)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            } else {
                Morph(from: from, to: to, progress: progress, rotation: tilt)
                    .fill(fill)
                    .overlay {
                        if tone == .offline {
                            Circle().strokeBorder(style: StrokeStyle(lineWidth: max(1.5, size * 0.03), dash: [size * 0.06, size * 0.05]))
                                .foregroundStyle(p.outline.opacity(3))
                        }
                    }
                    .scaleEffect(breathe ? 0.97 : 1)
                if let symbol {
                    Image(systemName: symbol).font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(ink)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(pop)
        .offset(x: shake)
        .opacity(tone == .offline ? 0.75 : 1)
        .onAppear { enter(tone, animated: false) }
        .onChange(of: tone) { _, t in enter(t, animated: true) }
    }

    private func enter(_ t: StateTone, animated: Bool) {
        // Morph from wherever we are to this tone's shape.
        from = to
        to = t.shape
        progress = 0
        withAnimation(animated ? .m3Bouncy : nil) { progress = 1 }
        breathe = false
        tilt = 0
        switch t {
        case .idle:
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) { breathe = true }
        case .success:
            pop = 0.6
            withAnimation(.spring(response: 0.45, dampingFraction: 0.5)) { pop = 1 }
            if animated { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
        case .attention:
            withAnimation(.spring(response: 0.25, dampingFraction: 0.3)) { tilt = .pi / 14 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { withAnimation(.m3Bouncy) { tilt = 0 } }
        case .error:
            for (i, x) in [10.0, -8, 6, -4, 2, 0].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.06) { withAnimation(.easeOut(duration: 0.06)) { shake = x } }
            }
            if animated { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
        default:
            break
        }
    }
}

struct StateAction {
    let title: String
    var primary = true
    let run: () -> Void
}

/// Orb, title, body, actions; centred. Zero states, connection states, blocking errors.
struct StatePanel<Extra: View>: View {
    var tone: StateTone
    var symbol: String?
    var title: String
    var message: String?
    var actions: [StateAction] = []
    var orbSize: CGFloat = 88
    @ViewBuilder var extra: () -> Extra
    @ObservedObject private var p = Palette.shared

    var body: some View {
        VStack(spacing: 0) {
            StateOrb(tone: tone, symbol: symbol, size: orbSize).padding(.bottom, 16)
            Text(title).font(.gs(20)).foregroundStyle(p.onSurface).multilineTextAlignment(.center)
                .contentTransition(.opacity)
            if let message {
                Text(message).font(.gs(14)).foregroundStyle(p.onSurfaceVariant).multilineTextAlignment(.center)
                    .lineLimit(3).padding(.top, 8).frame(maxWidth: 380)
                    .contentTransition(.opacity)
            }
            extra().padding(.top, 16)
            if !actions.isEmpty {
                HStack(spacing: 10) {
                    ForEach(actions.indices, id: \.self) { i in
                        Button(actions[i].title, action: actions[i].run).buttonStyle(FilledButton(tonal: !actions[i].primary))
                    }
                }
                .padding(.top, 20)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28).padding(.horizontal, 20)
        .animation(.m3, value: title)
        .animation(.m3, value: message)
    }
}

extension StatePanel where Extra == EmptyView {
    init(tone: StateTone, symbol: String?, title: String, message: String? = nil, actions: [StateAction] = [], orbSize: CGFloat = 88) {
        self.init(tone: tone, symbol: symbol, title: title, message: message, actions: actions, orbSize: orbSize) { EmptyView() }
    }
}

/// One line over content that is still shown (e.g. "Reconnecting…").
struct StateBanner: View {
    var tone: StateTone
    var symbol: String?
    var title: String
    var action: StateAction?
    @ObservedObject private var p = Palette.shared

    var body: some View {
        HStack(spacing: 12) {
            StateOrb(tone: tone, symbol: symbol, size: 36)
            Text(title).font(.gs(14, .medium)).foregroundStyle(p.onSurface)
            Spacer()
            if let action { Button(action.title, action: action.run).buttonStyle(FilledButton(tonal: true)) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(p.cardHigh, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// Tiny orb + label for headers and checklists.
struct StateChip: View {
    var tone: StateTone
    var symbol: String?
    var label: String
    @ObservedObject private var p = Palette.shared

    var body: some View {
        HStack(spacing: 8) {
            StateOrb(tone: tone, symbol: symbol, size: 22)
            Text(label).font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
        }
    }
}

// MARK: - connection phase

extension Phone {
    enum Phase: Equatable {
        case unpaired
        case looking(seconds: Int)
        case reconnecting
        case unreachable
        case mismatch
        case connected
    }

    /// Where the connection is, per the lifecycle in DESIGN-STATES.md.
    var phase: Phase {
        if linkState == .unpaired { return .unpaired }
        if connected { return .connected }
        if authMismatch { return .mismatch }
        let down = Int(downFor)
        if wasConnectedThisLaunch, down < 20 { return .reconnecting }
        if down < 30 { return .looking(seconds: down) }
        return .unreachable
    }
}

/// The connection lifecycle, minimal: the phone in its icon container with a small badge
/// for what's wrong (Wi-Fi, Bluetooth, pairing), a word or two, and what you can do.
struct ConnectionStatePanel: View {
    var compact = false
    var openSetup: () -> Void
    @ObservedObject var phone = Phone.shared
    @ObservedObject private var p = Palette.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            content
                .frame(maxWidth: .infinity)
                .padding(.vertical, compact ? 22 : 34).padding(.horizontal, 20)
                .animation(.m3, value: phone.phase)
        }
    }

    @ViewBuilder private var content: some View {
        let size: CGFloat = compact ? 76 : 104
        VStack(spacing: 14) {
            switch phone.phase {
            case .unpaired:
                DeviceIcon(symbol: "smartphone", badge: nil, size: size)
                Label2("Connect your phone")
                Button("Set up", action: openSetup).buttonStyle(FilledButton())
            case .looking, .reconnecting:
                LoadingIndicator(size: size)
                Label2(phone.phase == .reconnecting ? "Reconnecting…" : "Connecting…")
            case .unreachable:
                DeviceIcon(symbol: "smartphone", badge: badge, size: size)
                Label2("Not connected")
                HStack(spacing: 8) {
                    Button("Try again") { phone.retryNow() }.buttonStyle(FilledButton())
                    Button("Use hotspot") { MacState.shared.useHotspot() }.buttonStyle(FilledButton(tonal: true))
                }
            case .mismatch:
                DeviceIcon(symbol: "smartphone", badge: .symbol("exclamationmark"), size: size)
                Label2("Paired with another device")
                Button("Pair again", action: openSetup).buttonStyle(FilledButton())
            case .connected:
                DeviceIcon(symbol: "smartphone", badge: .symbol("checkmark"), size: size, on: true)
                Label2("Connected")
            }
        }
    }

    /// What's stopping it: this Mac's Wi-Fi, then Bluetooth, else just "no link".
    private var badge: DeviceIcon.Badge {
        if !MacState.shared.wifiOn { return .symbol("wifi.slash") }
        if !BleBackup.shared.bluetoothOn { return .bluetoothOff }
        return .symbol("wifi.slash")
    }
}

private struct Label2: View {
    var text: String
    @ObservedObject private var p = Palette.shared
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.gs(15, .medium)).foregroundStyle(p.onSurfaceVariant).contentTransition(.opacity)
    }
}

/// A device glyph in the same circular container the tiles use, with an optional badge.
struct DeviceIcon: View {
    enum Badge: Equatable { case symbol(String), bluetoothOff, bluetoothOn }
    var symbol: String
    var badge: Badge?
    var size: CGFloat
    var on = false
    @ObservedObject private var p = Palette.shared

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: symbol).font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(on ? p.onPrimaryContainer : p.onSurfaceVariant)
                .frame(width: size, height: size)
                .background(on ? p.primaryContainer : p.cardHigh, in: Circle())
            if let badge {
                Group {
                    switch badge {
                    case let .symbol(name):
                        Image(systemName: name).font(.system(size: size * 0.15, weight: .bold))
                    case .bluetoothOff:
                        BluetoothGlyph(slashed: true).frame(width: size * 0.2, height: size * 0.2)
                    case .bluetoothOn:
                        BluetoothGlyph().frame(width: size * 0.2, height: size * 0.2)
                    }
                }
                .foregroundStyle(on ? p.onPrimary : p.onSurface)
                .frame(width: size * 0.36, height: size * 0.36)
                .background(on ? p.primary : p.cardHigh, in: Circle())
                .overlay(Circle().strokeBorder(p.card, lineWidth: max(2, size * 0.035)))
                .offset(x: size * 0.02, y: size * 0.02)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.m3Bouncy, value: badge)
    }
}

/// The Bluetooth rune (SF Symbols has none), optionally struck through.
struct BluetoothGlyph: View {
    var slashed = false
    var body: some View {
        Canvas { ctx, size in
            let k = min(size.width, size.height) / 24
            func pt(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * k, y: y * k) }
            var rune = Path()
            rune.addLines([pt(17.71, 7.71), pt(12, 2), pt(11, 2), pt(11, 9.59), pt(6.41, 5), pt(5, 6.41), pt(10.59, 12),
                           pt(5, 17.59), pt(6.41, 19), pt(11, 14.41), pt(11, 22), pt(12, 22), pt(17.71, 16.29), pt(13.41, 12)])
            rune.closeSubpath()
            rune.addLines([pt(13, 5.83), pt(14.88, 7.71), pt(13, 9.59)])
            rune.closeSubpath()
            rune.addLines([pt(14.88, 16.29), pt(13, 18.17), pt(13, 14.41)])
            rune.closeSubpath()
            ctx.fill(rune, with: .foreground, style: FillStyle(eoFill: true))
            if slashed {
                var slash = Path()
                slash.move(to: pt(3, 3))
                slash.addLine(to: pt(21, 21))
                ctx.stroke(slash, with: .foreground, style: StrokeStyle(lineWidth: 2.2 * k, lineCap: .round))
            }
        }
    }
}
