import AppKit
import SwiftUI

/// Home: everything about the phone at a glance, as a bento of cards. The device and its
/// quick actions on top; then what's playing, calls and notifications on the left, and how
/// it's connected, the latest photo and opening a link on the right; the controls last.
struct Dashboard: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DeviceHero()
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) {
                    if phone.media != nil { NowPlaying() }
                    CallsMini()
                    NotificationsMini()
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 16) {
                    ConnectivityCard()
                    ContinuityCameraCard()
                    if let photo = phone.photo { PhotoTile(photo: photo) }
                    OpenLinkCard()
                }
                .frame(width: 300)
            }
            ControlsCard()
        }
    }
}

// MARK: - the device

private struct DeviceHero: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var arrived = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 22) {
                // The phone slides up into the card and settles upright, like it's being set down.
                PhoneArt().frame(width: 74, height: 148)
                    .rotationEffect(.degrees(arrived ? 0 : -14), anchor: .bottom)
                    .offset(y: arrived ? 0 : 70)
                    .opacity(arrived ? 1 : 0)
                VStack(alignment: .leading, spacing: 10) {
                    Text(phone.name).font(.gs(30)).foregroundStyle(p.onSurface).lineLimit(1)
                    PhoneStatusBar()
                }
                .opacity(arrived ? 1 : 0).offset(x: arrived ? 0 : 12)
                Spacer(minLength: 0)
            }
            .clipped()
            .onAppear { withAnimation(.spring(response: 0.7, dampingFraction: 0.72).delay(0.05)) { arrived = true } }
            HStack(spacing: 10) {
                QuickAction(symbol: "rectangle.on.rectangle", label: "Mirror", on: phone.mirroring, enabled: phone.adbSerial != nil || (phone.connected && !phone.viaBluetooth)) { phone.startMirror() }
                QuickAction(symbol: "android.share", label: "Send files") { phone.chooseAndSendFiles() }
                QuickAction(symbol: "dot.radiowaves.left.and.right", label: phone.ringing ? "Ringing" : "Find", on: phone.ringing) { phone.toggleRing() }
                QuickAction(symbol: "lock", label: "Lock", enabled: phone.adbSerial != nil || phone.connected) { AdbBridge.shared.lockPhone() }
                QuickAction(symbol: "camera.viewfinder", label: "Screenshot", enabled: phone.adbSerial != nil || phone.connected) { AdbBridge.shared.screenshot() }
                QuickAction(symbol: phone.state.torch ? "flashlight.on.fill" : "flashlight.off.fill", label: "Flashlight", on: phone.state.torch) {
                    phone.setTorch(!phone.state.torch)
                }
            }
        }
        .padding(22)
        .background(p.card, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
}



/// A round tonal action with its label under it (lit when on).
private struct QuickAction: View {
    var symbol: String
    var label: String
    var on = false
    var enabled = true
    var action: () -> Void
    @ObservedObject var p = Palette.shared

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Glyph(symbol, size: 18)
                    .foregroundStyle(on ? p.onPrimaryContainer : p.onSurface)
                    .frame(maxWidth: .infinity).frame(height: 54)
                    .background(on ? p.primaryContainer : p.cardHigh, in: RoundedRectangle(cornerRadius: on ? 18 : 27, style: .continuous))
                Text(label).font(.gs(12)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
            }
        }
        .buttonStyle(Pressable())
        .disabled(!enabled).opacity(enabled ? 1 : 0.4)
        .help(enabled ? label : "\(label) needs Wireless debugging")
        .animation(.m3Bouncy, value: on)
    }
}

// MARK: - connectivity

/// Where the connection stands: the link itself, the phone's Wi-Fi and Bluetooth, this
/// Mac's Wi-Fi, and the hotspot. Each row: its glyph in a container, a word or two.
private struct ConnectivityCard: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Connectivity").font(.gs(14, .medium)).foregroundStyle(p.onSurfaceVariant).padding(.leading, 6).padding(.bottom, 6)
            ConnRow(icon: phone.viaBluetooth ? .bluetooth : .symbol("lock.shield"), title: "Link",
                    value: phone.viaBluetooth ? "Bluetooth" : "Wi-Fi · encrypted", ok: true)
            ConnRow(icon: .symbol(phone.wifiName != nil ? "wifi" : phone.network == "Mobile data" ? "cellularbars" : "wifi.slash"),
                    title: "Phone network",
                    value: phone.wifiName ?? (phone.network == "Mobile data" ? "Mobile data" : phone.network ?? "Unknown"),
                    ok: phone.network != nil)
            ConnRow(icon: phone.bluetoothOn == false ? .bluetoothOff : .bluetooth, title: "Phone Bluetooth",
                    value: phone.bluetoothOn.map { $0 ? "On" : "Off" } ?? "Unknown", ok: phone.bluetoothOn ?? false)
            ConnRow(icon: .symbol(MacState.shared.wifiOn ? "wifi" : "wifi.slash"), title: "This Mac",
                    value: MacState.shared.currentSSID ?? (MacState.shared.wifiOn ? (MacState.shared.onWiFi ? "Wi-Fi" : "Not on Wi-Fi") : "Wi-Fi off"),
                    ok: MacState.shared.onWiFi)
            // A link over Wi-Fi means the two share a network.
            let same = !phone.viaBluetooth || (MacState.shared.currentSSID != nil && MacState.shared.currentSSID == phone.wifiName)
            Text(same ? "Same network: fastest connection" : "Different networks")
                .font(.gs(12)).foregroundStyle(same ? p.primary : p.onSurfaceVariant)
                .padding(.leading, 6).padding(.top, 4)
            HotspotTile().padding(.top, 8)
        }
        .padding(14)
        .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

private enum ConnIcon { case symbol(String), bluetooth, bluetoothOff }

private struct ConnRow: View {
    var icon: ConnIcon
    var title: String
    var value: String
    var ok: Bool
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch icon {
                case let .symbol(name): Image(systemName: name).font(.system(size: 14, weight: .semibold))
                case .bluetooth: BluetoothGlyph().frame(width: 15, height: 15)
                case .bluetoothOff: BluetoothGlyph(slashed: true).frame(width: 15, height: 15)
                }
            }
            .foregroundStyle(ok ? p.onPrimaryContainer : p.onSurfaceVariant)
            .frame(width: 36, height: 36)
            .background(ok ? p.primaryContainer : p.cardHigh, in: Circle())
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.gs(12)).foregroundStyle(p.onSurfaceVariant)
                Text(value).font(.gs(14, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - calls, notifications

private struct CallsMini: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        let missed = phone.recents.prefix(20).filter { $0.type == "missed" && $0.at > Date().addingTimeInterval(-86400) }.count
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Calls").font(.gs(14, .medium)).foregroundStyle(p.onSurfaceVariant)
                if missed > 0 {
                    Text("\(missed) missed").font(.gs(11, .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 8).frame(height: 20).background(Color.red.opacity(0.85), in: Capsule())
                }
                Spacer()
                Button("Open") { TandemWindow.shared.nav.page = .calls }.buttonStyle(.plain).font(.gs(13, .medium)).foregroundStyle(p.primary)
            }
            .padding(.horizontal, 6)
            if phone.recents.isEmpty {
                Text("No calls yet").font(.gs(13)).foregroundStyle(p.onSurfaceVariant).padding(6)
            }
            ForEach(phone.recents.prefix(3)) { r in
                let name = r.name ?? phone.contactName(for: r.number) ?? r.number
                HStack(spacing: 12) {
                    PersonAvatar(text: Contact.initialsOf(name), size: 36)
                        .overlay(alignment: .bottomTrailing) { if r.whatsapp { WhatsAppMark(size: 14).offset(x: 2, y: 2) } }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(name).font(.gs(14, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                        Text((r.whatsapp ? "WhatsApp · " : "") + r.at.formatted(.relative(presentation: .named)))
                            .font(.gs(12)).foregroundStyle(r.type == "missed" ? Color.red : p.onSurfaceVariant)
                    }
                    Spacer(minLength: 0)
                    CallOptions(phone: phone, contact: phone.contact(for: r), number: r.number.isEmpty ? nil : r.number)
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
            }
        }
        .padding(14)
        .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

private struct NotificationsMini: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Notifications").font(.gs(14, .medium)).foregroundStyle(p.onSurfaceVariant)
                if !phone.notifications.isEmpty {
                    Text("\(phone.notifications.count)").font(.gs(11, .medium)).foregroundStyle(p.onPrimaryContainer)
                        .padding(.horizontal, 8).frame(height: 20).background(p.primaryContainer, in: Capsule())
                }
                Spacer()
                Button("Open") { TandemWindow.shared.nav.page = .notifications }.buttonStyle(.plain).font(.gs(13, .medium)).foregroundStyle(p.primary)
            }
            .padding(.horizontal, 6)
            if phone.notifications.isEmpty {
                Text("You're all caught up").font(.gs(13)).foregroundStyle(p.onSurfaceVariant).padding(6)
            }
            ForEach(Array(phone.notifications.filter { !$0.silent }.prefix(3))) { n in
                HStack(spacing: 12) {
                    Group {
                        if let icon = phone.icons[n.pkg] {
                            Image(nsImage: icon).resizable().frame(width: 20, height: 20)
                        } else {
                            Image(systemName: "bell.fill").font(.system(size: 13))
                        }
                    }
                    .foregroundStyle(p.onSurfaceVariant).frame(width: 36, height: 36).background(p.cardHigh, in: Circle())
                    VStack(alignment: .leading, spacing: 0) {
                        Text(n.title).font(.gs(14, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                        Text(n.text).font(.gs(12)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(n.time.formatted(date: .omitted, time: .shortened)).font(.gs(11)).foregroundStyle(p.onSurfaceVariant)
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.9, anchor: .top)),
                                        removal: .move(edge: .trailing).combined(with: .opacity)))
            }
        }
        .padding(14)
        .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .animation(.m3Bouncy, value: phone.notifications)
    }
}

// MARK: - camera, photo, link

private struct ContinuityCameraCard: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var camera = ContinuityCamera.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continuity Camera").font(.gs(14, .medium)).foregroundStyle(p.onSurfaceVariant).padding(.leading, 6)
            HStack(spacing: 8) {
                cameraButton(mode: .photo, symbol: "camera", label: "Take photo")
                cameraButton(mode: .document, symbol: "doc.viewfinder", label: "Scan doc")
            }
        }
        .padding(14)
        .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private func cameraButton(mode: ContinuityCamera.Mode, symbol: String, label: String) -> some View {
        let waiting = camera.activeMode == mode
        return Button { camera.request(mode, phone: phone) } label: {
            HStack(spacing: 8) {
                if waiting {
                    LoadingIndicator(size: 16)
                } else {
                    Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                }
                Text(waiting ? "On phone…" : label).font(.gs(13, .medium)).lineLimit(1)
            }
            .foregroundStyle(waiting ? p.onPrimaryContainer : p.onSurface)
            .frame(maxWidth: .infinity).frame(height: 44)
            .background(waiting ? p.primaryContainer : p.cardHigh, in: RoundedRectangle(cornerRadius: waiting ? 16 : 22, style: .continuous))
            .animation(.m3Bouncy, value: waiting)
        }
        .buttonStyle(Pressable())
        .disabled(!phone.connected)
        .opacity(phone.connected ? 1 : 0.45)
    }
}

private struct PhotoTile: View {
    let photo: NSImage
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Latest photo").font(.gs(14, .medium)).foregroundStyle(p.onSurfaceVariant).padding(.leading, 6)
            Image(nsImage: photo).resizable().scaledToFill().frame(width: 272, height: 190)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onDrag { NSItemProvider(object: photo) }
        }
        .padding(14)
        .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

private struct OpenLinkCard: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var link = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Open on phone").font(.gs(14, .medium)).foregroundStyle(p.onSurfaceVariant).padding(.leading, 6)
            HStack(spacing: 8) {
                TextField("Paste a link", text: $link).textFieldStyle(.plain).font(.gs(14))
                    .padding(.horizontal, 14).frame(height: 42).background(p.cardHigh, in: Capsule())
                    .onSubmit(open)
                Button(action: open) {
                    Image(systemName: "arrow.up.forward").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(p.onPrimary).frame(width: 42, height: 42).background(p.primary, in: Circle())
                }
                .buttonStyle(Pressable()).disabled(link.isEmpty)
            }
        }
        .padding(14)
        .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onAppear { if let s = NSPasteboard.general.string(forType: .string), s.hasPrefix("http") { link = s } }
    }

    private func open() {
        var url = link.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { return }
        if !url.contains("://") { url = "https://" + url }
        phone.openOnPhone(url)
        link = ""
    }
}


/// The phone's status bar, as Android draws it: ringer, Do Not Disturb, mobile bars with
/// the radio (5G, LTE…), Wi-Fi strength, and the battery.
struct PhoneStatusBar: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 10) {
            switch phone.state.ringer {
            case "vibrate": Image(systemName: "iphone.radiowaves.left.and.right").font(.system(size: 14, weight: .semibold))
            case "silent": Image(systemName: "bell.slash.fill").font(.system(size: 13, weight: .semibold))
            default: EmptyView()
            }
            if phone.state.dnd { Image(systemName: "minus.circle.fill").font(.system(size: 14)) }
            if let bars = phone.signal {
                HStack(spacing: 3) {
                    if let r = phone.radio { Text(r).font(.gs(12, .bold)) }
                    Image(systemName: "cellularbars", variableValue: Double(bars) / 4).font(.system(size: 15, weight: .semibold))
                }
            }
            if phone.wifiName != nil || phone.network == "Wi-Fi" {
                Image(systemName: "wifi", variableValue: Double(phone.wifiLevel ?? 4) / 4).font(.system(size: 15, weight: .semibold))
            }
            if phone.viaBluetooth { BluetoothGlyph().frame(width: 15, height: 15).help("Connected over Bluetooth") }
            if let b = phone.battery {
                AndroidBattery(level: b, charging: phone.charging, height: 17, digits: 0.6)
            }
        }
        .foregroundStyle(p.onSurface)
        .animation(.m3, value: phone.signal)
        .animation(.m3, value: phone.wifiLevel)
    }
}
