import SwiftUI

/// The menu bar panel: Quick Settings-style tiles for the phone, then its notifications,
/// laid out like Android's desktop notification shade.
struct ShadeView: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    var openSetup: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            PhoneHeader(openSetup: openSetup)
            if phone.connected {
                TilesGrid()
                if phone.viaBluetooth { BluetoothRow() }
                HandoffRow()
            }
            let alerting = phone.notifications.filter { !$0.silent }
            let silent = phone.notifications.filter { $0.silent }
            if !phone.connected && phone.notifications.isEmpty {
                ConnectionStatePanel(compact: true, openSetup: openSetup)
                    .background(p.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            } else if phone.notifications.isEmpty {
                StatePanel(tone: .idle, symbol: "bell", title: "You're all caught up", orbSize: 52)
                    .background(p.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            } else {
                let list = VStack(spacing: 10) {
                    NotifGroup(items: alerting)
                    if !silent.isEmpty {
                        Text("Silent").font(.gs(13, .medium)).foregroundStyle(p.onSurfaceVariant)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 14).padding(.top, 2)
                        NotifGroup(items: silent)
                    }
                }
                if snapshotting {
                    list
                } else {
                    ScrollView(showsIndicators: false) { list }.frame(maxHeight: 520)
                }
            }
            HStack(spacing: 8) {
                CircleButton(symbol: "gearshape", help: "Settings") { TandemWindow.shared.show(.settings) }
                Button { phone.clearAll() } label: {
                    Text("Clear all").font(.gs(14, .medium)).foregroundStyle(p.onSurface)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(p.card, in: Capsule())
                }
                .buttonStyle(Pressable())
                .disabled(phone.notifications.isEmpty)
                CircleButton(symbol: "clock.arrow.circlepath", help: "Clipboard history") { TandemWindow.shared.show(.clipboard) }
            }
        }
        .padding(10)
        .frame(width: 400)
        .glass(32)
        .animation(.m3, value: phone.notifications)
        .animation(.m3, value: phone.linkState)
    }
}

/// Phone name, battery and connection, with the morphing indicator while searching.
struct PhoneHeader: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    var openSetup: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                MShape.cookie9.shape.fill(phone.connected ? p.primary : p.card)
                Image(systemName: "smartphone").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(phone.connected ? p.onPrimary : p.onSurfaceVariant)
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(phone.linkState == .unpaired ? "No phone yet" : phone.name).font(.gs(16, .medium)).foregroundStyle(p.onSurface)
                Group {
                    switch phone.linkState {
                    case .connected:
                        Text([phone.battery.map { "\($0)%" + (phone.charging ? " · Charging" : "") }, phone.viaBluetooth ? "Over Bluetooth" : phone.network]
                            .compactMap { $0 }.joined(separator: " · "))
                    case .searching: Text("Looking for your phone…")
                    case .unpaired: Text("Set up Tandem to connect")
                    }
                }
                .font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
            }
            Spacer()
            if phone.linkState == .searching {
                LoadingIndicator(size: 30)
            }
            if phone.linkState == .unpaired {
                Button("Set up", action: openSetup).buttonStyle(FilledButton())
            } else {
                if let b = phone.battery, phone.connected { AndroidBattery(level: b, charging: phone.charging, height: 18, digits: 0.6) }
                Button { TandemWindow.shared.show(.phone) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.onSurface).frame(width: 34, height: 34).background(p.cardHigh, in: Circle())
                }
                .buttonStyle(Pressable()).help("Open Tandem")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(p.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { if phone.linkState != .unpaired { TandemWindow.shared.show(.phone) } }
    }
}

/// Instant Hotspot: one click puts this Mac on the phone's hotspot (and back off).
struct HotspotTile: View {
    @ObservedObject var phone = Phone.shared

    var body: some View {
        let sub: String = switch phone.hotspot {
        case .joining: "Connecting…"
        case .leaving: "Disconnecting…"
        case .on: "Connected"
        case .off: phone.state.hotspot ? "On · Tap to connect" : "Use phone's internet"
        }
        Tile(symbol: "personalhotspot", title: "Hotspot", subtitle: sub, on: phone.hotspot == .on || phone.hotspot == .joining) {
            guard phone.hotspot == .on || phone.hotspot == .off else { return }
            if phone.hotspot == .off { MacState.shared.useHotspot() } else { MacState.shared.hotspot(on: false) }
        }
    }
}

/// Android Quick Settings tiles: pill-ish rounded tiles, icon in a circle, label + state.
struct TilesGrid: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var camera = ContinuityCamera.shared

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Tile(symbol: "rectangle.on.rectangle", title: "Mirror", subtitle: phone.mirroring ? "On" : "Phone screen", on: phone.mirroring) {
                    phone.startMirror()
                }
                HotspotTile()
            }
            GridRow {
                Tile(symbol: "android.share", title: "Send files", subtitle: "To \(phone.model.isEmpty ? "phone" : "Downloads")", on: false) {
                    phone.chooseAndSendFiles()
                }
                Tile(symbol: "doc.on.clipboard", title: "Clipboard", subtitle: phone.clips.first.map { $0.fromPhone ? "From phone" : "From Mac" } ?? "Synced", on: false) {
                    TandemWindow.shared.show(.clipboard)
                }
            }
            GridRow {
                Tile(symbol: "camera", title: "Take photo", subtitle: ContinuityCamera.shared.activeMode == .photo ? "On phone…" : "From \(phone.name)", on: ContinuityCamera.shared.activeMode == .photo) {
                    ContinuityCamera.shared.request(.photo, phone: phone)
                }
                Tile(symbol: "doc.viewfinder", title: "Scan doc", subtitle: ContinuityCamera.shared.activeMode == .document ? "On phone…" : "PDF to Desktop", on: ContinuityCamera.shared.activeMode == .document) {
                    ContinuityCamera.shared.request(.document, phone: phone)
                }
            }
        }
    }
}

struct Tile: View {
    let symbol: String
    let title: String
    let subtitle: String
    let on: Bool
    let action: () -> Void
    @ObservedObject var p = Palette.shared

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Glyph(symbol, size: 15, weight: .semibold)
                    .foregroundStyle(on ? p.primaryContainer : p.onSurface)
                    .frame(width: 38, height: 38)
                    .background(on ? p.onPrimaryContainer : p.cardHigh, in: Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.gs(14, .medium)).lineLimit(1)
                    Text(subtitle).font(.gs(12)).opacity(0.8).lineLimit(1)
                }
                .foregroundStyle(on ? p.onPrimaryContainer : p.onSurface)
                Spacer(minLength: 0)
            }
            .padding(9)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(on ? p.primaryContainer : p.card, in: RoundedRectangle(cornerRadius: on ? 18 : 29, style: .continuous))
            .animation(.m3Bouncy, value: on)
        }
        .buttonStyle(Pressable())
    }
}

/// A group of notifications: one rounded container, cards separated by thin gaps.
struct NotifGroup: View {
    let items: [Notif]

    var body: some View {
        VStack(spacing: 3) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, n in
                NotifCard(n: n, expandedByDefault: i == 0 && !n.silent,
                          top: i == 0 ? 26 : 8, bottom: i == items.count - 1 ? 26 : 8)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                            removal: .move(edge: .trailing).combined(with: .opacity)))
            }
        }
    }
}

/// One notification card, styled after Android 16/17's desktop shade.
struct NotifCard: View {
    let n: Notif
    var expandedByDefault = false
    var top: CGFloat = 26
    var bottom: CGFloat = 26
    var heads = false
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var expanded: Bool?
    @State private var replying = false
    @State private var reply = ""
    @State private var hover = false
    @State private var dragX: CGFloat = 0
    @State private var arrived = false
    @FocusState private var focus: Bool

    private var isExpanded: Bool { expanded ?? expandedByDefault }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Avatar(n: n)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 0) {
                        Text(n.title.isEmpty ? n.app : n.title).font(.gs(15, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                        Text(" · " + ago(n.time)).font(.gs(13)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
                    }
                    if !n.text.isEmpty {
                        Text(n.text).font(.gs(14)).foregroundStyle(p.onSurfaceVariant)
                            .lineLimit(isExpanded ? 6 : 1)
                    }
                }
                Spacer(minLength: 4)
                if let pic = n.picture, !n.conversation {
                    Image(nsImage: pic).resizable().scaledToFill().frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                Button { withAnimation(.m3) { expanded = !isExpanded } } label: {
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .foregroundStyle(p.onSurface).frame(width: 30, height: 22)
                        .background(p.cardHigh, in: Capsule())
                }
                .buttonStyle(Pressable())
            }
            if isExpanded && (!n.actions.isEmpty || replying) {
                if replying {
                    HStack(spacing: 8) {
                        TextField("Reply", text: $reply)
                            .textFieldStyle(.plain).font(.gs(14)).foregroundStyle(p.onSurface)
                            .focused($focus)
                            .onSubmit(sendReply)
                            .padding(.horizontal, 16).frame(height: 40)
                            .background(p.cardHigh, in: Capsule())
                        Button(action: sendReply) {
                            Image(systemName: "paperplane.fill").font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(reply.isEmpty ? p.onSurfaceVariant : p.onPrimary)
                                .frame(width: 40, height: 40)
                                .background(reply.isEmpty ? p.cardHigh : p.primary, in: Circle())
                        }
                        .buttonStyle(Pressable()).disabled(reply.isEmpty)
                    }
                    .padding(.leading, 52)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    HStack(spacing: 18) {
                        ForEach(n.actions.prefix(3), id: \.self) { a in
                            Button(a.title) {
                                if n.pkg == "mac" {
                                    _ = HeadsUp.shared.runInfo(n.id)
                                } else if a.reply {
                                    withAnimation(.m3) { replying = true }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { focus = true }
                                    HeadsUp.shared.keepOpen(n.id)
                                } else {
                                    phone.act(n, a.index)
                                }
                            }
                            .buttonStyle(.plain).font(.gs(14, .medium)).foregroundStyle(p.primary)
                        }
                    }
                    .padding(.leading, 52)
                }
            }
        }
        .padding(14)
        .background(hover ? p.cardHigh : p.card)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.m3Fast) { hover = h } }
        .onTapGesture {
            if n.pkg == "mac" {
                if !HeadsUp.shared.runInfo(n.id) { HeadsUp.shared.dismiss(n.id) }
            } else {
                phone.act(n, -1)
                HeadsUp.shared.dismiss(n.id)
            }
        }
        // Dismiss: the × on hover (as on macOS), dragging the card away to the right, or the menu.
        .overlay(alignment: .topLeading) {
            if hover {
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(p.onSurface)
                        .frame(width: 22, height: 22).background(p.cardHigh, in: Circle())
                        .overlay(Circle().strokeBorder(p.outline.opacity(0.35), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                }
                .buttonStyle(.plain).offset(x: -6, y: -6).help("Dismiss")
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .offset(x: dragX)
        .opacity(1 - Double(min(dragX, 240) / 300))
        // Arrives with a spring: scales up from a little smaller and comes into focus.
        .scaleEffect(arrived ? 1 : 0.94, anchor: .top)
        .blur(radius: arrived ? 0 : 6)
        .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { arrived = true } }
        .contextMenu { Button("Dismiss") { dismiss() } }
        .gesture(DragGesture(minimumDistance: 12)
            .onChanged { v in dragX = max(0, v.translation.width) }
            .onEnded { v in
                if v.translation.width > 90 || v.predictedEndTranslation.width > 220 {
                    withAnimation(.m3Fast) { dragX = 420 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { dismiss() }
                } else {
                    withAnimation(.m3Bouncy) { dragX = 0 }
                }
            })
    }

    /// Clears it on the phone too, and from the heads-up corner.
    private func dismiss() {
        if n.pkg == "mac" {
            HeadsUp.shared.dismiss(n.id)
        } else {
            phone.dismiss(n)
            HeadsUp.shared.dismiss(n.id)
        }
    }

    private func sendReply() {
        guard !reply.isEmpty, let a = n.actions.first(where: \.reply) else { return }
        phone.act(n, a.index, reply: reply)
        reply = ""
        withAnimation(.m3) { replying = false }
        HeadsUp.shared.release(n.id)
    }
}

/// Person or app avatar; a person's photo gets a small app badge, like Android.
struct Avatar: View {
    let n: Notif
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let pic = n.picture, n.conversation {
                    Image(nsImage: pic).resizable().scaledToFill()
                } else if let icon = phone.icons[n.pkg] {
                    Image(nsImage: icon).resizable().scaledToFit().padding(5).background(.white.opacity(0.92))
                } else {
                    Text(String(n.app.prefix(1))).font(.gs(16, .medium)).foregroundStyle(p.onPrimaryContainer)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(p.primaryContainer)
                }
            }
            .frame(width: 40, height: 40).clipShape(Circle())
            if n.conversation, n.picture != nil, let icon = phone.icons[n.pkg] {
                Image(nsImage: icon).resizable().scaledToFit().padding(2)
                    .frame(width: 18, height: 18).background(.white, in: Circle())
                    .offset(x: 3, y: 3)
            }
        }
    }
}

// MARK: - controls

struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.m3Bouncy, value: configuration.isPressed)
    }
}

/// Expressive filled button: a pill that squares off while pressed.
struct FilledButton: ButtonStyle {
    @ObservedObject var p = Palette.shared
    var tonal = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.gs(14, .medium))
            .foregroundStyle(tonal ? p.onSecondaryContainer : p.onPrimary)
            .padding(.horizontal, 18).frame(height: 40)
            .background(tonal ? p.secondaryContainer : p.primary,
                        in: RoundedRectangle(cornerRadius: configuration.isPressed ? 12 : 20, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.m3Bouncy, value: configuration.isPressed)
    }
}

struct CircleButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 46
    let action: () -> Void

    var body: some View {
        ShapeButton(symbol: symbol, help: help, size: size, action: action)
    }
}

/// An icon button whose container morphs from a circle into an Expressive shape on
/// hover (and squashes on press), like Material 3 Expressive icon buttons.
struct ShapeButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 44
    var hoverShape: MShape = .cookie9
    var destructive = false
    let action: () -> Void
    @ObservedObject var p = Palette.shared
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Morph(from: .circle, to: hoverShape, progress: hover ? 1 : 0, rotation: hover ? .pi / 9 : 0)
                    .fill(hover ? (destructive ? Color.red.opacity(0.22) : p.primaryContainer) : p.cardHigh)
                Image(systemName: symbol).font(.system(size: size * 0.38, weight: .semibold))
                    .foregroundStyle(hover ? (destructive ? Color.red : p.onPrimaryContainer) : p.onSurface)
                    .scaleEffect(hover ? 1.08 : 1)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(Pressable())
        .help(help)
        .onHover { h in withAnimation(.m3Bouncy) { hover = h } }
    }
}

func ago(_ d: Date) -> String {
    let s = Int(Date().timeIntervalSince(d))
    switch s {
    case ..<60: return "Now"
    case ..<3600: return "\(s / 60)m"
    case ..<86400: return "\(s / 3600)h"
    default: return "\(s / 86400)d"
    }
}

/// "Continue from <phone>": the page open on the phone, one click away.
struct HandoffRow: View {
    @ObservedObject var h = Handoff.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        if h.fromPhone == nil, h.privateFromPhone {
            // A private tab: say only that there is one, and offer to open it privately.
            HStack(spacing: 12) {
                PrivateBadge()
                Text("Private tab on \(phone.name)")
                    .font(.gs(14, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                Spacer(minLength: 0)
                Button(h.privateAction) { h.openPrivate() }.buttonStyle(FilledButton(tonal: true))
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(p.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
        } else if let page = h.fromPhone {
            Button { h.open() } label: {
                HStack(spacing: 12) {
                    SiteBadge(icon: page.icon)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Continue from \(phone.name)" + (page.app.map { " · \($0)" } ?? ""))
                            .font(.gs(12)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
                        Text(page.title ?? page.url.host ?? page.url.absoluteString)
                            .font(.gs(14, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.forward.app").font(.system(size: 15, weight: .semibold)).foregroundStyle(p.primary)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(p.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(Pressable())
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// On Bluetooth (not on the same network): say so, and offer the phone's hotspot, which is
/// much faster for files.
struct BluetoothRow: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 12) {
            BluetoothGlyph().frame(width: 18, height: 18).foregroundStyle(p.onSurface)
                .frame(width: 38, height: 38).background(p.cardHigh, in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text("Over Bluetooth").font(.gs(14, .medium)).foregroundStyle(p.onSurface)
                Text("Hotspot is faster for files").font(.gs(12)).foregroundStyle(p.onSurfaceVariant)
            }
            Spacer(minLength: 0)
            Button(phone.hotspot == .joining ? "Joining…" : "Use hotspot") { MacState.shared.useHotspot() }
                .buttonStyle(FilledButton(tonal: true))
                .disabled(phone.hotspot == .joining)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(p.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
