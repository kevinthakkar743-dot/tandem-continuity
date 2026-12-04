import AppKit
import SwiftUI

/// Devices: every paired phone and tablet, how each is connected, and adding another.
struct DevicesPage: View {
    @ObservedObject var devices = Devices.shared
    @ObservedObject var primary = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: "Devices", subtitle: "Phones and tablets that work with this Mac")
            ForEach(devices.all.filter { $0.deviceId != nil }, id: \.deviceId) { d in
                DeviceCard(phone: d)
            }
            Button { (NSApp.delegate as? AppDelegate)?.openSetupFromWindow() } label: {
                HStack(spacing: 14) {
                    Image(systemName: "plus").font(.system(size: 20, weight: .semibold)).foregroundStyle(p.onPrimaryContainer)
                        .frame(width: 56, height: 56).background(p.primaryContainer, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Add a phone or tablet").font(.gs(16, .medium)).foregroundStyle(p.onSurface)
                        Text("Install Tandem on it, then scan the code").font(.gs(13)).foregroundStyle(p.onSurfaceVariant)
                    }
                    Spacer()
                }
                .padding(16)
                .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(Pressable())
        }
    }
}

/// One device: its glyph in a container (lit when connected), name, how it's connected, actions.
struct DeviceCard: View {
    @ObservedObject var phone: Phone
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 14) {
            DeviceIcon(symbol: phone.kind == "tablet" ? "ipad.landscape" : "smartphone",
                       badge: phone.connected ? (phone.viaBluetooth ? .bluetoothOn : nil) : .symbol("wifi.slash"),
                       size: 56, on: phone.connected)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(phone.name).font(.gs(16, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                    if phone.isPrimary {
                        Text("Main").font(.gs(11, .medium)).foregroundStyle(p.onPrimaryContainer)
                            .padding(.horizontal, 8).padding(.vertical, 2).background(p.primaryContainer, in: Capsule())
                    }
                }
                Text(status).font(.gs(13)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
            }
            Spacer(minLength: 0)
            if phone.connected {
                Button("Send files") { pickFiles() }.buttonStyle(FilledButton(tonal: true))
            }
            Menu {
                Button("Forget \(phone.name)…", role: .destructive) { confirmForget() }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.onSurface)
                    .frame(width: 36, height: 36).background(p.cardHigh, in: Circle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
        .padding(16)
        .background(p.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .animation(.m3, value: phone.connected)
    }

    private var status: String {
        if phone.connected {
            return ["Connected", phone.viaBluetooth ? "Bluetooth" : phone.network, phone.battery.map { "\($0)%" }]
                .compactMap { $0 }.joined(separator: " · ")
        }
        if let last = phone.lastConnectedAt { return "Not connected · seen \(last.formatted(.relative(presentation: .named)))" }
        return "Not connected"
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Send"
        panel.message = "Send to \(phone.name)"
        if panel.runModal() == .OK { phone.sendFiles(panel.urls) }
    }

    private func confirmForget() {
        let a = NSAlert()
        a.messageText = "Forget \(phone.name)?"
        a.informativeText = "It disconnects and needs to be paired again to use Tandem with this Mac."
        a.addButton(withTitle: "Forget")
        a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { Devices.shared.forget(phone) }
    }
}
