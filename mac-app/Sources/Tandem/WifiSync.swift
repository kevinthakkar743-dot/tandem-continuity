import CoreWLAN
import CryptoKit
import Foundation
import Security

/// Wi-Fi sync, like iCloud Keychain does between Apple devices: the phone's saved
/// Wi-Fi networks (read over ADB by the helper, as the shell user) are added to this
/// Mac's known networks, so the Mac joins any of them on its own, with no clicks and no
/// passwords.
final class WifiSync: ObservableObject {
    static let shared = WifiSync()

    @Published var enabled: Bool = UserDefaults.standard.object(forKey: "wifiSync.enabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "wifiSync.enabled")
            if enabled { sync() }
        }
    }
    @Published private(set) var syncedCount = 0
    @Published private(set) var syncing = false

    private let queue = DispatchQueue(label: "tandem.wifisync")
    /// SSID → hash of the key we added, so unchanged networks aren't re-added.
    private var synced: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "wifiSync.synced") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "wifiSync.synced") }
    }

    init() {
        syncedCount = synced.count
        Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in self?.sync() }
    }

    /// Read the phone's networks and add new or changed ones to this Mac.
    func sync() {
        guard let serial = Phone.shared.adbSerial, let jar = Bundle.main.url(forResource: "tandem-hotspot", withExtension: "jar") else { return }
        let adbPath = AdbBridge.shared.adbPath
        let enabled = enabled
        DispatchQueue.main.async { self.syncing = true }
        queue.async {
            let remote = "/data/local/tmp/tandem-hotspot.jar"
            adb(["-s", serial, "push", jar.path, remote], adbPath: adbPath)
            let out = adb(["-s", serial, "shell", "CLASSPATH=\(remote) app_process / TandemHotspot wifi"], adbPath: adbPath).out
            var nets: [(ssid: String, key: String, current: Bool)] = []
            for line in out.split(separator: "\n") where line.hasPrefix("net ") {
                let p = line.split(separator: " ").map(String.init)
                guard p.count >= 5, let ssid = Self.unhex(p[1]), let key = Self.unhex(p[2]) else { continue }
                nets.append((ssid, key, p[4] == "1"))
            }
            var added = 0
            var store = self.synced
            if enabled {
                let dev = CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
                for n in nets {
                    Self.savePassword(n.key, for: n.ssid)
                    let h = Self.hash(n.key)
                    guard store[n.ssid] != h else { continue }
                    if Self.networksetup("-addpreferredwirelessnetworkatindex", dev, n.ssid, "999", "WPA2", n.key) == 0 {
                        store[n.ssid] = h
                        added += 1
                    }
                }
                self.synced = store
            }
            log("wifi sync: \(nets.count) phone networks, \(added) added")
            DispatchQueue.main.async {
                self.syncedCount = store.count
                self.syncing = false
            }
        }
    }

    /// Remove every network Tandem added.
    func removeSynced() {
        let store = synced
        queue.async {
            let dev = CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
            for ssid in store.keys { Self.networksetup("-removepreferredwirelessnetwork", dev, ssid) }
            Self.deletePasswords()
            self.synced = [:]
            log("wifi sync: removed \(store.count) networks")
            DispatchQueue.main.async { self.syncedCount = 0 }
        }
    }

    /// Whether this Mac has the network from the phone (and its password).
    func knows(_ ssid: String) -> Bool { Self.password(for: ssid) != nil }

    /// Join a synced network now (used by the Bluetooth backup channel).
    @discardableResult
    func join(_ ssid: String) -> Bool {
        guard let pass = Self.password(for: ssid) else { return false }
        let dev = CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
        return Self.networksetup("-setairportnetwork", dev, ssid, pass) == 0
    }

    // Passwords live in the login keychain, readable only by Tandem.
    private static let service = "Tandem Wi-Fi"

    private static func savePassword(_ pass: String, for ssid: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: ssid]
        let data = Data(pass.utf8)
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func password(for ssid: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: ssid, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func deletePasswords() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    private static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    private static func networksetup(_ args: String...) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).lowercased()
        if out.contains("error") || out.contains("could not") || out.contains("failed") { return 1 }
        return p.terminationStatus
    }

    private static func unhex(_ s: String) -> String? {
        if s == "-" { return "" }
        var bytes = [UInt8]()
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex
            guard let b = UInt8(s[i ..< j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
