import CryptoKit
import Foundation
import Network

/// Tandem Link v1, Mac side (spec: PLAN.md). The Mac listens and advertises
/// `_tandem._tcp`; paired devices connect, and everything after a 40-byte handshake is
/// ChaCha20-Poly1305 frames keyed from that device's pairing PSK.
///
/// Several devices can be paired (a phone, a tablet…), each with its own key. The QR code
/// always offers a fresh "pending" key; the device that connects with it becomes paired.
final class Pairing {
    static let shared = Pairing()

    struct Device: Codable, Equatable {
        var id: String
        var key: Data
        var name: String
        var kind: String // "phone" or "tablet"
    }

    private(set) var macId: String
    private(set) var devices: [Device]
    /// Offered in the pairing QR code for the next device.
    private(set) var pendingKey: Data

    var paired: Bool { !devices.isEmpty }
    /// The first device paired: the one the menu bar panel is about.
    var primaryId: String? { devices.first?.id }
    /// The primary device's key (or the pending one before anything is paired).
    var key: Data { devices.first?.key ?? pendingKey }

    func device(_ id: String) -> Device? { devices.first { $0.id == id } }

    /// Keys a new connection may use: every paired device's, then the pending one (id nil).
    var candidates: [(id: String?, key: Data)] { devices.map { ($0.id, $0.key) } + [(nil, pendingKey)] }

    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tandem")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pairing.json")
    }()

    private static func newKey() -> Data { Data((0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) }) }
    private static func newId() -> String { String(format: "%08x", UInt32.random(in: 0 ... .max)) }

    private init() {
        let obj = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        macId = obj?["id"] as? String ?? Self.newId()
        if let list = obj?["devices"] as? [[String: Any]] {
            devices = list.compactMap { d in
                guard let id = d["id"] as? String, let k = (d["key"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return nil }
                return Device(id: id, key: k, name: d["name"] as? String ?? "Device", kind: d["kind"] as? String ?? "phone")
            }
            pendingKey = (obj?["pending"] as? String).flatMap { Data(base64Encoded: $0) } ?? Self.newKey()
        } else if let k = (obj?["key"] as? String).flatMap({ Data(base64Encoded: $0) }) {
            // Version 1: one phone. Keep its key; a paired phone becomes the first device.
            if obj?["paired"] as? Bool ?? false {
                devices = [Device(id: "primary", key: k, name: "Your phone", kind: "phone")]
                pendingKey = Self.newKey()
            } else {
                devices = []
                pendingKey = k
            }
        } else {
            devices = []
            pendingKey = Self.newKey()
        }
        save()
    }

    /// The pending key was used: that device is now paired, and a new pending key is made.
    func adoptPending() -> String {
        let d = Device(id: Self.newId(), key: pendingKey, name: "New device", kind: "phone")
        devices.append(d)
        pendingKey = Self.newKey()
        save()
        return d.id
    }

    func update(_ id: String, name: String, kind: String) {
        guard let i = devices.firstIndex(where: { $0.id == id }), devices[i].name != name || devices[i].kind != kind else { return }
        devices[i].name = name
        devices[i].kind = kind
        save()
    }

    /// Unpair a device: its key stops working.
    func forget(_ id: String) {
        devices.removeAll { $0.id == id }
        save()
    }

    private func save() {
        let obj: [String: Any] = [
            "id": macId,
            "pending": pendingKey.base64EncodedString(),
            "devices": devices.map { ["id": $0.id, "key": $0.key.base64EncodedString(), "name": $0.name, "kind": $0.kind] },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// The QR code a new device scans: always the pending key.
    var qrText: String {
        let k = pendingKey.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let name = (Host.current().localizedName ?? "Mac").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "Mac"
        return "tandem://pair?id=\(macId)&k=\(k)&h=\(LAN.ipv4 ?? "")&p=\(LinkServer.port)&n=\(name)"
    }
}

enum LAN {
    /// Whether an IPv4 address is on one of this Mac's local subnets.
    static func sameSubnet(_ ip: String) -> Bool {
        var target = in_addr()
        guard inet_pton(AF_INET, ip, &target) == 1 else { return false }
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return false }
        defer { freeifaddrs(addrs) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET), let mask = ifa.ifa_netmask else { continue }
            let a = ifa.ifa_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let m = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            if a != 0, m != 0, a & m == target.s_addr & m, a != UInt32(0x0100007f) { return true }
        }
        return false
    }

    /// The Mac's IPv4 address on Wi-Fi/Ethernet.
    static var ipv4: String? {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
        defer { freeifaddrs(addrs) }
        var best: String?
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(ifa.ifa_addr, socklen_t(ifa.ifa_addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if name == "en0" { return ip }
            best = best ?? ip
        }
        return best
    }
}

/// A reliable byte stream the link runs over: TCP on Wi-Fi, or an L2CAP channel over Bluetooth.
protocol LinkTransport: AnyObject {
    var remoteHost: String? { get }
    var bluetooth: Bool { get }
    func start(onClose: @escaping () -> Void)
    /// Calls back on the link's queue with exactly n bytes, or nil when the stream ends.
    func receive(_ n: Int, _ done: @escaping (Data?) -> Void)
    func send(_ data: Data, completion: @escaping () -> Void)
    func cancel()
}

final class TCPTransport: LinkTransport {
    private let conn: NWConnection
    private let queue: DispatchQueue
    init(_ conn: NWConnection, queue: DispatchQueue) {
        self.conn = conn
        self.queue = queue
    }

    var bluetooth: Bool { false }
    var remoteHost: String? {
        if case let .hostPort(host, _) = conn.endpoint {
            switch host {
            case let .ipv4(a): return "\(a)"
            case let .ipv6(a): return "\(a)".hasPrefix("::ffff:") ? String("\(a)".dropFirst(7)) : nil
            case let .name(n, _): return n
            @unknown default: return nil
            }
        }
        return nil
    }

    func start(onClose: @escaping () -> Void) {
        conn.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: onClose()
            default: break
            }
        }
        conn.start(queue: queue)
    }

    func receive(_ n: Int, _ done: @escaping (Data?) -> Void) {
        conn.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, error in
            done(error == nil && data?.count == n ? data : nil)
        }
    }

    func send(_ data: Data, completion: @escaping () -> Void) {
        conn.send(content: data, completion: .contentProcessed { _ in completion() })
    }

    func cancel() { conn.cancel() }
}

/// One accepted, authenticated phone connection.
final class LinkConnection {
    private let conn: LinkTransport
    private let queue: DispatchQueue
    private var sendKey: SymmetricKey?
    private var recvKey: SymmetricKey?
    /// Which paired device this is (nil until the first frame decrypts; nil after too if it
    /// used the pending key, until the hub adopts it).
    var deviceId: String?
    /// Keys this connection may use; set before start(). Defaults to every paired key + pending.
    var candidates: [(id: String?, key: Data)] = []
    private var keyPairs: [(id: String?, recv: SymmetricKey, send: SymmetricKey)] = []
    /// Called on the link queue once the first frame decrypts, before it's delivered.
    var onAuthenticated: ((String?) -> Void)?
    private var sendCounter: UInt64 = 0
    private var recvCounter: UInt64 = 0
    var onMessage: (([String: Any]) -> Void)?
    var onChunk: ((UInt32, Data) -> Void)?
    /** A positioned file piece (from a lane): id, offset, bytes. */
    var onChunkAt: ((UInt32, UInt64, Data) -> Void)?
    var onClose: (() -> Void)?
    var onAuthFailed: (() -> Void)?
    private var closed = false

    /// The phone's address, to call it directly next time (nil over Bluetooth).
    var remoteHost: String? { conn.remoteHost }
    var bluetooth: Bool { conn.bluetooth }

    convenience init(_ conn: NWConnection, queue: DispatchQueue) {
        self.init(transport: TCPTransport(conn, queue: queue), queue: queue)
    }

    init(transport: LinkTransport, queue: DispatchQueue) {
        self.conn = transport
        self.queue = queue
    }

    func start() {
        if candidates.isEmpty { candidates = Pairing.shared.candidates }
        conn.start { [weak self] in self?.close() }
        receive(20) { hello in
            guard hello.prefix(4) == Data("TDM1".utf8) else { return self.close() }
            let nonceP = hello.subdata(in: 4 ..< 20)
            let nonceM = Data((0 ..< 16).map { _ in UInt8.random(in: 0 ... 255) })
            let salt = nonceP + nonceM
            self.keyPairs = self.candidates.map { c in
                let psk = SymmetricKey(data: c.key)
                return (c.id,
                        HKDF<SHA256>.deriveKey(inputKeyMaterial: psk, salt: salt, info: Data("tandem p2m".utf8), outputByteCount: 32),
                        HKDF<SHA256>.deriveKey(inputKeyMaterial: psk, salt: salt, info: Data("tandem m2p".utf8), outputByteCount: 32))
            }
            self.conn.send(Data("TDM1".utf8) + nonceM) {}
            self.readFrame()
        }
    }

    private func receive(_ n: Int, _ done: @escaping (Data) -> Void) {
        // Captures self strongly on purpose: the pending read is what keeps this connection
        // alive. The cycle ends when the connection closes and Network drops the handler.
        conn.receive(n) { data in
            guard let data else { return self.close() }
            done(data)
        }
    }

    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    private func readFrame() {
        receive(4) { lenData in
            let n = Int(lenData.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
            guard n >= 16, n <= 4 << 20 else { return self.close() }
            self.receive(n) { frame in
                let box = try? ChaChaPoly.SealedBox(nonce: Self.nonce(self.recvCounter), ciphertext: frame.dropLast(16), tag: frame.suffix(16))
                var plain: Data?
                if let box {
                    if let key = self.recvKey {
                        plain = try? ChaChaPoly.open(box, using: key)
                    } else {
                        // First frame: whichever paired device's key opens it is who this is.
                        for k in self.keyPairs {
                            if let p = try? ChaChaPoly.open(box, using: k.recv) {
                                plain = p
                                self.recvKey = k.recv
                                self.sendKey = k.send
                                self.deviceId = k.id
                                self.keyPairs = []
                                self.onAuthenticated?(k.id)
                                break
                            }
                        }
                    }
                }
                guard let plain else {
                    // The very first frame not decrypting means the phone holds another key.
                    if self.recvCounter == 0 { self.onAuthFailed?() }
                    return self.close()
                }
                self.recvCounter += 1
                if plain.first == 0x02, plain.count >= 13 {
                    let id = plain.subdata(in: 1 ..< 5).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
                    let at = plain.subdata(in: 5 ..< 13).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
                    self.onChunkAt?(id, at, plain.subdata(in: 13 ..< plain.count))
                } else if plain.first == 0x01, plain.count >= 5 {
                    let id = plain.subdata(in: 1 ..< 5).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
                    self.onChunk?(id, plain.subdata(in: 5 ..< plain.count))
                } else if let obj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] {
                    self.onMessage?(obj)
                }
                self.readFrame()
            }
        }
    }

    func send(_ msg: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: msg) else { return }
        sendPlain(data)
    }

    func sendChunk(_ id: UInt32, _ bytes: Data, completion: (() -> Void)? = nil) {
        var plain = Data([0x01])
        withUnsafeBytes(of: id.bigEndian) { plain.append(contentsOf: $0) }
        plain.append(bytes)
        sendPlain(plain, completion: completion)
    }

    /// A file piece with its position, for pieces spread over lanes.
    func sendChunkAt(_ id: UInt32, offset: UInt64, _ bytes: Data, completion: (() -> Void)? = nil) {
        var plain = Data([0x02])
        withUnsafeBytes(of: id.bigEndian) { plain.append(contentsOf: $0) }
        withUnsafeBytes(of: offset.bigEndian) { plain.append(contentsOf: $0) }
        plain.append(bytes)
        sendPlain(plain, completion: completion)
    }

    private func sendPlain(_ plain: Data, completion: (() -> Void)? = nil) {
        let queued = DispatchTime.now().uptimeNanoseconds
        queue.async {
            let t0 = DispatchTime.now().uptimeNanoseconds
            SendStats.queueWait += t0 - queued
            guard let key = self.sendKey, !self.closed,
                  let box = try? ChaChaPoly.seal(plain, using: key, nonce: Self.nonce(self.sendCounter)) else { return }
            SendStats.seal += DispatchTime.now().uptimeNanoseconds - t0
            self.sendCounter += 1
            let body = box.ciphertext + box.tag
            var frame = Data()
            withUnsafeBytes(of: UInt32(body.count).bigEndian) { frame.append(contentsOf: $0) }
            frame.append(body)
            let t1 = DispatchTime.now().uptimeNanoseconds
            self.conn.send(frame) {
                SendStats.inStack += DispatchTime.now().uptimeNanoseconds - t1
                completion?()
            }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        conn.cancel()
        onClose?()
    }
}

/// Listens on 47801 and advertises `_tandem._tcp`. One phone at a time: a new
/// authenticated connection replaces the old one.
final class LinkServer {
    static let port: UInt16 = 47801
    private let queue = DispatchQueue(label: "tandem.link")
    private var listener: NWListener?
    var onConnection: ((LinkConnection) -> Void)?

    func start() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!) else { return }
        let name = "Tandem on \(Host.current().localizedName ?? "Mac")"
        l.service = NWListener.Service(name: name, type: "_tandem._tcp", txtRecord: NWTXTRecord(["id": Pairing.shared.macId]))
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            // Its own queue per connection: lanes must not wait in line behind each other.
            let link = LinkConnection(c, queue: DispatchQueue(label: "tandem.link.conn", qos: .userInitiated))
            DispatchQueue.main.async { self.onConnection?(link) }
        }
        l.stateUpdateHandler = { state in
            if case .failed = state {
                // Port busy (e.g. an old copy still running): retry shortly.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.start() }
            }
        }
        l.start(queue: queue)
        listener = l
    }
}

/// Serves the phone APK on the LAN so a new phone can install Tandem by scanning a code.
final class ApkServer {
    static let port: UInt16 = 47802
    private var listener: NWListener?

    var url: String? { LAN.ipv4.map { "http://\($0):\(Self.port)/tandem.apk" } }

    func start() {
        guard let apk = Bundle.main.url(forResource: "tandem", withExtension: "apk"),
              let l = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.port)!) else { return }
        l.newConnectionHandler = { c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let req = String(decoding: data ?? Data(), as: UTF8.self)
                guard req.hasPrefix("GET /tandem.apk"), let body = try? Data(contentsOf: apk) else {
                    c.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
                    return
                }
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.android.package-archive\r\n" +
                    "Content-Disposition: attachment; filename=\"Tandem.apk\"\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
            }
        }
        l.start(queue: .global())
        listener = l
    }
}

/// Where sending time goes (diagnostics).
enum SendStats {
    static var queueWait: UInt64 = 0
    static var seal: UInt64 = 0
    static var inStack: UInt64 = 0
    static func reset() { queueWait = 0; seal = 0; inStack = 0 }
    static func summary() -> String {
        "tx: waiting for the link queue \(queueWait / 1_000_000) ms, sealing \(seal / 1_000_000) ms, in the network stack \(inStack / 1_000_000) ms (summed)"
    }
}
