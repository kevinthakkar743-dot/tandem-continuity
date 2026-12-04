import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The full Tandem experience: a Googlebook-style window opened from the menu bar.
/// While it's open Tandem shows in the Dock and app switcher like a normal app.
final class TandemWindow: NSObject, NSWindowDelegate {
    static let shared = TandemWindow()
    private var window: NSWindow?
    let nav = Nav()

    final class Nav: ObservableObject {
        @Published var page: Page = .phone
    }

    enum Page: String, CaseIterable, Identifiable {
        case phone = "Home", calls = "Calls", notifications = "Notifications", phoneFiles = "Phone files", files = "Transfers", clipboard = "Clipboard",
             devices = "Devices", settings = "Settings"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .phone: "house"
            case .calls: "phone"
            case .devices: "ipad.and.iphone"
            case .notifications: "bell"
            case .phoneFiles: "internaldrive"
            case .files: "arrow.up.arrow.down"
            case .clipboard: "doc.on.clipboard"
            case .settings: "gearshape"
            }
        }
    }

    func show(_ page: Page? = nil) {
        NotificationCenter.default.post(name: .closeShade, object: nil)
        if let page { nav.page = page }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1060, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "Tandem"
            w.isOpaque = false
            w.backgroundColor = .clear
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 860, height: 600)
            w.delegate = self
            let host = NSHostingView(rootView: TandemRoot(nav: nav))
            w.contentView = host
            w.center()
            window = w
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

extension Notification.Name {
    static let closeShade = Notification.Name("tandem.closeShade")
}

// MARK: - layout

struct TandemRoot: View {
    @ObservedObject var nav: TandemWindow.Nav
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(nav: nav)
                .frame(width: 270)
            let content = Group {
                    switch nav.page {
                    case .phone: PhonePage()
                    case .calls: CallsPage()
                    case .devices: DevicesPage()
                    case .notifications: NotificationsPage()
                    case .phoneFiles: PhoneFilesPage()
                    case .files: FilesPage()
                    case .clipboard: ClipboardPage()
                    case .settings: SettingsPage()
                    }
                }
                .padding(.horizontal, 28).padding(.top, 44).padding(.bottom, 28)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .id(nav.page)
                .transition(.opacity.combined(with: .offset(y: 12)))
            Group {
                if snapshotting {
                    content.frame(maxHeight: .infinity, alignment: .top)
                } else {
                    ScrollView { content }.scrollIndicators(.never)
                }
            }
            .background(p.glass.opacity(0.6), in: UnevenRoundedRectangle(topLeadingRadius: 28, bottomLeadingRadius: 28, style: .continuous))
            .padding(.vertical, 10).padding(.trailing, 10)
        }
        .background(p.glass)
        .background { if !snapshotting { Glass(material: .underWindowBackground) } }
        .ignoresSafeArea()
        .animation(.m3, value: nav.page)
        .foregroundStyle(p.onSurface)
    }
}

struct Sidebar: View {
    @ObservedObject var nav: TandemWindow.Nav
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer().frame(height: 40)
            HStack(spacing: 12) {
                ZStack {
                    MShape.cookie9.shape.fill(phone.connected ? p.primary : p.card)
                    Image(systemName: "smartphone").font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(phone.connected ? p.onPrimary : p.onSurfaceVariant)
                }
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 1) {
                    Text(phone.linkState == .unpaired ? "Tandem" : phone.name).font(.gs(16, .medium))
                    Text(phone.connected ? "Connected" + (phone.battery.map { " · \($0)%" } ?? "") :
                        phone.linkState == .searching ? "Looking for your phone…" : "Not set up")
                        .font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 16)
            ForEach(TandemWindow.Page.allCases) { page in
                let selected = nav.page == page
                Button { nav.page = page } label: {
                    HStack(spacing: 12) {
                        Image(systemName: page.symbol).font(.system(size: 15, weight: .medium))
                            .foregroundStyle(selected ? p.onPrimaryContainer : p.onSurface)
                            .frame(width: 38, height: 38)
                            .background(selected ? p.primaryContainer : p.card, in: Circle())
                        VStack(alignment: .leading, spacing: 0) {
                            Text(page.rawValue).font(.gs(15, .medium))
                            if let sub = subtitle(page) {
                                Text(sub).font(.gs(12)).foregroundStyle(p.onSurfaceVariant)
                            }
                        }
                        Spacer()
                    }
                    .padding(8)
                    .background(selected ? p.cardHigh : .clear, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(Pressable())
            }
            Spacer()
        }
        .padding(.horizontal, 12)
    }

    private func subtitle(_ page: TandemWindow.Page) -> String? {
        switch page {
        case .notifications: phone.notifications.isEmpty ? nil : "\(phone.notifications.count) new"
        case .files: phone.transfers.isEmpty ? nil : "\(phone.transfers.count) recent"
        case .clipboard: phone.clips.first.map { $0.fromPhone ? "Last from phone" : "Last from Mac" }
        case .devices: Pairing.shared.devices.count > 1 ? "\(Pairing.shared.devices.count) paired" : nil
        default: nil
        }
    }
}

// MARK: - building blocks

struct PageTitle: View {
    let title: String
    var subtitle: String?
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.gs(30))
            if let subtitle { Text(subtitle).font(.gs(15)).foregroundStyle(p.onSurfaceVariant) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 8)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: () -> Content
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content() }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

/// Material 3 Expressive slider: thick active track, a thin vertical handle with gaps.
struct M3Slider: View {
    @Binding var value: Double // 0...1
    var onCommit: (Double) -> Void = { _ in }
    @ObservedObject var p = Palette.shared
    @State private var dragging = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let x = max(0, min(1, value)) * w
            ZStack(alignment: .leading) {
                Capsule().fill(p.primaryContainer.opacity(0.7)).frame(height: 18)
                    .padding(.leading, min(w, x + 6))
                UnevenRoundedRectangle(topLeadingRadius: 9, bottomLeadingRadius: 9, bottomTrailingRadius: 3, topTrailingRadius: 3)
                    .fill(p.primary).frame(width: max(0, x - 6), height: 18)
                Capsule().fill(p.primary).frame(width: dragging ? 3 : 4, height: 40).offset(x: x - 2)
            }
            .frame(height: 40)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    dragging = true
                    value = max(0, min(1, v.location.x / w))
                }
                .onEnded { _ in
                    dragging = false
                    onCommit(value)
                })
        }
        .frame(height: 40)
        .animation(.m3Fast, value: dragging)
    }
}

struct M3Switch: View {
    @Binding var on: Bool
    var enabled = true
    @ObservedObject var p = Palette.shared

    var body: some View {
        ZStack(alignment: on ? .trailing : .leading) {
            Capsule().fill(on ? p.primary : p.cardHigh).frame(width: 52, height: 32)
                .overlay(Capsule().strokeBorder(on ? .clear : p.onSurfaceVariant.opacity(0.6), lineWidth: 2))
            ZStack {
                Circle().fill(on ? p.onPrimary : p.onSurfaceVariant)
                if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(p.primary) }
            }
            .frame(width: on ? 24 : 16, height: on ? 24 : 16)
            .padding(on ? 4 : 8)
        }
        .opacity(enabled ? 1 : 0.4)
        .onTapGesture { if enabled { withAnimation(.m3Bouncy) { on.toggle() } } }
    }
}

struct Segmented: View {
    let options: [(String, String)] // value, label
    let selected: String
    var enabled: (String) -> Bool = { _ in true }
    let pick: (String) -> Void
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                let on = o.0 == selected
                Button { pick(o.0) } label: {
                    HStack(spacing: 6) {
                        if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
                        Text(o.1).font(.gs(14, .medium))
                    }
                    .foregroundStyle(on ? p.onPrimaryContainer : p.onSurface)
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(on ? p.primaryContainer : p.cardHigh,
                                in: UnevenRoundedRectangle(topLeadingRadius: i == 0 ? 20 : 6, bottomLeadingRadius: i == 0 ? 20 : 6,
                                                           bottomTrailingRadius: i == options.count - 1 ? 20 : 6,
                                                           topTrailingRadius: i == options.count - 1 ? 20 : 6, style: .continuous))
                }
                .buttonStyle(Pressable())
                .disabled(!enabled(o.0))
                .opacity(enabled(o.0) ? 1 : 0.45)
            }
        }
        .animation(.m3Bouncy, value: selected)
    }
}

struct Row<Trailing: View>: View {
    let symbol: String
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(p.onSecondaryContainer)
                .frame(width: 40, height: 40).background(p.secondaryContainer, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.gs(15, .medium))
                if let subtitle { Text(subtitle).font(.gs(13)).foregroundStyle(p.onSurfaceVariant) }
            }
            Spacer()
            trailing()
        }
    }
}

// MARK: - pages

struct PhonePage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var link = ""

    var body: some View {
        // Re-evaluated every second so the connection phase can escalate.
        TimelineView(.periodic(from: .now, by: 1)) { _ in page }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: 14) {
            if phone.phase == .reconnecting {
                StateBanner(tone: .working, symbol: nil, title: "Reconnecting to \(phone.name)…")
            }
            if phone.connected || phone.phase == .reconnecting {
                Dashboard()
                    .opacity(phone.connected ? 1 : 0.45)
                    .allowsHitTesting(phone.connected)
            } else {
                PageTitle(title: phone.linkState == .unpaired ? "Set up Tandem" : phone.name)
                ConnectionStatePanel { (NSApp.delegate as? AppDelegate)?.openSetupFromWindow() }
                    .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            }
        }
        .animation(.m3, value: phone.phase)
    }

    private func openLink() {
        var url = link.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { return }
        if !url.contains("://") { url = "https://" + url }
        phone.openOnPhone(url)
        link = ""
    }
}

/// The phone's status as Android's status bar shows it: DND, signal, battery.
struct StatusIcons: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 9) {
            if phone.state.dnd {
                Image(systemName: "minus.circle.fill").font(.system(size: 17))
            }
            if let n = phone.network {
                Image(systemName: n == "Wi-Fi" ? "wifi" : "cellularbars").font(.system(size: 16, weight: .semibold))
            }
            if let b = phone.battery {
                AndroidBattery(level: b, charging: phone.charging, height: 20, digits: 0.6)
            }
        }
        .foregroundStyle(p.onSurface)
    }
}

struct Chip: View {
    let symbol: String
    let text: String
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(text).font(.gs(12, .medium))
        }
        .foregroundStyle(p.onSecondaryContainer)
        .padding(.horizontal, 10).frame(height: 28)
        .background(p.secondaryContainer, in: Capsule())
    }
}

struct NowPlaying: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        if phone.media == nil {
            Card(padding: 14) { StateChip(tone: .idle, symbol: "music.note", label: "Nothing is playing on \(phone.name)") }
        }
        if let m = phone.media {
            Card {
                HStack(spacing: 18) {
                    Group {
                        if let art = m.art {
                            Image(nsImage: art).resizable().scaledToFill()
                        } else {
                            ZStack { p.primaryContainer; Image(systemName: "music.note").font(.system(size: 30)).foregroundStyle(p.onPrimaryContainer) }
                        }
                    }
                    .frame(width: 96, height: 96)
                    .clipShape(MShape.cookie9.shape)
                    .rotationEffect(.degrees(m.playing ? 0 : -12))
                    .animation(.m3Bouncy, value: m.playing)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.app.uppercased()).font(.gs(11, .medium)).foregroundStyle(p.onSurfaceVariant)
                        Text(m.title).font(.gs(18, .medium)).lineLimit(1)
                        Text(m.artist).font(.gs(14)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                            let pos = m.now
                            VStack(spacing: 2) {
                                WavyProgress(progress: m.duration > 0 ? pos / m.duration : 0, waving: m.playing)
                                    .frame(height: 14)
                                    .contentShape(Rectangle())
                                HStack {
                                    Text(time(pos)); Spacer(); Text(m.duration > 0 ? time(m.duration) : "")
                                }
                                .font(.gs(11)).foregroundStyle(p.onSurfaceVariant)
                            }
                        }
                    }
                }
                HStack(spacing: 14) {
                    Spacer()
                    round("backward.fill") { phone.mediaCommand("prev") }
                    Button { phone.mediaCommand("toggle") } label: {
                        Image(systemName: m.playing ? "pause.fill" : "play.fill").font(.system(size: 22, weight: .bold))
                            .foregroundStyle(p.onPrimary)
                            .frame(width: 72, height: 56)
                            .background(p.primary, in: RoundedRectangle(cornerRadius: m.playing ? 18 : 28, style: .continuous))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .buttonStyle(Pressable())
                    .animation(.m3Bouncy, value: m.playing)
                    round("forward.fill") { phone.mediaCommand("next") }
                    Spacer()
                }
            }
        }
    }

    private func round(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(p.onSurface)
                .frame(width: 52, height: 52).background(p.cardHigh, in: Circle())
        }
        .buttonStyle(Pressable())
    }

    private func time(_ ms: Double) -> String {
        let s = Int(ms / 1000)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct ControlsCard: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var volume: Double = 0.5
    @State private var dnd = false

    var body: some View {
        Card {
            Row(symbol: "speaker.wave.2.fill", title: "Media volume") { Text("\(Int(volume * 100))%").font(.gs(13)).foregroundStyle(p.onSurfaceVariant) }
            M3Slider(value: $volume) { phone.setVolume(Int(($0 * 100).rounded())) }
            Divider().opacity(0.2)
            Row(symbol: "bell.badge", title: "Ring mode", subtitle: phone.state.dndAccess ? nil : "Vibrate and silent need Do Not Disturb access on the phone") { EmptyView() }
            Segmented(options: [("normal", "Ring"), ("vibrate", "Vibrate"), ("silent", "Silent")], selected: phone.state.ringer,
                      enabled: { $0 == "normal" || phone.state.dndAccess }) { phone.setRinger($0) }
            Divider().opacity(0.2)
            Row(symbol: "moon.fill", title: "Do Not Disturb", subtitle: phone.state.dndAccess ? (phone.state.dnd ? "On" : "Off") : "Allow on the phone first") {
                M3Switch(on: $dnd, enabled: phone.state.dndAccess)
            }
        }
        .onAppear {
            volume = Double(phone.state.volume) / 100
            dnd = phone.state.dnd
        }
        .onChange(of: phone.state) { _, s in
            volume = Double(s.volume) / 100
            dnd = s.dnd
        }
        .onChange(of: dnd) { _, on in if on != phone.state.dnd { phone.setDnd(on) } }
    }
}

struct NotificationsPage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PageTitle(title: "Notifications", subtitle: "From \(phone.name)")
                if !phone.notifications.isEmpty { Button("Clear all") { phone.clearAll() }.buttonStyle(FilledButton(tonal: true)) }
            }
            let alerting = phone.notifications.filter { !$0.silent }
            let silent = phone.notifications.filter(\.silent)
            if phone.notifications.isEmpty {
                StatePanel(tone: phone.connected ? .idle : .offline, symbol: phone.connected ? "bell" : "bell.slash",
                           title: phone.connected ? "You're all caught up" : "Notifications appear when \(phone.name) is connected")
            }
            NotifGroup(items: alerting)
            if !silent.isEmpty {
                Text("Silent").font(.gs(13, .medium)).foregroundStyle(p.onSurfaceVariant).padding(.leading, 14)
                NotifGroup(items: silent)
            }
        }
        .animation(.m3, value: phone.notifications)
    }
}

struct FilesPage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var targeted = false
    @State private var showSent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: "Files", subtitle: "Drop files to send them to \(phone.name)")
            VStack(spacing: 12) {
                ZStack {
                    (targeted ? MShape.sunny : MShape.cookie4).shape.fill(p.primary).frame(width: 84, height: 84)
                        .rotationEffect(.degrees(targeted ? 45 : 0))
                    Image(systemName: "arrow.up").font(.system(size: 26, weight: .bold)).foregroundStyle(p.onPrimary)
                }
                Text(targeted ? "Let go to send" : "Drop files here").font(.gs(18, .medium))
                Button("Choose files") { phone.chooseAndSendFiles() }.buttonStyle(FilledButton(tonal: true))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 34)
            .background(targeted ? p.primaryContainer.opacity(0.6) : p.card, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [10, 8]))
                .foregroundStyle(targeted ? p.primary : p.onSurfaceVariant.opacity(0.4)))
            .animation(.m3Bouncy, value: targeted)
            .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                for pr in providers {
                    _ = pr.loadObject(ofClass: URL.self) { url, _ in
                        if let url { DispatchQueue.main.async { phone.sendFiles([url]) } }
                    }
                }
                return true
            }
            Text("From your phone: Share → Send to Mac. Files land in Downloads.").font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
            if !phone.transfers.isEmpty {
                let received = phone.transfers.filter { !$0.toPhone }
                let sent = phone.transfers.filter(\.toPhone)
                let list = Array((showSent ? sent : received).prefix(20))
                Segmented(options: [("received", "Received · \(received.count)"), ("sent", "Sent · \(sent.count)")],
                          selected: showSent ? "sent" : "received") { showSent = $0 == "sent" }
                    .padding(.top, 8)
                if list.isEmpty {
                    StatePanel(tone: .idle, symbol: showSent ? "arrow.up" : "arrow.down",
                               title: showSent ? "Nothing sent yet" : "Nothing received yet",
                               message: showSent ? "Drop files above to send them to \(phone.name)." : "Share → Send to Mac on your phone, and files land in Downloads.")
                }
                VStack(spacing: 3) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                        HStack(spacing: 12) {
                            Image(systemName: t.toPhone ? "arrow.up" : "arrow.down").font(.system(size: 13, weight: .bold))
                                .foregroundStyle(p.onSecondaryContainer).frame(width: 34, height: 34).background(p.secondaryContainer, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.name).font(.gs(14, .medium)).lineLimit(1)
                                Text(t.toPhone ? "To \(phone.name)" : "From \(phone.name)").font(.gs(12)).foregroundStyle(p.onSurfaceVariant)
                            }
                            Spacer()
                            switch t.state {
                            case .running: WavyProgress(progress: t.progress).frame(width: 110, height: 12)
                            case .done:
                                if !t.toPhone, let u = t.url {
                                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([u]) }.buttonStyle(FilledButton(tonal: true))
                                } else {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(p.primary)
                                }
                            case .failed: Image(systemName: "xmark.circle").foregroundStyle(p.onSurfaceVariant)
                            }
                        }
                        .padding(12)
                        .background(p.card, in: UnevenRoundedRectangle(topLeadingRadius: i == 0 ? 24 : 6, bottomLeadingRadius: i == list.count - 1 ? 24 : 6,
                                                                        bottomTrailingRadius: i == list.count - 1 ? 24 : 6, topTrailingRadius: i == 0 ? 24 : 6, style: .continuous))
                    }
                }
            }
        }
    }
}

struct ClipboardPage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: "Clipboard", subtitle: "Copy on one, paste on the other")
            Card {
                Text("Send text to your phone's clipboard").font(.gs(15, .medium))
                HStack(spacing: 8) {
                    TextField("Type or paste", text: $text).textFieldStyle(.plain).font(.gs(14))
                        .padding(.horizontal, 16).frame(height: 44).background(p.cardHigh, in: Capsule())
                    Button {
                        phone.send(["t": "clipboard", "text": text])
                        text = ""
                    } label: {
                        Image(systemName: "paperplane.fill").foregroundStyle(p.onPrimary).frame(width: 44, height: 44).background(p.primary, in: Circle())
                    }
                    .buttonStyle(Pressable()).disabled(text.isEmpty || !phone.connected)
                }
            }
            if phone.clips.isEmpty {
                StatePanel(tone: .idle, symbol: "doc.on.clipboard", title: "Copy something on either device",
                           message: "It's ready to paste on the other, and it shows up here.")
            }
            VStack(spacing: 3) {
                ForEach(Array(phone.clips.enumerated()), id: \.element.id) { i, c in
                    HStack(spacing: 12) {
                        Image(systemName: c.fromPhone ? "smartphone" : "laptopcomputer").foregroundStyle(p.onSecondaryContainer)
                            .frame(width: 34, height: 34).background(p.secondaryContainer, in: Circle())
                        if let img = c.image {
                            Image(nsImage: img).resizable().scaledToFill().frame(width: 68, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Image").font(.gs(14, .medium)).foregroundStyle(p.onSurface)
                                Text("\(Int(img.size.width)) × \(Int(img.size.height))").font(.gs(12)).foregroundStyle(p.onSurfaceVariant)
                            }
                        } else {
                            Text(c.text).font(.gs(14)).lineLimit(3)
                        }
                        Spacer()
                        Text(ago(c.time)).font(.gs(12)).foregroundStyle(p.onSurfaceVariant)
                    }
                    .padding(12)
                    .background(p.card, in: UnevenRoundedRectangle(topLeadingRadius: i == 0 ? 24 : 6, bottomLeadingRadius: i == phone.clips.count - 1 ? 24 : 6,
                                                                    bottomTrailingRadius: i == phone.clips.count - 1 ? 24 : 6, topTrailingRadius: i == 0 ? 24 : 6, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture { phone.copyClip(c) }
                }
            }
        }
    }
}

struct SettingsPage: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var wifiSync = WifiSync.shared
    @ObservedObject var p = Palette.shared
    @State private var widgets = Widgets.shared.enabled
    @AppStorage("codes.autoCopy") private var codesAutoCopy = true
    @AppStorage("approvals.enabled") private var approvalsEnabled = true
    @State private var notchEnabled = NotchIsland.enabled
    @State private var copiedHook = false
    @State private var trusted = Trackpad.trusted
    @AppStorage("mirror.codec") private var codec = "h265"
    @AppStorage("mirror.fps") private var fps = 120
    @AppStorage("mirror.audio") private var audio = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: "Settings")
            Card {
                Row(symbol: "smartphone", title: phone.linkState == .unpaired ? "No phone paired" : phone.name,
                    subtitle: phone.connected ? "Connected over Wi-Fi, encrypted" : "Not connected") {
                    Button("Pair a phone") { (NSApp.delegate as? AppDelegate)?.openSetupFromWindow() }.buttonStyle(FilledButton(tonal: true))
                }
                Row(symbol: "bolt.horizontal", title: "Wireless debugging",
                    subtitle: phone.adbSerial == nil ? "Off. Optional: enables no-tap mirroring, lock and screenshots" : "On. Mirroring, lock and screenshots available") { EmptyView() }
            }
            Card {
                Row(symbol: "hand.point.up.left", title: "Phone as trackpad",
                    subtitle: trusted ? "Allowed. Open Trackpad in Tandem on your phone" : "Needs Accessibility permission on this Mac") {
                    if !trusted { Button("Allow") { Trackpad.requestPermission() }.buttonStyle(FilledButton()) }
                }
                Row(symbol: "checkmark.shield", title: "Agent approvals on phone",
                    subtitle: "Forward Claude, Antigravity, Codex, and Groq approval prompts to your phone") {
                    HStack(spacing: 8) {
                        Button(copiedHook ? "Copied" : "Copy hook") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(AgentApprovals.shared.hookCommand, forType: .string)
                            copiedHook = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedHook = false }
                        }
                        .buttonStyle(FilledButton(tonal: true))
                        Toggle("", isOn: $approvalsEnabled).toggleStyle(.switch).labelsHidden()
                    }
                }
                Row(symbol: "macbook", title: "Notch preview & drop zone",
                    subtitle: "Show Pixel preview, security codes, transfers, and file drop zone in the notch") {
                    Toggle("", isOn: $notchEnabled).toggleStyle(.switch).labelsHidden()
                        .onChange(of: notchEnabled) { _, on in NotchIsland.enabled = on }
                }
                Row(symbol: "wifi", title: "Wi-Fi sync",
                    subtitle: wifiSync.syncedCount > 0 ? "\(wifiSync.syncedCount) networks from your phone. This Mac joins them on its own." :
                        "Networks your phone knows join automatically on this Mac (needs Wireless debugging)") {
                    HStack(spacing: 10) {
                        if wifiSync.syncedCount > 0 {
                            Button("Remove") { wifiSync.removeSynced() }.buttonStyle(FilledButton(tonal: true))
                        }
                        M3Switch(on: $wifiSync.enabled)
                    }
                }
                Row(symbol: "rectangle.3.group", title: "Desktop widgets", subtitle: "Phone status and latest photo on the desktop") {
                    M3Switch(on: $widgets)
                }
                Row(symbol: "key", title: "Copy security codes",
                    subtitle: "Codes texted or emailed to your phone are copied here as they arrive, and cleared after 2 minutes") {
                    M3Switch(on: $codesAutoCopy)
                }
            }
            Card {
                Row(symbol: "rectangle.on.rectangle", title: "Mirroring") { EmptyView() }
                Segmented(options: [("h265", "H.265"), ("h264", "H.264")], selected: codec) { codec = $0 }
                Segmented(options: [("60", "60 fps"), ("90", "90 fps"), ("120", "120 fps")], selected: String(fps)) { fps = Int($0) ?? 120 }
                Row(symbol: "speaker.wave.2", title: "Play phone audio on this Mac") { M3Switch(on: $audio) }
            }
            Card {
                Row(symbol: "info.circle", title: "Tandem 2.1", subtitle: "Opens at login · scrcpy-server 5.0.1 (Apache 2.0) · Google Sans Flex (OFL)") { EmptyView() }
            }
        }
        .onChange(of: widgets) { _, on in Widgets.shared.enabled = on }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in trusted = Trackpad.trusted }
    }
}
