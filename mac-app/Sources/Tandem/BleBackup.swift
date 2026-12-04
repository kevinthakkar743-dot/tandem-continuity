import CoreBluetooth
import CryptoKit
import Foundation

/// The silent Bluetooth LE backup channel (PLAN.md v1.4). When the Wi-Fi link is down,
/// the Mac looks for the phone's rotating encrypted beacon, asks it which Wi-Fi it's on,
/// joins that network if it knows it (Wi-Fi sync), and calls the phone, so the normal
/// link comes back. No UI; it only logs.
final class BleBackup: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = BleBackup()
    private static let serviceID = CBUUID(string: "7A1D0E2C-5B3F-4C6E-9A2B-1F0E7D3C4B5A")
    private static let charID = CBUUID(string: "7A1D0E2C-5B3F-4C6E-9A2B-1F0E7D3C4B5B")

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var lastAsk = Date.distantPast
    /// The link's Bluetooth channel, while the link runs over it.
    private var tunnel: L2CAPTransport?
    private let tunnelQueue = DispatchQueue(label: "tandem.l2cap")
    private(set) var lastSeen = Date.distantPast
    /// Diagnostic (`tandem-mac://ble`): ask once even while the Wi-Fi link is up, and only log.
    private var probing = false

    func probe() {
        probing = true
        lastAsk = .distantPast
        if central.state == .poweredOn, !central.isScanning {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
        log("ble: probe started")
    }

    /// The device this exchange is with (each paired device has its own beacon key).
    private var target: Phone = Phone.shared
    private var key: SymmetricKey { Self.bleKey(target) }

    private static func bleKey(_ p: Phone) -> SymmetricKey {
        let psk = p.deviceId.flatMap { Pairing.shared.device($0)?.key } ?? Pairing.shared.key
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: psk), salt: Data("tandem".utf8),
                               info: Data("tandem ble".utf8), outputByteCount: 32)
    }

    func start() {
        central = CBCentralManager(delegate: self, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.updateScanning() }
    }

    private var scanningForDrops = false

    /// Scan while paired: actively (every advertisement) while the link is down; lightly (new
    /// advertisements only) while it's up, to hear the phone say its link dropped.
    private func updateScanning() {
        guard central.state == .poweredOn else { return }
        // The link moved to Wi-Fi, or ended: let the Bluetooth connection go, and look again soon.
        if tunnel != nil, !(target.connected && target.viaBluetooth), Date().timeIntervalSince(lastAsk) > 15 {
            log("ble: link left Bluetooth")
            tunnel = nil
            if let p = peripheral { finish(p) }
            lastAsk = .distantPast
        }
        guard Pairing.shared.paired else {
            if central.isScanning { central.stopScan() }
            return
        }
        let active = Devices.shared.all.contains { $0.deviceId != nil && !$0.connected } || probing
        if central.isScanning, scanningForDrops == active { central.stopScan() }
        if !central.isScanning {
            scanningForDrops = !active
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: active])
        }
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        updateScanning()
    }

    var bluetoothOn: Bool { central?.state == .poweredOn }
    var recentlySeen: Bool { Date().timeIntervalSince(lastSeen) < 90 }

    /// Which paired device a beacon token belongs to.
    private func owner(_ tok: Data) -> Phone? {
        Devices.shared.all.first { $0.deviceId != nil && validToken(tok, Self.bleKey($0)) }
    }

    private func validToken(_ tok: Data, _ key: SymmetricKey) -> Bool {
        let now = UInt64(Date().timeIntervalSince1970 / 600)
        for w in [now, now - 1] {
            var be = w.bigEndian
            let mac = HMAC<SHA256>.authenticationCode(for: Data(bytes: &be, count: 8), using: key)
            if Data(mac).prefix(8) == tok.prefix(8) { return true }
        }
        return false
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard let sd = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
              let tok = sd[Self.serviceID], tok.count >= 8, let device = owner(tok) else { return }
        lastSeen = Date()
        // The phone says it has no link, but ours over Wi-Fi looks up: it's dead. Drop it now.
        var urgent = false
        if tok.count >= 9, tok[tok.startIndex + 8] == 1, device.connected, !device.viaBluetooth {
            log("ble: phone says its link dropped")
            device.dropLink()
            urgent = true
        }
        // Act only on a real outage, not a blip (app restart, Wi-Fi roam): 20 s without the link.
        guard peripheral == nil, probing || urgent || (!device.connected && device.downFor > 2),
              urgent || Date().timeIntervalSince(lastAsk) > 20 else { return }
        lastAsk = Date()
        target = device
        log("ble: phone nearby (rssi \(rssi)), asking where it is")
        peripheral = p
        p.delegate = self
        c.connect(p)
        // CoreBluetooth never times out a connection attempt; a stuck one would block every
        // later try (that's what kept the link down for minutes). Give up after 10 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.peripheral === p, p.state != .connected else { return }
            log("ble: connecting timed out")
            c.cancelPeripheralConnection(p)
            self.peripheral = nil
            self.lastAsk = .distantPast
        }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        log("ble: connected (mtu \(p.maximumWriteValueLength(for: .withoutResponse) + 3))")
        p.discoverServices([Self.serviceID])
        // Give up if the exchange stalls.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            if self?.peripheral === p, self?.tunnel == nil { log("ble: timed out"); self?.finish(p) }
        }
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log("ble: connect failed \(error?.localizedDescription ?? "")")
        peripheral = nil
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if tunnel != nil {
            log("ble: Bluetooth link lost \(error?.localizedDescription ?? "")")
            tunnel?.cancel()
            tunnel = nil
            lastAsk = .distantPast
        }
        peripheral = nil
    }

    func peripheral(_ p: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel, error == nil else {
            log("ble: couldn't open the link channel \(error?.localizedDescription ?? "")")
            return finish(p)
        }
        guard !target.connected, let id = target.deviceId, let psk = Pairing.shared.device(id)?.key else { return finish(p) }
        log("ble: link channel open (psm \(channel.psm))")
        let t = L2CAPTransport(channel, queue: tunnelQueue)
        tunnel = t
        target.accept(LinkConnection(transport: t, queue: tunnelQueue), key: psk)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.serviceID }) else {
            log("ble: service not found \(error?.localizedDescription ?? "") (\(p.services?.count ?? 0) services)")
            return finish(p)
        }
        p.discoverCharacteristics([Self.charID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let ch = s.characteristics?.first(where: { $0.uuid == Self.charID }) else {
            log("ble: characteristic not found \(error?.localizedDescription ?? "")")
            return finish(p)
        }
        p.setNotifyValue(true, for: ch)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        guard error == nil, let frame = seal(["t": "where"]) else {
            log("ble: subscribe failed \(error?.localizedDescription ?? "")")
            return finish(p)
        }
        p.writeValue(frame, for: ch, type: .withResponse)
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if let error { log("ble: write failed \(error.localizedDescription)") }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        // A tiny notification means "ready": read the full answer (long reads span packets).
        if let v = ch.value, v.count <= 1 {
            p.readValue(for: ch)
            return
        }
        var keep = false
        defer { if !keep { finish(p) } }
        // The phone's encoder may omit "t" (a default value), so accept a missing type.
        guard let data = ch.value, let m = open(data), (m["t"] as? String ?? "here") == "here" else {
            log("ble: unreadable reply (\(ch.value?.count ?? 0) bytes)")
            return
        }
        let ssid = m["wifi"] as? String
        let ip = m["ip"] as? String
        log("ble: phone is on \(ssid == nil ? "mobile data" : "Wi-Fi")\(probing ? " (probe, mtu \(p.maximumWriteValueLength(for: .withoutResponse)))" : "")")
        if probing {
            probing = false
            return
        }
        let phone = target
        guard !phone.connected else { return }
        // Already on the same network (phone's address is in our subnet)? Just call it.
        if let ip, LAN.sameSubnet(ip) {
            log("ble: same network, calling the phone")
            phone.dial(host: ip)
            return
        }
        // Not on the same network: run the link itself over Bluetooth, right now.
        if let psm = m["psm"] as? Int, psm > 0 {
            keep = true
            log("ble: not on the same network, opening the link over Bluetooth")
            p.openL2CAPChannel(CBL2CAPPSM(psm))
        }
        // Then get both onto one Wi-Fi, preferably this Mac's: once the Bluetooth link is up,
        // the phone is asked to join it (one tap there). If it hasn't after 45 s and this Mac
        // knows the phone's network, the Mac joins that instead. Wi-Fi then takes over.
        let macSSID = MacState.shared.currentSSID
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard phone.connected, phone.viaBluetooth, let macSSID else { return }
            log("ble: asking the phone to join this Mac's Wi-Fi")
            phone.send(["t": "join_wifi", "ssid": macSSID])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (macSSID == nil ? 2 : 45)) {
            guard !phone.connected || phone.viaBluetooth, let ssid, WifiSync.shared.knows(ssid) else { return }
            DispatchQueue.global().async {
                let ok = WifiSync.shared.join(ssid)
                log("ble: joined the phone's network: \(ok)")
                guard ok, let ip else { return }
                Thread.sleep(forTimeInterval: 4)
                DispatchQueue.main.async { phone.dial(host: ip) }
            }
        }
    }

    private func finish(_ p: CBPeripheral) {
        central.cancelPeripheralConnection(p)
        peripheral = nil
    }

    private func seal(_ m: [String: Any]) -> Data? {
        guard let json = try? JSONSerialization.data(withJSONObject: m) else { return nil }
        return try? ChaChaPoly.seal(json, using: key).combined // nonce || ciphertext || tag
    }

    private func open(_ d: Data) -> [String: Any]? {
        guard let box = try? ChaChaPoly.SealedBox(combined: d), let plain = try? ChaChaPoly.open(box, using: key) else { return nil }
        return try? JSONSerialization.jsonObject(with: plain) as? [String: Any]
    }
}
