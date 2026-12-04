import AppKit
import SwiftUI

/// `Tandem --snapshot <dir>`: renders each surface with sample data over the wallpaper to
/// PNGs, for checking the design without a phone. Blur can't be rendered offscreen, so
/// the wallpaper behind each panel is blurred instead.
@MainActor enum Snapshot {
    static func run(to dir: String) {
        snapshotting = true
        let phone = Phone.shared
        phone.linkState = .connected
        phone.name = "Pixel 11 Pro XL"
        phone.model = "Pixel 11 Pro XL"
        phone.battery = 82
        phone.network = "Wi-Fi"
        phone.wifiName = "Home Wi-Fi"
        phone.bluetoothOn = true
        phone.signal = 3
        phone.radio = "5G"
        phone.wifiLevel = 4
        phone.state.ringer = "vibrate"
        let now = Date()
        phone.notifications = [
            Notif(id: "1", pkg: "messages", app: "Messages", title: "Matt", text: "Hey! Are we still down for meeting up on Saturday? I think Tyler wanted to as well.",
                  time: now, picture: nil, actions: [NotifAction(index: 0, title: "Mark as read", reply: false), NotifAction(index: 1, title: "Reply", reply: true)],
                  silent: false, conversation: true),
            Notif(id: "2", pkg: "messages", app: "Messages", title: "Rebecca", text: "Are you coming over? I'm making a bunch of food",
                  time: now.addingTimeInterval(-300), picture: nil, actions: [], silent: false, conversation: true),
            Notif(id: "3", pkg: "gmail", app: "Gmail", title: "Matt Adams, Sung Cho", text: "Issue 232601446: QS tiles spacing",
                  time: now.addingTimeInterval(-480), picture: nil, actions: [], silent: false, conversation: false),
            Notif(id: "4", pkg: "weather", app: "Weather", title: "Weather in New York", text: "72° today · Partly cloudy",
                  time: now.addingTimeInterval(-540), picture: nil, actions: [], silent: true, conversation: false),
        ]
        let wallpaper = NSScreen.main.flatMap { NSWorkspace.shared.desktopImageURL(for: $0) }.flatMap { NSImage(contentsOf: $0) }
        func save<V: View>(_ name: String, _ view: V) {
            let framed = ZStack {
                if let wallpaper {
                    Image(nsImage: wallpaper).resizable().scaledToFill().blur(radius: 28)
                } else {
                    Color.gray
                }
                view.padding(40)
            }
            .fixedSize()
            let r = ImageRenderer(content: framed)
            r.scale = 2
            guard let cg = r.cgImage,
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                print("snapshot: \(name) failed")
                return
            }
            do { try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")) } catch { print("snapshot: \(error)") }
            print("snapshot: \(name) ok")
        }
        save("shade", ShadeView(openSetup: {}))
        save("widget", PhoneWidget())
        save("setup", SetupView(apkURL: "http://192.168.1.20:47802/tandem.apk", close: {}))
        save("sheet", ConnectSheetStill())
        save("headsup", NotifCard(n: phone.notifications[0], expandedByDefault: true).glass(26).frame(width: 380))
        let fx = TransferFX.shared
        fx.job = TransferFX.Job(toPhone: true, title: "Boarding pass.pdf", total: 100, done: 62)
        fx.waveStart = Date().addingTimeInterval(-0.55)
        save("wave", WaveView().frame(width: 1100, height: 680).background(Color.black.opacity(0.85)))
        save("transfer", TransferCard().frame(width: 380))
        ConnectMoment.shared.shown = true
        save("stack", HeadsUpView())
        ConnectMoment.shared.shown = false
        phone.viaBluetooth = true
        save("shade-bluetooth", ShadeView(openSetup: {}))
        phone.viaBluetooth = false
        phone.linkState = .searching
        save("statusbar", PhoneStatusBar().padding(20).background(Palette.shared.card))
        save("not-connected", ConnectionStatePanel(compact: true, openSetup: {}).frame(width: 380).background(Palette.shared.card))
        phone.deviceId = "primary"
        phone.contacts = [
            Contact(name: "Alex Rivera", numbers: [("+1 415 555 0134", "Mobile")], starred: true),
            Contact(name: "Min Harada", numbers: [("+1 555 695 3875", "Mobile")], starred: true, waVoice: 11, waVideo: 12),
            Contact(name: "Ben Ortiz", numbers: [("+1 555 201 7781", "Mobile")], starred: true),
            Contact(name: "Priya Shah", numbers: [("+1 646 555 0198", "Mobile"), ("+1 212 555 0111", "Work")], starred: false),
            Contact(name: "Sam Lee", numbers: [("+1 917 555 0175", "Home")], starred: false),
        ]
        phone.recents = [
            RecentCall(number: "", name: "Min Harada", type: "in", at: now.addingTimeInterval(-300), duration: 420, app: "whatsapp", video: true),
            RecentCall(number: "+1 415 555 0134", name: "Alex Rivera", type: "missed", at: now.addingTimeInterval(-600), duration: 0),
            RecentCall(number: "", name: "Ben Ortiz", type: "missed", at: now.addingTimeInterval(-1800), duration: 0, app: "whatsapp"),
            RecentCall(number: "+1 917 555 0175", name: nil, type: "out", at: now.addingTimeInterval(-7200), duration: 300),
        ]
        phone.linkState = .connected
        save("calls", CallsPage().frame(width: 760).padding(20).background(Palette.shared.glass).foregroundStyle(Palette.shared.onSurface))
        phone.call = CallInfo(state: "active", number: "+1 415 555 0134", name: "Alex Rivera", since: now.addingTimeInterval(-83))
        save("in-call", CallsPage().frame(width: 760).padding(20).background(Palette.shared.glass).foregroundStyle(Palette.shared.onSurface))
        phone.call = CallInfo(state: "ringing", number: "+1 415 555 0134", name: "Alex Rivera", since: now)
        save("ringing", CallsPage().frame(width: 760).padding(20).background(Palette.shared.glass).foregroundStyle(Palette.shared.onSurface))
        CallMoment.shared.update(phone)
        save("call-card", CallCard().frame(width: 380))
        let tab = Phone(deviceId: "tab")
        tab.name = "Galaxy Tab S10"
        tab.kind = "tablet"
        Devices.shared.previewAdd(tab)
        save("devices", DevicesPage().frame(width: 700).padding(20).background(Palette.shared.glass))
        save("device-icons", HStack(spacing: 30) {
            DeviceIcon(symbol: "smartphone", badge: .symbol("wifi.slash"), size: 76)
            DeviceIcon(symbol: "smartphone", badge: .bluetoothOff, size: 76)
            DeviceIcon(symbol: "smartphone", badge: .symbol("exclamationmark"), size: 76)
        }.padding(20).background(Palette.shared.card))
        phone.linkState = .connected
        fx.job?.finished = true
        save("transfer-done", TransferCard())
        phone.state = Phone.PhoneState(volume: 64, ringer: "vibrate", dnd: false, dndAccess: true, torch: false)
        phone.media = Phone.Media(app: "YouTube Music", title: "Midnight City", artist: "M83", art: nil, playing: true,
                                  position: 98_000, duration: 243_000, sampled: Date())
        let nav = TandemWindow.Nav()
        save("window-phone", TandemRoot(nav: nav).frame(width: 1060, height: 1100))
        nav.page = .settings
        save("window-settings", TandemRoot(nav: nav).frame(width: 1060, height: 720))
        save("notch-closed", NotchIslandView(modeOverride: .closed))
        save("notch-open", NotchIslandView(modeOverride: .open))
        save("notch-drop", NotchIslandView(modeOverride: .drop))
        save("notch-connected", NotchIslandView(modeOverride: .connected))
        CodeMoment.shared.show(code: "836608", pkg: "messages", app: "Messages", title: "Google", key: "snap-code")
        save("notch-code", NotchIslandView(modeOverride: .code))
        save("notch-open-code", NotchIslandView(modeOverride: .open))
        CodeMoment.shared.dismiss()
        fx.job = TransferFX.Job(toPhone: true, title: "Vacation_Photos.zip", total: 100, done: 64)
        save("notch-transfer", NotchIslandView(modeOverride: .transfer))
        fx.job = nil
        phone.call = CallInfo(state: "ringing", number: "+1 415 555 0134", name: "Alex Rivera", since: now)
        CallMoment.shared.update(phone)
        save("notch-call", NotchIslandView(modeOverride: .call))
        phone.call = nil
        Handoff.shared.phonePage(["url": "https://github.com/jonnyoo/glance", "title": "jonnyoo/glance", "app": "Chrome"])
        save("notch-handoff", NotchIslandView(modeOverride: .handoff))
        Handoff.shared.phonePage([:])
        NotchIsland.shared.toast = NotchIsland.Toast(title: "Photo from Pixel 11 Pro XL", subtitle: "Saved to Desktop & copied", symbol: "camera.fill", actionTitle: "Show", run: {})
        save("notch-toast", NotchIslandView(modeOverride: .toast))
        NotchIsland.shared.toast = nil
        save("battery", HStack(spacing: 28) {
            AndroidBattery(level: 87, height: 28)
            AndroidBattery(level: 87, charging: true, height: 28)
            AndroidBattery(level: 14, height: 28)
            AndroidBattery(level: 64, vertical: true, height: 44)
            AndroidBattery(level: 64, charging: true, vertical: true, height: 44)
        }.padding(20).background(Palette.shared.card, in: Capsule()))
        let gallery = VStack(spacing: 14) {
            HStack(spacing: 14) {
                StatePanel(tone: .idle, symbol: "bell", title: "You're all caught up")
                StatePanel(tone: .success, symbol: "checkmark", title: "Connected to Pixel 11 Pro XL")
                StatePanel(tone: .attention, symbol: "lock.shield", title: "Allow All files access",
                           message: "In Tandem on the phone: Settings → All files access.",
                           actions: [StateAction(title: "Try again") {}])
            }
            HStack(spacing: 14) {
                StatePanel(tone: .error, symbol: "exclamationmark", title: "Couldn't open this folder",
                           message: "It may have been moved or deleted on the phone.",
                           actions: [StateAction(title: "Try again") {}, StateAction(title: "Go to Internal storage", primary: false) {}])
                StatePanel(tone: .offline, symbol: "wifi.slash", title: "Can't reach Pixel 11 Pro XL",
                           message: "Here's what Tandem checked.", actions: [StateAction(title: "Try again") {}]) {
                    VStack(alignment: .leading, spacing: 10) {
                        StateChip(tone: .success, symbol: "checkmark", label: "Wi-Fi is on on this Mac")
                        StateChip(tone: .idle, symbol: "minus", label: "Pixel 11 Pro XL isn't nearby over Bluetooth")
                        StateChip(tone: .success, symbol: "checkmark", label: "Wireless debugging is connected")
                    }
                    .padding(16).background(Palette.shared.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
            StateBanner(tone: .idle, symbol: "arrow.triangle.2.circlepath", title: "Reconnecting to Pixel 11 Pro XL…")
        }
        .padding(20).frame(width: 1100).background(Palette.shared.glass)
        save("states", gallery)
        save("loader", HStack(spacing: 30) { LoadingIndicator(size: 64); LoadingIndicator(size: 64, contained: true) })
    }
}

/// The connection sheet in its finished state, for snapshots.
private struct ConnectSheetStill: View {
    @ObservedObject var p = Palette.shared
    var body: some View {
        VStack(spacing: 14) {
            PhoneArt().frame(width: 74, height: 148)
            Text("Pixel 11 Pro XL").font(.gs(22)).foregroundStyle(p.onSurface)
            ZStack {
                MShape.cookie9.shape.fill(p.primary)
                Image(systemName: "checkmark").font(.system(size: 22, weight: .bold)).foregroundStyle(p.onPrimary)
            }
            .frame(width: 52, height: 52)
            Text("Connected").font(.gs(16, .medium)).foregroundStyle(p.onSurface)
            Text("Notifications, clipboard and files are on").font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
            Button("Done") {}.buttonStyle(FilledButton())
        }
        .padding(.horizontal, 40).padding(.top, 26).padding(.bottom, 22)
        .frame(width: 400)
        .glass(34)
    }
}
