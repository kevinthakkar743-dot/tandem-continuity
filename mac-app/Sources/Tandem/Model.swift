import AppKit
import CryptoKit
import Network
import SwiftUI

struct NotifAction: Hashable {
    let index: Int
    let title: String
    let reply: Bool
}

struct Notif: Identifiable, Equatable {
    let id: String // the phone's notification key
    let pkg: String
    let app: String
    let title: String
    let text: String
    let time: Date
    let picture: NSImage?
    let actions: [NotifAction]
    let silent: Bool
    let conversation: Bool

    static func == (a: Notif, b: Notif) -> Bool { a.id == b.id && a.time == b.time && a.text == b.text }
}

struct Transfer: Identifiable {
    enum State { case running, done, failed }
    let id: UInt32
    let name: String
    let toPhone: Bool
    var state: State
    var progress: Double
    var url: URL?
}

struct Contact: Identifiable, Equatable {
    var id: String { name + (numbers.first?.number ?? "") }
    let name: String
    let numbers: [(number: String, label: String)]
    let starred: Bool
    /// The contact's WhatsApp call entries on the phone (nil: not on WhatsApp).
    var waVoice: Int64? = nil
    var waVideo: Int64? = nil
    var onWhatsApp: Bool { waVoice != nil || waVideo != nil }
    static func == (a: Contact, b: Contact) -> Bool { a.id == b.id }

    var initials: String { Self.initialsOf(name) }

    /// "Min Harada" → "MH"; a bare number → "".
    static func initialsOf(_ name: String) -> String {
        guard name.contains(where: \.isLetter) else { return "" }
        return name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}

struct RecentCall: Identifiable, Equatable {
    var id: String { "\(at.timeIntervalSince1970)\(number)" }
    let number: String
    let name: String?
    let type: String // in, out, missed, rejected
    let at: Date
    let duration: TimeInterval
    var app: String? = nil // "whatsapp", or nil for a phone call
    var video = false
    var whatsapp: Bool { app == "whatsapp" }
}

struct CallInfo: Equatable {
    var state: String // ringing, dialing, active
    var number: String?
    var name: String?
    var since: Date
    var app: String? = nil
    var video = false
    var whatsapp: Bool { app == "whatsapp" }
    var title: String { name ?? number ?? "Unknown" }
}

struct Clip: Identifiable {
    let id = UUID()
    let text: String
    let image: NSImage?
    let imageData: Data?
    let imageHash: String?
    let fromPhone: Bool
    let time = Date()

    init(text: String, fromPhone: Bool) {
        self.text = text
        self.image = nil
        self.imageData = nil
        self.imageHash = nil
        self.fromPhone = fromPhone
    }

    init(image: NSImage, data: Data, hash: String, fromPhone: Bool) {
        self.text = ""
        self.image = image
        self.imageData = data
        self.imageHash = hash
        self.fromPhone = fromPhone
    }
}

/// Everything about one paired device (a phone or a tablet), and every action on it. Main
/// thread only. `Phone.shared` is the primary device, the one the menu bar panel is about;
/// the others live in `Devices.shared`.
final class Phone: ObservableObject {
    static let shared = Phone(deviceId: Pairing.shared.primaryId)

    enum LinkState { case unpaired, searching, connected }

    /// The pairing record this is (nil: nothing paired yet).
    var deviceId: String?
    var isPrimary: Bool { deviceId == nil || deviceId == Pairing.shared.primaryId }
    @Published var kind = "phone"

    init(deviceId: String?) {
        self.deviceId = deviceId
        linkState = deviceId == nil ? .unpaired : .searching
        if let d = deviceId.flatMap({ Pairing.shared.device($0) }) {
            name = d.name
            kind = d.kind
        }
        lastConnectedAt = UserDefaults.standard.object(forKey: pref("phone.lastConnected")) as? Date
    }

    /// Per-device settings keys (the primary keeps the original names).
    private func pref(_ key: String) -> String {
        guard let id = deviceId, !isPrimary else { return key }
        return "\(id).\(key)"
    }

    @Published var linkState: LinkState
    @Published var name = "Your phone"
    @Published var model = ""
    @Published var battery: Int?
    @Published var charging = false
    @Published var network: String?
    /// The phone's Wi-Fi network, and whether its Bluetooth is on (nil: not reported yet).
    @Published var wifiName: String?
    @Published var bluetoothOn: Bool?
    /// Mobile signal (0-4 bars) and radio ("5G", "LTE"…), Wi-Fi signal (0-4), as the phone's status bar shows them.
    @Published var signal: Int?
    @Published var radio: String?
    @Published var wifiLevel: Int?
    @Published var notificationAccess = true
    @Published var notifications: [Notif] = []
    @Published var icons: [String: NSImage] = [:]
    @Published var photo: NSImage?
    @Published var wallpaper: NSImage?
    @Published var clips: [Clip] = []
    @Published var transfers: [Transfer] = []
    @Published var ringing = false
    @Published var adbSerial: String?
    @Published var mirroring = false
    @Published var contacts: [Contact] = []
    @Published var recents: [RecentCall] = []
    /// The call on this device right now (nil: none).
    @Published var call: CallInfo?

    // Phone controls (v1.1)
    struct PhoneState: Equatable {
        var volume = 50
        var ringer = "normal"
        var dnd = false
        var dndAccess = false
        var torch = false
        var hotspot = false
        /// The phone's IPv4 addresses (its hotspot gateway among them while the hotspot is on).
        var ips: [String] = []
    }

    struct Media: Equatable {
        var app = ""
        var title = ""
        var artist = ""
        var art: NSImage?
        var playing = false
        var position: Double = 0 // ms at `sampled`
        var duration: Double = 0
        var sampled = Date()

        /// Where playback is now, extrapolated from the last sample.
        var now: Double {
            guard playing else { return position }
            return min(duration > 0 ? duration : .infinity, position + Date().timeIntervalSince(sampled) * 1000)
        }
    }

    @Published var state = PhoneState()

    enum Hotspot { case off, joining, on, leaving }
    @Published var hotspot: Hotspot = .off
    @Published var media: Media?

    /// Called when a phone connects (for the Fast Pair-style sheet) and for heads-up cards.
    var onConnected: (() -> Void)?
    var onHeadsUp: ((Notif) -> Void)?
    var onInfo: ((String, String, String?, (() -> Void)?) -> Void)?

    private var link: LinkConnection?
    /// Extra connections the phone opened for file pieces (parallel lanes).
    private var lanes: [LinkConnection] = []
    private var lastHeard = Date()
    private var incoming: [UInt32: (FileHandle, URL, Int64, Int64)] = [:]
    /// Incoming transfers that are Phone Files downloads (id → request), not "received" files.
    private var browsed: [UInt32: Int] = [:]
    /// Incoming transfers that are Continuity Camera captures (id → request).
    private var cameraTransfers: [UInt32: Int] = [:]
    private var lastClip: String?
    private var lastClipImageHash: String?
    private var pasteboardCount = NSPasteboard.general.changeCount
    private var everConnected = false
    private var outgoing: Set<UInt32> = []
    private var cancelled: Set<UInt32> = []
    private let cancelLock = NSLock()

    private func isCancelled(_ id: UInt32) -> Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return cancelled.contains(id)
    }
    private var lastDisconnect = Date.distantPast
    private let launched = Date()
    /// The phone answered with a different key: it was paired with another Mac.
    @Published var authMismatch = false
    @Published private(set) var lastConnectedAt: Date?
    var wasConnectedThisLaunch: Bool { everConnected }

    /// "Try again": call the remembered phone now and ask over Bluetooth.
    func retryNow() {
        dialing = false
        redial()
        BleBackup.shared.probe()
    }

    /// Seconds the link has been down (since launch if it never came up).
    var downFor: TimeInterval {
        connected ? 0 : Date().timeIntervalSince(everConnected ? lastDisconnect : launched)
    }

    var connected: Bool { linkState == .connected }
    /// The link runs over Bluetooth (not on the same network): no screen mirroring, slower files.
    @Published var viaBluetooth = false

    func start() {
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.keepAlive() }
        // Remembered phone: call it directly instead of waiting to be found.
        Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.redial() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.redial() }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.watchPasteboard() }
    }

    // MARK: link

    /// Connect out to the phone (used on its hotspot, where it can't find the Mac by NSD).
    /// The phone still speaks first, so the same LinkConnection handles it.
    func dial(host: String, force: Bool = false) {
        guard force || !connected || viaBluetooth, let id = deviceId, let d = Pairing.shared.device(id) else { return }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: LinkServer.port)!, using: .tcp)
        accept(LinkConnection(conn, queue: DispatchQueue(label: "tandem.dial")), key: d.key)
    }

    /// Four lanes for file pieces, opened by this Mac to the phone. Connections the Mac opens
    /// send at full Wi-Fi speed (52 MB/s each, measured); ones its networking framework
    /// accepts manage about 4 MB/s. The phone files each as a lane of the link.
    private func openLanes(to host: String) {
        guard let id = deviceId, let key = Pairing.shared.device(id)?.key else { return }
        log("lanes: opening \(Self.laneCount) to \(host)")
        lanes.forEach { $0.close() }
        lanes = []
        dialLanes(host, id: id, key: key, count: Self.laneCount, tries: 3)
    }

    /// How many lanes to open (4 unless tuned with `defaults write com.tandem.mac laneCount N`).
    static var laneCount: Int {
        let n = UserDefaults.standard.integer(forKey: "laneCount")
        return n > 0 ? min(n, 16) : 4
    }

    /// Opens lanes; a few seconds later tops up any that didn't come up (the phone may have
    /// been busy), while the link is still the same.
    private func dialLanes(_ host: String, id: String, key: Data, count: Int, tries: Int) {
        let owner = link
        for i in 0 ..< count {
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: LinkServer.port)!, using: .tcp)
            let lane = LinkConnection(conn, queue: DispatchQueue(label: "tandem.lane.\(i)", qos: .userInitiated))
            lane.candidates = [(id, key)]
            attach(lane)
            lane.start()
        }
        guard tries > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            let want = Self.laneCount
            guard let self, self.link === owner, owner != nil, self.lanes.count < want else { return }
            log("lanes: \(self.lanes.count) of \(want) up, opening \(want - self.lanes.count) more")
            self.dialLanes(host, id: id, key: key, count: want - self.lanes.count, tries: tries - 1)
        }
    }

    /// A connection to this device, made by this Mac (dial, Bluetooth): only its key applies.
    func accept(_ c: LinkConnection, key: Data) {
        c.candidates = [(deviceId, key)]
        attach(c)
        c.start()
    }

    /// Wires a connection to this device. The hub calls this once the first frame shows who it is.
    func attach(_ c: LinkConnection) {
        c.onMessage = { [weak self, weak c] m in
            DispatchQueue.main.async {
                guard let self, let c else { return }
                // A data lane, not a new link: it only carries file pieces.
                if (m["t"] as? String) == "lane" {
                    if !self.lanes.contains(where: { $0 === c }) { self.lanes.append(c) }
                    log("lanes: \(self.lanes.count) up")
                    return
                }
                if self.lanes.contains(where: { $0 === c }) { return }
                self.lastHeard = Date()
                if self.link !== c {
                    // First authenticated message on this connection: it becomes the link.
                    self.link?.close()
                    self.link = c
                    self.viaBluetooth = c.bluetooth
                    self.linkSince = Date()
                    log("link: up over \(c.bluetooth ? "Bluetooth" : "Wi-Fi")")
                    if let host = c.remoteHost, !host.hasPrefix("127.") {
                        UserDefaults.standard.set(host, forKey: self.pref("phone.lastHost"))
                    }
                    if !c.bluetooth, let host = c.remoteHost ?? UserDefaults.standard.string(forKey: self.pref("phone.lastHost")) {
                        self.openLanes(to: host)
                    } else if !c.bluetooth {
                        log("lanes: no address for the phone")
                    }
                }
                self.handle(m)
            }
        }
        c.onChunk = { [weak self] id, data in
            DispatchQueue.main.async { self?.receiveChunk(id, data) }
        }
        c.onChunkAt = { [weak self] id, at, data in
            DispatchQueue.main.async { self?.receiveChunk(id, data, at: at) }
        }
        c.onAuthFailed = { [weak self] in
            DispatchQueue.main.async {
                guard let self, !self.connected else { return }
                self.authMismatch = true
                log("link: phone uses a different pairing key")
            }
        }
        c.onClose = { [weak self, weak c] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.lanes.removeAll { $0 === c || $0 === nil }
                guard self.link === c else { return }
                self.link = nil
                self.lanes.forEach { $0.close() }
                self.lanes = []
                self.lastDisconnect = Date()
                if self.isPrimary { Handoff.shared.linkDown() }
                self.linkState = self.deviceId == nil ? .unpaired : .searching
            }
        }
    }

    private var dialing = false

    private func redial() {
        guard deviceId != nil, !connected, !dialing,
              let host = UserDefaults.standard.string(forKey: pref("phone.lastHost")) else { return }
        dialing = true
        dial(host: host)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in self?.dialing = false }
    }

    /// The phone's address on the current link.
    var linkHost: String? { link?.remoteHost }

    func send(_ m: [String: Any]) {
        if let t = m["t"] as? String, t != "pong", t != "ping" { log("link → \(t)\((m["action"] as? String).map { " \($0)" } ?? "")") }
        link?.send(m)
    }

    // MARK: calls

    /// Calls placed or answered here use the Mac's mic and speakers once call audio is set up.
    func dial(_ number: String) {
        guard isPrimary, HandsFree.shared.isSetUp else { return send(["t": "call_cmd", "action": "dial", "number": number]) }
        HandsFree.shared.connect { self.send(["t": "call_cmd", "action": "dial", "number": number]) }
    }
    /// A WhatsApp call: in WhatsApp for Mac when it's installed (the Mac's own mic, camera and
    /// speakers), else started on the phone.
    func whatsAppCall(_ c: Contact, video: Bool = false, onPhone: Bool = false) {
        if !onPhone, WhatsApp.macApp != nil, let n = c.numbers.first.map(\.number), WhatsApp.openChat(n) { return }
        guard let id = video ? (c.waVideo ?? c.waVoice) : c.waVoice else { return }
        send(["t": "call_cmd", "action": "wa_call", "dataId": id, "video": video])
    }

    func answer() {
        if call?.whatsapp == true { return send(["t": "call_cmd", "action": "answer"]) }
        guard isPrimary, HandsFree.shared.isSetUp else { return send(["t": "call_cmd", "action": "answer"]) }
        HandsFree.shared.connect { self.send(["t": "call_cmd", "action": "answer"]) }
    }
    func endCall() { send(["t": "call_cmd", "action": "end"]) }
    func silence() { send(["t": "call_cmd", "action": "silence"]) }

    /// The contact a recent call is with: by name (WhatsApp keeps names only), else by number.
    func contact(for call: RecentCall) -> Contact? {
        if let n = call.name, let c = contacts.first(where: { $0.name == n }) { return c }
        let tail = String(call.number.filter(\.isNumber).suffix(9))
        guard tail.count >= 6 else { return nil }
        return contacts.first { $0.numbers.contains { String($0.number.filter(\.isNumber).suffix(9)) == tail } }
    }

    /// A contact's name for a number, matching on the last 9 digits (formats differ).
    func contactName(for number: String) -> String? {
        let tail = String(number.filter(\.isNumber).suffix(9))
        guard tail.count >= 6 else { return nil }
        return contacts.first { $0.numbers.contains { String($0.number.filter(\.isNumber).suffix(9)) == tail } }?.name
    }

    /// Ends the current link (it may come back by itself).
    func disconnect() { link?.close() }

    /// Back to a blank slate for whichever device this now is (after a forget).
    func reset() {
        let d = deviceId.flatMap { Pairing.shared.device($0) }
        name = d?.name ?? "Your phone"
        kind = d?.kind ?? "phone"
        notifications = []
        battery = nil
        media = nil
        linkState = deviceId == nil ? .unpaired : .searching
    }

    /// The phone told us (over Bluetooth) that it has no link: close ours at once.
    /// Ends the link now (it went with a network this Mac just left); discovery or a dial
    /// brings it back.
    func closeLink() {
        link?.close()
    }

    func dropLink() {
        // A just-made link can't be the dead one (the beacon may lag a moment behind).
        guard Date().timeIntervalSince(linkSince) > 8 else { return }
        link?.close()
    }
    private var linkSince = Date.distantPast

    private func keepAlive() {
        guard let link else { return }
        // A heartbeat every 5 s; 15 s of silence means the phone left (Wi-Fi off, out of range):
        // drop the link so the Bluetooth channel can take over quickly.
        if Date().timeIntervalSince(lastHeard) > 15 {
            log("link: phone went quiet, dropping the link")
            link.close()
        } else {
            link.send(["t": "ping"])
        }
    }

    private func handle(_ m: [String: Any]) {
        let t = m["t"] as? String ?? "?"
        if t != "ping" && t != "pong" && t != "app_icon" { log("link ← \(t)") }
        switch m["t"] as? String {
        case "hello":
            authMismatch = false
            lastConnectedAt = Date()
            UserDefaults.standard.set(lastConnectedAt, forKey: pref("phone.lastConnected"))
            name = m["name"] as? String ?? name
            model = m["model"] as? String ?? ""
            kind = m["kind"] as? String ?? "phone"
            notificationAccess = m["notificationAccess"] as? Bool ?? true
            let wasConnected = linkState == .connected
            if let id = deviceId { Pairing.shared.update(id, name: name, kind: kind) }
            linkState = .connected
            MacState.shared.sendNow()
            Handoff.shared.sendAll()
            // Celebrate a real arrival, not a Wi-Fi blip: first time, or after a minute away.
            if !wasConnected, !everConnected || Date().timeIntervalSince(lastDisconnect) > 60 {
                onConnected?()
            }
            everConnected = true
        case "status":
            battery = m["battery"] as? Int
            charging = m["charging"] as? Bool ?? false
            network = m["network"] as? String
            wifiName = m["wifi"] as? String
            bluetoothOn = m["bluetooth"] as? Bool
            signal = m["signal"] as? Int
            radio = m["radio"] as? String
            wifiLevel = m["wifiLevel"] as? Int
        case "app_icon":
            if let pkg = m["pkg"] as? String, let img = image(m["png"]) { icons[pkg] = img }
        case "notif":
            guard let key = m["key"] as? String else { return }
            let n = Notif(
                id: key, pkg: m["pkg"] as? String ?? "", app: m["app"] as? String ?? "",
                title: m["title"] as? String ?? "", text: m["text"] as? String ?? "",
                time: Date(timeIntervalSince1970: (m["time"] as? Double ?? 0) / 1000),
                picture: image(m["picture"]),
                actions: (m["actions"] as? [[String: Any]] ?? []).compactMap { a in
                    guard let i = a["index"] as? Int, let t = a["title"] as? String else { return nil }
                    return NotifAction(index: i, title: t, reply: a["reply"] as? Bool ?? false)
                },
                silent: m["silent"] as? Bool ?? false,
                conversation: m["conversation"] as? Bool ?? false)
            withAnimation(.m3) {
                notifications.removeAll { $0.id == key }
                notifications.insert(n, at: 0)
            }
            // A code notification is already on the code card: no second card for it.
            if !n.silent, !CodeMoment.shared.covers(key) { onHeadsUp?(n) }
        case "notif_removed":
            if let key = m["key"] as? String { withAnimation(.m3) { notifications.removeAll { $0.id == key } } }
        case "phone_wallpaper":
            if let img = image(m["jpeg"]) { withAnimation(.m3) { wallpaper = img } }
        case "photo":
            if let img = image(m["jpeg"]) { withAnimation(.m3) { photo = img } }
        case "mirror_request":
            startMirror()
        case "shared_text", "clipboard":
            guard let text = m["text"] as? String else { return }
            receiveClipboard(text, announce: m["t"] as? String == "shared_text")
        case "clipboard_image":
            guard let b64 = m["data"] as? String, let raw = Data(base64Encoded: b64), !raw.isEmpty else { return }
            receiveClipboardImage(raw, mime: m["mime"] as? String ?? "image/png", hash: m["hash"] as? String)
        case "file_start":
            startIncoming(m)
        case "file_end":
            // Done once every piece has landed (lanes may still be delivering).
            if let id = (m["id"] as? Int).map({ UInt32(truncatingIfNeeded: $0) }), let t = incoming[id] {
                if t.3 >= t.2 { finishIncoming(id, ok: true) } else { ended.insert(id) }
            }
        case "file_cancel":
            if let id = (m["id"] as? Int).map({ UInt32(truncatingIfNeeded: $0) }) {
                if outgoing.contains(id) {
                    stopSend(id)
                } else {
                    finishIncoming(id, ok: false)
                }
            }
        case "phone_state":
            if let h = m["hotspot"] as? Bool, h != state.hotspot { log("phone hotspot: \(h ? "on" : "off")") }
            state = PhoneState(volume: m["volume"] as? Int ?? state.volume, ringer: m["ringer"] as? String ?? state.ringer,
                               dnd: m["dnd"] as? Bool ?? false, dndAccess: m["dndAccess"] as? Bool ?? false, torch: m["torch"] as? Bool ?? false,
                               hotspot: m["hotspot"] as? Bool ?? false, ips: m["ips"] as? [String] ?? [])
            MacState.shared.refresh()
            if state.hotspot { MacState.shared.phoneHotspotOn() }
        case "media":
            if m["active"] as? Bool == true {
                withAnimation(.m3) {
                    media = Media(app: m["app"] as? String ?? "", title: m["title"] as? String ?? "", artist: m["artist"] as? String ?? "",
                                  art: image(m["art"]) ?? (m["title"] as? String == media?.title ? media?.art : nil),
                                  playing: m["playing"] as? Bool ?? false,
                                  position: m["position"] as? Double ?? 0, duration: m["duration"] as? Double ?? 0,
                                  sampled: Date(timeIntervalSince1970: (m["time"] as? Double ?? Date().timeIntervalSince1970 * 1000) / 1000))
                }
            } else {
                withAnimation(.m3) { media = nil }
            }
        case "mac_cmd":
            MacState.shared.handle(m)
        case "fs_list_result", "fs_thumb_result", "fs_result":
            PhoneFiles.shared.handle(m)
        case "camera_result":
            ContinuityCamera.shared.handleResult(m)
        case "agent_approval_reply":
            AgentApprovals.shared.handleReply(m)
        case "tp_move", "tp_button", "tp_click", "tp_scroll", "tp_gesture", "tp_key", "tp_text":
            Trackpad.handle(m)
        case "handoff":
            Handoff.shared.phonePage(m)
        case "handoff_private":
            Handoff.shared.phonePrivate(m)
        case "debug":
            log("phone: \(m["text"] as? String ?? "")")
        case "bt_paired":
            if isPrimary, let n = m["name"] as? String { HandsFree.shared.phonePaired(name: n) }
        case "phone_ctl_reply":
            let result = m["result"] as? String ?? ""
            if (m["action"] as? String ?? "").hasPrefix("mirror") { helperMirrorReply(result) }
            if result == "unavailable" {
                onInfo?("Needs Wireless debugging once", "Turn it on on your phone after a restart; Tandem keeps working without it after that.", nil, nil)
            } else if result.hasPrefix("error") {
                log("phone_ctl \(m["action"] as? String ?? ""): \(result.prefix(60))")
            }
        case "security_code":
            guard let code = m["code"] as? String, !code.isEmpty else { return }
            CodeMoment.shared.show(code: code, pkg: m["pkg"] as? String ?? "", app: m["app"] as? String ?? "Phone",
                                   title: m["title"] as? String ?? "", key: m["key"] as? String ?? "")
        case "hotspot_reply":
            MacState.shared.hotspotReply(action: m["action"] as? String ?? "", result: m["result"] as? String ?? "")
        case "hotspot_wanted":
            // Turned on from the phone's card: join as soon as it's up.
            MacState.shared.useHotspot(prompt: false)
        case "contacts":
            contacts = (m["list"] as? [[String: Any]] ?? []).compactMap { c in
                guard let name = c["name"] as? String else { return nil }
                let nums = (c["numbers"] as? [[String: Any]] ?? []).compactMap { n -> (String, String)? in
                    guard let num = n["number"] as? String else { return nil }
                    return (num, n["label"] as? String ?? "")
                }
                return nums.isEmpty ? nil : Contact(name: name, numbers: nums, starred: c["starred"] as? Bool ?? false,
                                                    waVoice: (c["waVoice"] as? NSNumber)?.int64Value, waVideo: (c["waVideo"] as? NSNumber)?.int64Value)
            }
            log("contacts: \(contacts.count), on WhatsApp: \(contacts.filter(\.onWhatsApp).count)")
        case "recents":
            recents = (m["list"] as? [[String: Any]] ?? []).compactMap { r in
                guard let number = r["number"] as? String, let at = r["at"] as? Double else { return nil }
                return RecentCall(number: number, name: r["name"] as? String, type: r["type"] as? String ?? "in",
                                  at: Date(timeIntervalSince1970: at / 1000), duration: r["duration"] as? Double ?? 0,
                                  app: r["app"] as? String, video: r["video"] as? Bool ?? false)
            }
            log("recents: \(recents.count), WhatsApp: \(recents.filter(\.whatsapp).count)")
        case "call":
            let state = m["state"] as? String ?? "idle"
            log("call: \(state)\((m["app"] as? String).map { " (\($0))" } ?? "")")
            let was = call
            if state == "idle" {
                call = nil
                CallMoment.shared.ended(self)
                if isPrimary { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { HandsFree.shared.release() } }
            } else {
                let since = (m["since"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
                call = CallInfo(state: state, number: m["number"] as? String, name: m["name"] as? String, since: since,
                                app: m["app"] as? String, video: m["video"] as? Bool ?? false)
                if was?.state != state { CallMoment.shared.update(self) }
            }
        case "presence":
            Handoff.shared.phonePresence(m["active"] as? Bool ?? false)
        case "ping":
            send(["t": "pong"])
        default:
            break
        }
    }

    private func image(_ b64: Any?) -> NSImage? {
        guard let s = b64 as? String, let d = Data(base64Encoded: s) else { return nil }
        return NSImage(data: d)
    }

    // MARK: actions

    func act(_ n: Notif, _ index: Int, reply: String? = nil) {
        var m: [String: Any] = ["t": "notif_action", "key": n.id, "index": index]
        if let reply { m["reply"] = reply }
        send(m)
        if index < 0, adbSerial != nil { startMirror() }
    }

    func dismiss(_ n: Notif) {
        withAnimation(.m3) { notifications.removeAll { $0.id == n.id } }
        send(["t": "notif_dismiss", "key": n.id])
    }

    func clearAll() {
        for n in notifications { send(["t": "notif_dismiss", "key": n.id]) }
        withAnimation(.m3) { notifications.removeAll() }
    }

    func toggleRing() {
        ringing.toggle()
        send(["t": "ring", "on": ringing])
        if ringing {
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in self?.ringing = false }
        }
    }

    func mediaCommand(_ cmd: String, position: Double? = nil) {
        var m: [String: Any] = ["t": "media_cmd", "cmd": cmd]
        if let position { m["position"] = Int64(position) }
        send(m)
        if cmd == "toggle", var md = media {
            md.position = md.now
            md.sampled = Date()
            md.playing.toggle()
            media = md
        }
    }

    func setVolume(_ v: Int) {
        state.volume = v
        send(["t": "set_volume", "value": v])
    }

    func setRinger(_ mode: String) {
        state.ringer = mode
        send(["t": "set_ringer", "mode": mode])
    }

    func setDnd(_ on: Bool) {
        state.dnd = on
        send(["t": "set_dnd", "on": on])
    }

    func setTorch(_ on: Bool) {
        state.torch = on
        send(["t": "set_torch", "on": on])
    }

    func openOnPhone(_ url: String) {
        send(["t": "open_url", "url": url])
    }

    func startMirror() {
        log("mirror requested (adb \(adbSerial ?? "none"))")
        if let serial = adbSerial {
            MirrorController.open(serial: serial, title: name)
        } else if MirrorController.focus() {
            return
        } else if connected, !viaBluetooth, linkHost != nil {
            // No adb (e.g. this Mac is on the phone's hotspot): the phone's helper starts it.
            let o = MirrorController.settings()
            mirrorAskedAt = Date()
            send(["t": "phone_ctl", "action": "mirror \(scrcpyVersion) \(o.codec) \(o.fps) \(o.maxSize) \(o.audio ? 1 : 0)"])
        } else if connected {
            onInfo?("Mirroring needs Wi-Fi", "Put this Mac and your phone on the same Wi-Fi, or use its hotspot.", nil, nil)
        } else {
            onInfo?("Mirroring needs Wireless debugging for now",
                    "Turn it on once on your phone. Tandem keeps it on after that.", nil, nil)
        }
    }

    /// When this Mac asked the phone's helper to start mirroring (its answer opens the window).
    private var mirrorAskedAt: Date?

    private func helperMirrorReply(_ result: String) {
        guard let asked = mirrorAskedAt, Date().timeIntervalSince(asked) < 15 else { return }
        mirrorAskedAt = nil
        let parts = result.split(separator: " ").map(String.init)
        guard parts.count == 3, parts[0] == "mirror", let port = UInt16(parts[1]), parts[2].count == 64,
              let key = Data(hexString: parts[2]), let host = linkHost else {
            if result != "unavailable" {
                if !result.hasPrefix("error") { log("mirror via helper: bad reply") } // errors are logged below
                onInfo?("Couldn't start mirroring", result == "error noserver"
                    ? "Turn on Wireless debugging on your phone once, so Tandem can set mirroring up."
                    : "Try again in a moment.", nil, nil)
            }
            return
        }
        log("mirror via helper: \(host):\(port)")
        MirrorController.open(helper: HelperMirror(host: host, port: port, key: key), title: name)
    }

    // MARK: clipboard

    private static let maxClipImageBytes = 1_800_000
    private static let maxBleClipImageBytes = 400_000

    private func watchPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != pasteboardCount else { return }
        pasteboardCount = pb.changeCount
        let types = pb.types ?? []
        if types.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            || types.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        {
            return
        }
        if let text = pb.string(forType: .string), !text.isEmpty {
            guard text != lastClip else { return }
            lastClip = text
            log("clipboard → phone (\(text.count) chars)")
            if connected {
                send(["t": "clipboard", "text": text])
            } else {
                AdbBridge.shared.setClipboard(text)
            }
            addClip(Clip(text: text, fromPhone: false))
            return
        }
        // Rich clipboard: image copied directly (e.g. screenshot or Copy Image), not a Finder file icon.
        guard connected, !types.contains(.fileURL) else { return }
        let rawPng = pb.data(forType: .png)
        let rawTiff = rawPng == nil ? pb.data(forType: .tiff) : nil
        guard let raw = rawPng ?? rawTiff, !raw.isEmpty else { return }
        let isPng = rawPng != nil
        let limit = viaBluetooth ? Self.maxBleClipImageBytes : Self.maxClipImageBytes
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let (encoded, mime, img) = Self.prepareClipImage(raw: raw, isPng: isPng, maxBytes: limit) else { return }
            let hash = Self.sha256Hex(encoded)
            DispatchQueue.main.async {
                guard let self, hash != self.lastClipImageHash else { return }
                self.lastClipImageHash = hash
                log("clipboard image → phone (\(encoded.count) bytes, \(mime))")
                self.send(["t": "clipboard_image", "data": encoded.base64EncodedString(), "mime": mime, "hash": hash])
                self.addClip(Clip(image: img, data: encoded, hash: hash, fromPhone: false))
            }
        }
    }

    /// Encodes a copied image to PNG (when small enough) or JPEG within [maxBytes].
    private static func prepareClipImage(raw: Data, isPng: Bool, maxBytes: Int) -> (Data, String, NSImage)? {
        guard let img = NSImage(data: raw) else { return nil }
        if isPng, raw.count <= maxBytes { return (raw, "image/png", img) }
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        if maxBytes > maxBleClipImageBytes, let png = rep.representation(using: .png, properties: [:]), png.count <= maxBytes {
            return (png, "image/png", img)
        }
        let maxSide: CGFloat = maxBytes <= maxBleClipImageBytes ? 1024 : 2048
        let targetRep: NSBitmapImageRep
        let w = CGFloat(rep.pixelsWide), h = CGFloat(rep.pixelsHigh)
        if max(w, h) > maxSide, let cg = rep.cgImage {
            let scale = maxSide / max(w, h)
            let nw = max(1, Int((w * scale).rounded())), nh = max(1, Int((h * scale).rounded()))
            let resized = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: nw, pixelsHigh: nh, bitsPerSample: 8,
                                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            if let resized {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: resized)
                NSGraphicsContext.current?.imageInterpolation = .high
                NSImage(cgImage: cg, size: NSSize(width: nw, height: nh)).draw(in: NSRect(x: 0, y: 0, width: nw, height: nh))
                NSGraphicsContext.restoreGraphicsState()
                targetRep = resized
            } else {
                targetRep = rep
            }
        } else {
            targetRep = rep
        }
        for q in [0.88, 0.75, 0.6] {
            if let jpg = targetRep.representation(using: .jpeg, properties: [.compressionFactor: q]), jpg.count <= maxBytes {
                return (jpg, "image/jpeg", img)
            }
        }
        return nil
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Puts an image on this Mac's clipboard without echoing it back to the phone.
    func putImageOnPasteboard(_ img: NSImage, data: Data? = nil, hash: String? = nil) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let png = data ?? img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        if let png {
            pb.setData(png, forType: .png)
        }
        if let tiff = img.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
        pasteboardCount = pb.changeCount
        if let h = hash ?? png.map({ Self.sha256Hex($0) }) { lastClipImageHash = h }
    }

    /// Re-copies an entry from Clipboard history onto the Mac pasteboard.
    func copyClip(_ c: Clip) {
        if let img = c.image {
            putImageOnPasteboard(img, data: c.imageData, hash: c.imageHash)
        } else {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(c.text, forType: .string)
            pasteboardCount = pb.changeCount
            lastClip = c.text
        }
    }

    /// Puts [text] on this Mac's clipboard without sending it to the phone or keeping it in
    /// Tandem's clipboard history, marked so clipboard managers skip it; cleared after
    /// [clearAfter] seconds if it's still there. For security codes.
    func copyQuietly(_ text: String, clearAfter: TimeInterval) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
        pasteboardCount = pb.changeCount
        lastClip = text
        let count = pb.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + clearAfter) {
            if NSPasteboard.general.changeCount == count {
                NSPasteboard.general.clearContents()
                self.pasteboardCount = NSPasteboard.general.changeCount
            }
        }
    }

    /// From the phone (link or ADB). Links shared from the phone open in the browser.
    func receiveClipboard(_ text: String, announce: Bool = false) {
        guard !text.isEmpty, text != lastClip else { return }
        if announce, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.hasPrefix("http") == true {
            NSWorkspace.shared.open(url)
            return
        }
        lastClip = text
        log("clipboard ← phone (\(text.count) chars)")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        pasteboardCount = NSPasteboard.general.changeCount
        addClip(Clip(text: text, fromPhone: true))
        if announce { onInfo?("Copied from your phone", String(text.prefix(120)), nil, nil) }
    }

    /// Image copied on the phone: place on the Mac clipboard without echoing back.
    func receiveClipboardImage(_ raw: Data, mime: String, hash: String?) {
        let digest = (hash?.isEmpty == false ? hash : nil) ?? Self.sha256Hex(raw)
        guard digest != lastClipImageHash, let img = NSImage(data: raw) else { return }
        lastClipImageHash = digest
        log("clipboard image ← phone (\(raw.count) bytes, \(mime))")
        putImageOnPasteboard(img, data: mime == "image/png" ? raw : nil, hash: digest)
        addClip(Clip(image: img, data: raw, hash: digest, fromPhone: true))
    }

    private func addClip(_ c: Clip) {
        if let h = c.imageHash {
            clips.removeAll { $0.imageHash == h }
        } else {
            clips.removeAll { $0.imageHash == nil && $0.text == c.text }
        }
        clips.insert(c, at: 0)
        if clips.count > 20 { clips.removeLast(clips.count - 20) }
    }

    // MARK: files

    func chooseAndSendFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.title = "Send to \(name)"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { sendFiles(panel.urls) }
    }

    func sendFiles(_ urls: [URL], into dir: String? = nil) {
        guard let link else {
            log("send: no link (\(urls.count) file(s) dropped)")
            onInfo?("Your phone isn't connected", "Files will send once it's back.", nil, nil)
            return
        }
        let sizes = urls.map { Int64((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        if !urls.isEmpty {
            TransferFX.shared.begin(toPhone: true, title: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files",
                                    bytes: sizes.reduce(0, +))
        }
        var remaining = urls.count
        for url in urls {
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                  let fh = try? FileHandle(forReadingFrom: url) else { log("send: can't read \(url.path)"); continue }
            let id = UInt32.random(in: 1 ... 0x7FFF_FFFF) // fits the phone's signed Int
            transfers.insert(Transfer(id: id, name: url.lastPathComponent, toPhone: true, state: .running, progress: 0, url: url), at: 0)
            outgoing.insert(id)
            log("file → \(url.lastPathComponent) (\(size) bytes)")
            var start: [String: Any] = ["t": "file_start", "id": Int(id), "name": url.lastPathComponent, "size": size, "mime": mime(url)]
            if let dir { start["dir"] = dir }
            link.send(start)
            // Pipelined: up to 8 one-megabyte pieces in flight at once, read ahead on this
            // file's own queue, so the connection never waits for the disk (or vice versa).
            // Memory stays bounded at ~8 MB per file.
            let q = DispatchQueue(label: "tandem.send.\(id)")
            // Pieces spread over the phone's lanes when it has them (uploads into a folder stay on the link).
            let paths: [LinkConnection] = dir == nil ? self.lanes : []
            let window = max(8, paths.count * 4)
            var turn = 0
            var inFlight = 0
            var sent: Int64 = 0
            var eof = false
            var finished = false
            var lastUI = Date.distantPast
            let began = Date()
            // A transfer is something the user is waiting on: no App Nap throttling while it runs.
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Sending files to the phone")
            SendStats.reset()
            func pump() {
                if self.isCancelled(id) {
                    try? fh.close()
                    return
                }
                while inFlight < window, !eof {
                    let data = fh.readData(ofLength: 1 << 20)
                    if data.isEmpty {
                        eof = true
                        break
                    }
                    inFlight += 1
                    sent += Int64(data.count)
                    let n = Int64(data.count)
                    let done: () -> Void = {
                        q.async {
                            inFlight -= 1
                            // Progress on screen ~10 times a second, not per piece.
                            let total = sent
                            if Date().timeIntervalSince(lastUI) > 0.1 || (eof && inFlight == 0) {
                                lastUI = Date()
                                DispatchQueue.main.async {
                                    self.updateTransfer(id) { $0.progress = Double(total) / Double(max(size, 1)) }
                                }
                            }
                            DispatchQueue.main.async { TransferFX.shared.progress(n) }
                            pump()
                        }
                    }
                    if paths.isEmpty {
                        link.sendChunk(id, data, completion: done)
                    } else {
                        paths[turn % paths.count].sendChunkAt(id, offset: UInt64(sent) - UInt64(data.count), data, completion: done)
                        turn += 1
                    }
                }
                if eof, inFlight == 0, !finished {
                    finished = true
                    ProcessInfo.processInfo.endActivity(activity)
                    log("send: \(url.lastPathComponent) \(sent / 1_000_000) MB in \(Int(Date().timeIntervalSince(began) * 1000)) ms over \(max(paths.count, 1)) path(s); " + SendStats.summary())
                    try? fh.close()
                    link.send(["t": "file_end", "id": Int(id)])
                    DispatchQueue.main.async {
                        self.outgoing.remove(id)
                        self.updateTransfer(id) { $0.state = .done; $0.progress = 1 }
                        remaining -= 1
                        if remaining == 0 { TransferFX.shared.finish(ok: true) }
                    }
                }
            }
            q.async { pump() }
        }
    }

    /// Stop an outgoing transfer (asked by the phone, or by `cancelTransfers`).
    private func stopSend(_ id: UInt32) {
        guard outgoing.remove(id) != nil else { return }
        cancelLock.lock()
        cancelled.insert(id)
        cancelLock.unlock()
        updateTransfer(id) { $0.state = .failed }
        log("file → cancelled \(id)")
        if outgoing.isEmpty { TransferFX.shared.finish(ok: false, cancelled: true) }
    }

    /// Cancel everything in flight, both directions.
    func cancelTransfers() {
        for id in outgoing {
            send(["t": "file_cancel", "id": Int(id)])
            stopSend(id)
        }
        for id in Array(incoming.keys) {
            send(["t": "file_cancel", "id": Int(id)])
            finishIncoming(id, ok: false)
        }
    }

    private func mime(_ url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    private func startIncoming(_ m: [String: Any]) {
        guard let id = (m["id"] as? Int).map({ UInt32(truncatingIfNeeded: $0) }), let name = m["name"] as? String else { return }
        if let req = m["req"] as? Int, let dest = ContinuityCamera.shared.destination(for: req, name: name) {
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            guard let fh = try? FileHandle(forWritingTo: dest) else { return }
            let size = (m["size"] as? Int64) ?? Int64(m["size"] as? Int ?? 0)
            incoming[id] = (fh, dest, size, 0)
            cameraTransfers[id] = req
            DispatchQueue.main.async { self.flushEarly(id) }
            return
        }
        if let req = m["req"] as? Int, let dest = PhoneFiles.shared.destination(for: req) {
            try? FileManager.default.removeItem(at: dest)
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            guard let fh = try? FileHandle(forWritingTo: dest) else { return }
            let size = (m["size"] as? Int64) ?? Int64(m["size"] as? Int ?? 0)
            incoming[id] = (fh, dest, size, 0)
            DispatchQueue.main.async { self.flushEarly(id) }
            browsed[id] = req
            return
        }
        // A screenshot this Mac asked for (through the phone's helper): to the Desktop, like
        // the adb one, without the transfer animation.
        if name.hasPrefix("Phone Screenshot "), let asked = screenshotAskedAt, Date().timeIntervalSince(asked) < 30 {
            screenshotAskedAt = nil
            let desk = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
            let url = unique(desk.appendingPathComponent((name as NSString).lastPathComponent))
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let fh = try? FileHandle(forWritingTo: url) else { return }
            let size = (m["size"] as? Int64) ?? Int64(m["size"] as? Int ?? 0)
            incoming[id] = (fh, url, size, 0)
            screenshots.insert(id)
            DispatchQueue.main.async { self.flushEarly(id) }
            return
        }
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let url = unique(dir.appendingPathComponent((name as NSString).lastPathComponent))
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let fh = try? FileHandle(forWritingTo: url) else { return }
        let size = (m["size"] as? Int64) ?? Int64(m["size"] as? Int ?? 0)
        incoming[id] = (fh, url, size, 0)
        DispatchQueue.main.async { self.flushEarly(id) }
        TransferFX.shared.begin(toPhone: false, title: url.lastPathComponent, bytes: size)
        transfers.insert(Transfer(id: id, name: url.lastPathComponent, toPhone: false, state: .running, progress: 0, url: url), at: 0)
    }

    /// Screenshots asked of the phone's helper (no adb): saved to the Desktop.
    var screenshotAskedAt: Date?
    private var screenshots: Set<UInt32> = []

    /// Lock or screenshot through the phone's helper, for when adb can't reach the phone.
    func phoneCtl(_ action: String) {
        guard connected else { return }
        if action == "screenshot" { screenshotAskedAt = Date() }
        send(["t": "phone_ctl", "action": action])
    }

    /// Disk writes for received files, off the main thread (in arrival order).
    private let diskQueue = DispatchQueue(label: "tandem.disk")
    private var lastProgressUI: [UInt32: Date] = [:]

    /// Pieces that beat their file's start message (a faster lane), held briefly.
    private var early: [UInt32: [(UInt64, Data)]] = [:]
    /// Files whose end message came while lanes were still delivering.
    private var ended: Set<UInt32> = []
    private var appendAt: [UInt32: UInt64] = [:]

    private func flushEarly(_ id: UInt32) {
        guard let held = early.removeValue(forKey: id) else { return }
        for (at, data) in held { receiveChunk(id, data, at: at) }
    }

    private func receiveChunk(_ id: UInt32, _ data: Data, at: UInt64? = nil) {
        guard var t = incoming[id] else {
            if let at, (early[id]?.count ?? 0) < 64 { early[id, default: []].append((at, data)) }
            return
        }
        let fh = t.0
        let pos = at ?? appendAt[id, default: 0]
        if at == nil { appendAt[id] = pos + UInt64(data.count) }
        diskQueue.async {
            try? fh.seek(toOffset: pos)
            fh.write(data)
        }
        t.3 += Int64(data.count)
        incoming[id] = t
        if ended.contains(id), t.3 >= t.2 {
            finishIncoming(id, ok: true)
            return
        }
        TransferFX.shared.progress(Int64(data.count))
        // The screen updates ~10 times a second, not for every piece.
        guard Date().timeIntervalSince(lastProgressUI[id] ?? .distantPast) > 0.1 else { return }
        lastProgressUI[id] = Date()
        if let req = browsed[id] {
            PhoneFiles.shared.progress(req, done: t.3, total: t.2)
            return
        }
        let p = Double(t.3) / Double(max(t.2, 1))
        updateTransfer(id) { $0.progress = p }
    }

    private func finishIncoming(_ id: UInt32, ok: Bool) {
        guard let t = incoming.removeValue(forKey: id) else { return }
        lastProgressUI[id] = nil
        ended.remove(id)
        appendAt[id] = nil
        early[id] = nil
        // Every queued write lands before the file is closed and handed on.
        diskQueue.sync { try? t.0.close() }
        if let req = cameraTransfers.removeValue(forKey: id) {
            ContinuityCamera.shared.finished(req: req, url: t.1, ok: ok, phone: self)
            return
        }
        if screenshots.remove(id) != nil {
            if !ok { try? FileManager.default.removeItem(at: t.1); return }
            let url = t.1
            NSSound(named: "Grab")?.play()
            HeadsUp.shared.info("Phone screenshot saved", url.lastPathComponent, action: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            return
        }
        if let req = browsed.removeValue(forKey: id) {
            if !ok { try? FileManager.default.removeItem(at: t.1) }
            PhoneFiles.shared.fetched(req, url: t.1, ok: ok)
            return
        }
        log("file ← \(t.1.lastPathComponent) \(ok ? "saved" : "cancelled") (\(t.3) bytes)")
        if incoming.keys.allSatisfy({ browsed[$0] != nil }) { TransferFX.shared.finish(ok: ok, file: t.1, cancelled: !ok) }
        if ok {
            updateTransfer(id) { $0.state = .done; $0.progress = 1 }
        } else {
            try? FileManager.default.removeItem(at: t.1)
            updateTransfer(id) { $0.state = .failed }
        }
    }

    private func updateTransfer(_ id: UInt32, _ change: (inout Transfer) -> Void) {
        if let i = transfers.firstIndex(where: { $0.id == id }) { change(&transfers[i]) }
    }

    private func unique(_ url: URL) -> URL {
        var u = url
        var n = 1
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: u.path) {
            u = url.deletingLastPathComponent().appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return u
    }
}

import UniformTypeIdentifiers
