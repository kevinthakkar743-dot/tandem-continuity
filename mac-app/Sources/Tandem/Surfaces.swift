import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - window plumbing

/// Borderless, transparent panel hosting SwiftUI, sized to its content.
final class Floating: NSPanel {
    var keyable = true
    override var canBecomeKey: Bool { keyable }

    init<V: View>(_ view: V, level: NSWindow.Level, interactive: Bool = true) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = level != .normal && level.rawValue >= NSWindow.Level.floating.rawValue
        self.level = level
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = .clear
        contentViewController = host
        ignoresMouseEvents = !interactive
    }

    /// Keep a corner pinned while SwiftUI resizes the content.
    func pin(_ corner: @escaping (NSRect, NSSize) -> NSPoint) {
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: self, queue: .main) { [weak self] _ in
            guard let self, let screen = NSScreen.main else { return }
            self.setFrameOrigin(corner(screen.visibleFrame, self.frame.size))
        }
        if let screen = NSScreen.main { setFrameOrigin(corner(screen.visibleFrame, frame.size)) }
    }
}

let topRight: (NSRect, NSSize) -> NSPoint = { v, s in NSPoint(x: v.maxX - s.width - 8, y: v.maxY - s.height - 8) }

// MARK: - heads-up

/// New notifications pop in at the top right, like Android's heads-up notifications.
final class HeadsUp: ObservableObject {
    static let shared = HeadsUp()
    @Published var cards: [Notif] = []
    private var held: Set<String> = []
    private var info: [String: () -> Void] = [:]
    private lazy var panel: Floating = {
        let f = Floating(HeadsUpView(), level: .statusBar)
        // No system shadow: on a transparent panel it outlines the whole window (the stray
        // stroke around cards). Each card draws its own soft shadow.
        f.hasShadow = false
        f.pin(topRight)
        return f
    }()

    /// Moments (transfers, "connected", Handoff) share this corner with notifications.
    func present() {
        panel.orderFrontRegardless()
    }

    /// Hides the panel once nothing is left in it.
    func settle() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            if self.cards.isEmpty, TransferFX.shared.job == nil, CodeMoment.shared.current == nil, !PillState.shared.open, !ConnectMoment.shared.shown,
               CallMoment.shared.phone == nil || CallMoment.shared.hidden {
                self.panel.orderOut(nil)
            }
        }
    }

    func show(_ n: Notif) {
        withAnimation(.m3Bouncy) {
            cards.removeAll { $0.id == n.id }
            cards.insert(n, at: 0)
            if cards.count > 3 { cards.removeLast() }
        }
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + (n.actions.isEmpty ? 6 : 9)) { [weak self] in self?.expire(n.id) }
    }

    /// A card made by the Mac itself (e.g. "Saved to Downloads"). Routes through the notch when enabled.
    func info(_ title: String, _ text: String, action: String?, run: (() -> Void)?) {
        if NotchIsland.enabled && !snapshotting {
            let lower = title.lowercased()
            let sym = lower.contains("photo") ? "camera.fill"
                : lower.contains("scan") ? "doc.viewfinder.fill"
                : lower.contains("screenshot") ? "camera.viewfinder"
                : lower.contains("cop") ? "doc.on.clipboard.fill"
                : "sparkles"
            NotchIsland.shared.showToast(title, text, symbol: sym, action: action, run: run)
            return
        }
        let id = "mac:\(UUID().uuidString)"
        if let run { info[id] = run }
        show(Notif(id: id, pkg: "mac", app: "Tandem", title: title, text: text, time: Date(), picture: nil,
                   actions: action.map { [NotifAction(index: 0, title: $0, reply: false)] } ?? [], silent: false, conversation: false))
    }

    func runInfo(_ id: String) -> Bool {
        guard let run = info.removeValue(forKey: id) else { return false }
        run()
        dismiss(id)
        return true
    }

    func keepOpen(_ id: String) {
        held.insert(id)
        panel.makeKey()
    }

    func release(_ id: String) {
        held.remove(id)
        expire(id)
    }

    func dismiss(_ id: String) {
        withAnimation(.m3) { cards.removeAll { $0.id == id } }
        settle()
    }

    private func expire(_ id: String) {
        guard !held.contains(id) else { return }
        dismiss(id)
    }
}

struct HeadsUpView: View {
    @ObservedObject var hu = HeadsUp.shared
    @ObservedObject var p = Palette.shared

    @ObservedObject var fx = TransferFX.shared
    @ObservedObject var pill = PillState.shared
    @ObservedObject var cm = ConnectMoment.shared
    @ObservedObject var call = CallMoment.shared
    @ObservedObject var code = CodeMoment.shared

    var body: some View {
        VStack(spacing: 8) {
            if !NotchIsland.enabled || snapshotting {
                CodeCard()
                CallCard()
                ConnectedCard()
                HandoffCard()
                TransferCard()
            }
            ForEach(hu.cards) { n in
                NotifCard(n: n, expandedByDefault: true, heads: true)
                    .glass(26)
                    .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .scale(scale: 0.9)).combined(with: .opacity),
                                            removal: .move(edge: .trailing).combined(with: .opacity)))
            }
        }
        .padding(10)
        .padding(.bottom, 16) // Room for the cards' shadows.
        .frame(width: 400)
        .animation(.m3Bouncy, value: fx.job)
        .animation(.m3Bouncy, value: pill.open)
        .animation(.m3Bouncy, value: cm.shown)
        .animation(.m3Bouncy, value: call.phone?.call)
        .animation(.m3Bouncy, value: code.current)
    }
}

// MARK: - desktop widgets

/// Googlebook-style widgets that live on the desktop, under every window.
final class Widgets {
    static let shared = Widgets()
    private var windows: [Floating] = []

    /// Off unless the user turns them on (right-click the menu bar icon).
    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "widgets.enabled") }
        set {
            UserDefaults.standard.set(newValue, forKey: "widgets.enabled")
            newValue ? show() : hide()
        }
    }

    func hide() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }

    func show() {
        guard windows.isEmpty else { return }
        let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        let specs: [(String, AnyView, NSPoint)] = [
            ("phone", AnyView(PhoneWidget()), NSPoint(x: 40, y: 140)),
            ("photo", AnyView(PhotoWidget()), NSPoint(x: 40, y: 520)),
        ]
        for (name, view, fallback) in specs {
            let w = Floating(view, level: level)
            w.keyable = false
            w.hasShadow = false
            w.isMovableByWindowBackground = true
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            let key = "widget.\(name)"
            let saved = UserDefaults.standard.string(forKey: key).map(NSPointFromString)
            let v = NSScreen.main?.visibleFrame ?? .zero
            w.setFrameOrigin(saved ?? NSPoint(x: v.minX + fallback.x, y: v.maxY - fallback.y - 300))
            NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { _ in
                UserDefaults.standard.set(NSStringFromPoint(w.frame.origin), forKey: key)
            }
            w.orderFrontRegardless()
            windows.append(w)
        }
    }
}

/// The "Up next"-style phone widget: a cookie badge with the battery, recent
/// notifications as pills, and round action buttons.
struct PhoneWidget: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var hover = false

    var body: some View {
        VStack(spacing: 10) {
            Text(phone.linkState == .unpaired ? "Tandem" : phone.name).font(.gs(14, .medium)).foregroundStyle(p.onSurface)
            ZStack {
                MShape.cookie9.shape.fill(phone.connected ? p.onPrimaryContainer : p.card)
                    .shadow(color: p.primary.opacity(phone.connected ? 0.35 : 0), radius: 18)
                if phone.connected, let b = phone.battery {
                    VStack(spacing: -4) {
                        Text("\(b)").font(.gs(46, .medium)).contentTransition(.numericText())
                        Text(phone.charging ? "charging" : "% battery").font(.gs(13))
                    }
                    .foregroundStyle(p.primaryContainer)
                } else if phone.linkState == .searching {
                    LoadingIndicator(size: 56, color: p.onSurfaceVariant)
                } else {
                    Image(systemName: "smartphone").font(.system(size: 34)).foregroundStyle(p.onSurfaceVariant)
                }
            }
            .frame(width: 128, height: 128)
            .animation(.m3Bouncy, value: phone.connected)
            Text(phone.connected ? "Connected" + (phone.network.map { " · \($0)" } ?? "") : phone.linkState == .searching ? "Looking for your phone…" : "Not set up")
                .font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
            VStack(spacing: 6) {
                ForEach(phone.notifications.prefix(2)) { n in
                    HStack(spacing: 8) {
                        Avatar(n: n).scaleEffect(0.7).frame(width: 28, height: 28)
                        Text(n.title.isEmpty ? n.text : "\(n.title): \(n.text)").font(.gs(13, .medium)).lineLimit(1)
                            .foregroundStyle(p.onSurface)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).frame(height: 40)
                    .background(p.card, in: Capsule())
                    .onTapGesture { phone.act(n, -1) }
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            HStack(spacing: 14) {
                WidgetButton(symbol: "rectangle.on.rectangle", help: "Mirror phone") { phone.startMirror() }
                WidgetButton(symbol: phone.ringing ? "speaker.slash" : "dot.radiowaves.left.and.right", help: "Find phone") { phone.toggleRing() }
                WidgetButton(symbol: "android.share", help: "Send files") { phone.chooseAndSendFiles() }
            }
            .disabled(!phone.connected)
            .opacity(phone.connected ? 1 : 0.5)
        }
        .padding(18)
        .frame(width: 290)
        .glass(30)
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { Widgets.shared.enabled = false } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(p.onSurface)
                        .frame(width: 26, height: 26).background(p.cardHigh, in: Circle())
                }
                .buttonStyle(Pressable()).help("Hide widgets").padding(10)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .onHover { h in withAnimation(.m3Fast) { hover = h } }
        .animation(.m3, value: phone.notifications)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for pr in providers {
                _ = pr.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { phone.sendFiles([url]) } }
                }
            }
            return true
        }
    }
}

struct WidgetButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @ObservedObject var p = Palette.shared

    var body: some View {
        Button(action: action) {
            Glyph(symbol, size: 15).foregroundStyle(p.onSurface)
                .frame(width: 48, height: 48).background(p.cardHigh, in: Circle())
        }
        .buttonStyle(Pressable()).help(help)
    }
}

/// The phone's newest photo in an Expressive clover frame.
struct PhotoWidget: View {
    @ObservedObject var phone = Phone.shared

    var body: some View {
        Group {
            if let img = phone.photo {
                Image(nsImage: img).resizable().scaledToFill()
                    .frame(width: 250, height: 250)
                    .clipShape(MShape.cookie4.shape)
                    .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .animation(.m3Bouncy, value: phone.photo)
    }
}

// MARK: - setup

/// Pairing dialog, laid out like Googlebook's widget picker.
struct SetupView: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    var apkURL: String?
    var close: () -> Void
    @State private var step = 1
    @ObservedObject var devices = Devices.shared
    @State private var pairedAtOpen = Set(Pairing.shared.devices.map(\.id))

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Text("Connect your phone").font(.gs(26)).foregroundStyle(p.onSurface)
                HStack {
                    Spacer()
                    Button(action: close) {
                        Image(systemName: "xmark").font(.system(size: 15, weight: .medium)).foregroundStyle(p.onSurface).frame(width: 36, height: 36)
                    }
                    .buttonStyle(Pressable())
                }
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 6) {
                    StepRow(n: 0, symbol: "arrow.down.circle", title: "Get the app", subtitle: "Scan with your phone's camera", step: $step)
                    StepRow(n: 1, symbol: "qrcode.viewfinder", title: "Pair", subtitle: "Scan from Tandem on your phone", step: $step)
                    StepRow(n: 2, symbol: "bolt.horizontal.circle", title: "Extra: Wireless debugging", subtitle: "For no-tap mirroring", step: $step)
                }
                .frame(width: 280)
                VStack(spacing: 16) {
                    switch step {
                    case 0:
                        QR(text: apkURL ?? "")
                        Text("Open the link, then install Tandem.\nAllow installs from your browser if asked.")
                            .multilineTextAlignment(.center)
                    case 1:
                        QR(text: Pairing.shared.qrText)
                        HStack(spacing: 10) {
                            // Success is a device that wasn't paired when this opened (adding a tablet, say).
                            if let added = devices.all.first(where: { $0.deviceId != nil && !pairedAtOpen.contains($0.deviceId!) && $0.connected }) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(p.primary)
                                Text("Connected to \(added.name)")
                            } else {
                                LoadingIndicator(size: 28)
                                Text("In Tandem on your phone, tap Scan")
                            }
                        }
                    default:
                        Image(systemName: "bolt.horizontal.circle").font(.system(size: 54)).foregroundStyle(p.primary)
                        Text("Optional. Settings → System → Developer options →\nWireless debugging → Pair device with QR code.\nTandem keeps it on after that, so mirroring needs no tap.")
                            .multilineTextAlignment(.center)
                    }
                }
                .font(.gs(14)).foregroundStyle(p.onSurfaceVariant)
                .frame(maxWidth: .infinity, minHeight: 330)
                .background(p.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .animation(.m3, value: step)
            }
        }
        .padding(22)
        .frame(width: 780)
        .glass(34)
    }
}

struct StepRow: View {
    let n: Int
    let symbol: String
    let title: String
    let subtitle: String
    @Binding var step: Int
    @ObservedObject var p = Palette.shared

    var body: some View {
        Button { withAnimation(.m3) { step = n } } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(p.primary)
                    .frame(width: 42, height: 42).background(Color.white.opacity(p.dark ? 0.1 : 0.9), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.gs(15, .medium)).foregroundStyle(p.onSurface)
                    Text(subtitle).font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
                }
                Spacer()
            }
            .padding(10)
            .background(step == n ? p.cardHigh : .clear, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(Pressable())
    }
}

/// QR code on white (cameras read dark-on-light best), with rounded modules.
struct QR: View {
    let text: String

    var body: some View {
        let image = Self.make(text)
        Image(nsImage: image).interpolation(.none).resizable().frame(width: 210, height: 210)
            .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    static func make(_ text: String) -> NSImage {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        // Scale up with nearest-neighbour so modules stay sharp at any size.
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return NSImage() }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

// MARK: - connection sheet

/// Android Fast Pair-style half sheet: rises from the bottom, the loading indicator
/// morphs, then settles into a check when the phone is connected.
/// "Connected": the phone arriving, as a card at the top of the notification stack. The
/// morphing loader settles into a check, then the card leaves by itself.
final class ConnectMoment: ObservableObject {
    static let shared = ConnectMoment()
    @Published var shown = false
    @Published var done = false

    func show() {
        done = false
        withAnimation(.m3Bouncy) { shown = true }
        HeadsUp.shared.present()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(.m3Bouncy) { self.done = true }
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { self.hide() }
    }

    func hide() {
        withAnimation(.m3) { shown = false }
        HeadsUp.shared.settle()
    }
}

struct ConnectedCard: View {
    @ObservedObject var m = ConnectMoment.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        if m.shown {
            HStack(spacing: 14) {
                PhoneArt().frame(width: 26, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.done ? "Connected" : "Connecting…").font(.gs(15, .medium)).foregroundStyle(p.onSurface)
                        .contentTransition(.opacity)
                    Text(phone.name).font(.gs(13)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
                }
                Spacer(minLength: 0)
                ZStack {
                    if m.done {
                        ZStack {
                            MShape.cookie9.shape.fill(p.primary)
                            Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(p.onPrimary)
                        }
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                    } else {
                        LoadingIndicator(size: 36, contained: true).transition(.opacity)
                    }
                }
                .frame(width: 36, height: 36)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glass(26)
            .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
            .contentShape(Rectangle())
            .onTapGesture { m.hide() }
            .transition(.move(edge: .trailing).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
        }
    }
}

/// A simple Pixel illustration: body, screen, camera bar.
struct PhoneArt: View {
    @ObservedObject var p = Palette.shared
    @ObservedObject var phone = Phone.shared

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: w * 0.2, style: .continuous).fill(p.onSurface.opacity(0.9))
                // The phone's real wallpaper, or the theme gradient until it arrives.
                Group {
                    if let wp = phone.wallpaper {
                        Image(nsImage: wp).resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [p.primary, p.primaryContainer], startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .frame(width: w - w * 0.1, height: h - w * 0.1)
                .clipShape(RoundedRectangle(cornerRadius: w * 0.16, style: .continuous))
                .padding(w * 0.05)
                Circle().fill(p.onSurface.opacity(0.9)).frame(width: w * 0.08).offset(y: h * 0.04)
            }
        }
    }
}
