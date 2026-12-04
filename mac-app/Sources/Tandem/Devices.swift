import AppKit
import SwiftUI

/// Every paired device: the primary (`Phone.shared`, the one the menu bar panel shows) and
/// the others (a tablet, a second phone…). Owns the link listener and hands each new
/// connection to the device whose key it uses; a connection on the pending key is a new
/// device, paired from the QR code.
final class Devices: ObservableObject {
    static let shared = Devices()

    /// Paired devices other than the primary.
    @Published private(set) var others: [Phone] = []
    var all: [Phone] { [Phone.shared] + others }

    private let server = LinkServer()

    func start() {
        for d in Pairing.shared.devices.dropFirst() { add(Phone(deviceId: d.id)) }
        server.onConnection = { [weak self] c in self?.route(c) }
        server.start()
        Phone.shared.start()
    }

    private func add(_ p: Phone) {
        // Others share the primary's surfaces: heads-up cards (labelled with the device) and info.
        p.onHeadsUp = { [weak p] n in
            HeadsUp.shared.show(Notif(id: n.id, pkg: n.pkg, app: "\(n.app) · \(p?.name ?? "")", title: n.title, text: n.text, time: n.time,
                                      picture: n.picture, actions: n.actions, silent: n.silent, conversation: n.conversation))
        }
        p.onInfo = Phone.shared.onInfo
        p.onConnected = { [weak p] in
            HeadsUp.shared.info("\(p?.name ?? "Device") connected", "Notifications, clipboard and files are on", action: nil, run: nil)
        }
        others.append(p)
        p.start()
    }

    /// Which device a connection is, decided by the key its first frame opens with.
    private func route(_ c: LinkConnection) {
        c.candidates = Pairing.shared.candidates
        c.onAuthenticated = { [weak self, weak c] id in
            guard let self, let c else { return }
            DispatchQueue.main.sync { self.resolve(id, c)?.attach(c) }
        }
        c.start()
    }

    private func resolve(_ id: String?, _ c: LinkConnection) -> Phone? {
        if let id { return all.first { $0.deviceId == id } }
        // The pending key: a newly paired device.
        let newId = Pairing.shared.adoptPending()
        c.deviceId = newId
        log("pairing: new device paired")
        if Phone.shared.deviceId == nil {
            Phone.shared.deviceId = newId
            return Phone.shared
        }
        let p = Phone(deviceId: newId)
        add(p)
        return p
    }

    func device(_ id: String) -> Phone? { all.first { $0.deviceId == id } }

    /// Snapshots only: show a device without starting it.
    func previewAdd(_ p: Phone) { others.append(p) }

    /// Mac-wide messages (its state, wallpaper, Handoff, presence) go to every device.
    func broadcast(_ m: [String: Any]) {
        for p in all where p.connected { p.send(m) }
    }

    /// Unpair a device. The primary can't be forgotten while others depend on it being first;
    /// forgetting it promotes the next one.
    func forget(_ p: Phone) {
        guard let id = p.deviceId else { return }
        p.send(["t": "unpaired"])
        p.disconnect()
        Pairing.shared.forget(id)
        if p === Phone.shared {
            Phone.shared.deviceId = Pairing.shared.primaryId
            Phone.shared.reset()
            if let next = others.first(where: { $0.deviceId == Pairing.shared.primaryId }) {
                next.disconnect()
                others.removeAll { $0 === next }
            }
        } else {
            others.removeAll { $0 === p }
        }
    }
}
