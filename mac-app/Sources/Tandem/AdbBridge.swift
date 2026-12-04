import AppKit
import CryptoKit
import Foundation

/// Optional extra power. When the phone has Wireless debugging on (the phone app keeps it
/// on once it's been granted), the Mac also connects over ADB for no-tap mirroring,
/// background clipboard reads (scrcpy runs as `shell`), and silent app updates.
/// Nothing here is required for the main link.
final class AdbBridge {
    static let shared = AdbBridge()

    let adbPath: String = {
        let home = NSHomeDirectory()
        return [
            ProcessInfo.processInfo.environment["ANDROID_HOME"].map { "\($0)/platform-tools/adb" },
            "\(home)/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
        ].compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/false"
    }()

    private let queue = DispatchQueue(label: "tandem.adb")
    private var control: ControlSession?
    private var serial: String?
    private var lastControlStart = Date.distantPast

    func start() {
        queue.async { self.loop() }
    }

    private func loop() {
        var tick = 0
        while true {
            let devices = adb(["devices"], adbPath: adbPath).out.split(separator: "\n").dropFirst().compactMap { line -> String? in
                let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
                return parts.count >= 2 && parts[1] == "device" ? String(parts[0]) : nil
            }
            let chosen = devices.first { $0 == serial } ?? devices.first
            if chosen != serial {
                control?.stop()
                control = nil
                serial = chosen
                DispatchQueue.main.async { Phone.shared.adbSerial = chosen }
                if let s = chosen {
                    rememberAddress(s)
                    setUp(s)
                }
            }
            if serial == nil, tick % 3 == 0 || MacState.shared.onHotspot {
                // Paired phones advertise themselves; adb usually connects on its own, this is a nudge.
                for line in adb(["mdns", "services"], adbPath: adbPath).out.split(separator: "\n") where line.contains("_adb-tls-connect") {
                    if let addr = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).last { adb(["connect", String(addr)], adbPath: adbPath) }
                }
                // On the phone's hotspot there's no discovery, but the phone still answers at
                // its Wi-Fi address (it routes for the hotspot): connect there directly.
                if let addr = UserDefaults.standard.string(forKey: "adb.addr") { adb(["connect", addr], adbPath: adbPath) }
            }
            if let s = serial, control?.alive != true, Date().timeIntervalSince(lastControlStart) > 15 {
                lastControlStart = Date()
                let c = ControlSession(serial: s, adbPath: adbPath)
                control = c
                Thread { c.run() }.start()
            }
            tick += 1
            Thread.sleep(forTimeInterval: 3)
        }
    }

    /// The phone's adb address (ip:port) as discovery last saw it, for reconnecting without discovery.
    private func rememberAddress(_ s: String) {
        if s.contains(":") && !s.contains("._tcp") {
            UserDefaults.standard.set(s, forKey: "adb.addr")
            return
        }
        for line in adb(["mdns", "services"], adbPath: adbPath).out.split(separator: "\n") where line.hasPrefix(s.replacingOccurrences(of: "._adb-tls-connect._tcp", with: "")) && line.contains("_adb-tls-connect") {
            if let addr = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).last { UserDefaults.standard.set(String(addr), forKey: "adb.addr") }
        }
    }

    private func setUp(_ s: String) {
        defer {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                WifiSync.shared.sync()
                if let serial = Phone.shared.adbSerial { MacState.shared.rememberHotspot(serial: serial) }
                DispatchQueue.global().async { MacState.shared.ensureHelper(serial: s) }
            }
        }
        // Drop scrcpy tunnels left over from an earlier run.
        for line in adb(["-s", s, "forward", "--list"], adbPath: adbPath).out.split(separator: "\n") where line.contains("localabstract:scrcpy_") {
            let parts = line.split(separator: " ")
            if parts.count > 1 { adb(["-s", s, "forward", "--remove", String(parts[1])], adbPath: adbPath) }
        }
        // Keep the phone app current.
        if let apk = Bundle.main.url(forResource: "tandem", withExtension: "apk"), let data = try? Data(contentsOf: apk) {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            // Keyed by the phone's hardware serial: the same phone can show up under another
            // adb name (by address, on its hotspot) and must not get a reinstall for that.
            let hw = adb(["-s", s, "shell", "getprop ro.serialno"], adbPath: adbPath).out.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = hw.isEmpty ? "apk:\(s)" : "apk.hw:\(hw)"
            if !hw.isEmpty, UserDefaults.standard.string(forKey: key) == nil, let old = UserDefaults.standard.string(forKey: "apk:\(s)") {
                UserDefaults.standard.set(old, forKey: key)
            }
            let installed = adb(["-s", s, "shell", "pm path com.tandem.app"], adbPath: adbPath).out.hasPrefix("package:")
            if !installed || UserDefaults.standard.string(forKey: key) != hash {
                if adb(["-s", s, "install", "-r", "-g", apk.path], adbPath: adbPath).code == 0 {
                    UserDefaults.standard.set(hash, forKey: key)
                }
            }
        }
        let p = "com.tandem.app"
        defer { offerPairing(s) }
        adb(["-s", s, "shell", [
            "pm grant \(p) android.permission.WRITE_SECURE_SETTINGS",
            "pm grant \(p) android.permission.POST_NOTIFICATIONS",
            "pm grant \(p) android.permission.ACCESS_LOCAL_NETWORK",
            "cmd notification allow_listener \(p)/\(p).NotificationListener",
            "appops set \(p) SYSTEM_ALERT_WINDOW allow",
            "cmd deviceidle whitelist +\(p)",
            "cmd notification allow_dnd \(p)",
            "appops set \(p) MANAGE_EXTERNAL_STORAGE allow",
            // Bluetooth backup channel: advertise + GATT, and Wi-Fi name (needs location).
            "pm grant \(p) android.permission.BLUETOOTH_ADVERTISE",
            "pm grant \(p) android.permission.BLUETOOTH_CONNECT",
            "pm grant \(p) android.permission.ACCESS_FINE_LOCATION",
            "pm grant \(p) android.permission.ACCESS_COARSE_LOCATION",
            "pm grant \(p) android.permission.READ_CONTACTS",
            "pm grant \(p) android.permission.READ_CALL_LOG",
            "pm grant \(p) android.permission.READ_PHONE_STATE",
            "pm grant \(p) android.permission.CALL_PHONE",
            "pm grant \(p) android.permission.ANSWER_PHONE_CALLS",
            "pm grant \(p) android.permission.ACCESS_BACKGROUND_LOCATION",
        ].joined(separator: "; ")], adbPath: adbPath)
    }

    func setClipboard(_ text: String) {
        control?.setClipboard(text)
    }

    /// Lock the phone (ADB only).
    func lockPhone() {
        guard let s = serial else { return DispatchQueue.main.async { Phone.shared.phoneCtl("lock") } }
        queue.async { adb(["-s", s, "shell", "input keyevent KEYCODE_SLEEP"], adbPath: self.adbPath) }
    }

    /// Screenshot of the phone, saved to the Desktop and shown in Finder (ADB only).
    func screenshot() {
        guard let s = serial else { return DispatchQueue.main.async { Phone.shared.phoneCtl("screenshot") } }
        let adbPath = adbPath
        queue.async {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let url = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Phone Screenshot \(f.string(from: Date())).png")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: adbPath)
            p.arguments = ["-s", s, "exec-out", "screencap", "-p"]
            let pipe = Pipe()
            p.standardOutput = pipe
            try? p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard data.count > 1000 else { return }
            try? data.write(to: url)
            DispatchQueue.main.async {
                NSSound(named: "Grab")?.play()
                HeadsUp.shared.info("Phone screenshot saved", url.lastPathComponent, action: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
    }

    /// No scanning needed when ADB already reaches the phone: open the pairing link on it,
    /// and the phone asks "Pair with <Mac>?". Once per launch, only while not connected.
    private var offered = false
    private func offerPairing(_ s: String) {
        // Only for a phone that has never paired. A paired phone reconnects by itself.
        guard !offered, !Pairing.shared.paired else { return }
        Thread.sleep(forTimeInterval: 8) // give an already-paired phone time to connect on its own
        let connected = DispatchQueue.main.sync { Phone.shared.connected }
        guard !connected else { return }
        offered = true
        adb(["-s", s, "shell", "am start -a android.intent.action.VIEW -d '\(Pairing.shared.qrText)' com.tandem.app"], adbPath: adbPath)
    }
}

/// A control-only scrcpy-server session: watches the phone clipboard as `shell`.
final class ControlSession {
    let serial: String
    let adbPath: String
    private var server: Process?
    private var conn: Conn?
    private var port: UInt16 = 0
    private var seq: UInt64 = 1
    private(set) var alive = true

    init(serial: String, adbPath: String) {
        self.serial = serial
        self.adbPath = adbPath
    }

    func run() {
        defer { stop() }
        guard let jar = Bundle.main.url(forResource: "scrcpy-server", withExtension: nil) else { return }
        let remote = "/data/local/tmp/tandem-control.jar"
        let scid = String(format: "%08x", Int32.random(in: 0 ..< Int32.max))
        guard adb(["-s", serial, "push", jar.path, remote], adbPath: adbPath).code == 0,
              let p = UInt16(adb(["-s", serial, "forward", "tcp:0", "localabstract:scrcpy_\(scid)"], adbPath: adbPath).out) else { return }
        port = p
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: adbPath)
        proc.arguments = ["-s", serial, "shell", "CLASSPATH=\(remote)", "app_process", "/", "com.genymobile.scrcpy.Server", scrcpyVersion,
                          "scid=\(scid)", "log_level=warn", "video=false", "audio=false", "control=true",
                          "tunnel_forward=true", "clipboard_autosync=true", "cleanup=false"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { log("adb control: \(s)") }
        }
        guard (try? proc.run()) != nil else { return }
        server = proc
        var c: Conn?
        for _ in 0 ..< 100 {
            if let s = Conn(port: port), s.read(1) != nil { c = s; break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let conn = c, conn.read(64) != nil else {
            log("adb control: no connection")
            return
        }
        log("adb control: clipboard watch on")
        self.conn = conn
        while let type = conn.read(1) {
            switch type[0] {
            case 0:
                guard let l = conn.read(4), let text = conn.read(Int(be32(l, 0))) else { return }
                let s = String(decoding: text, as: UTF8.self)
                DispatchQueue.main.async { Phone.shared.receiveClipboard(s) }
            case 1: _ = conn.read(8)
            case 2:
                guard let h = conn.read(4) else { return }
                _ = conn.read(be16(h, 2))
            default: return
            }
        }
    }

    func setClipboard(_ text: String) {
        guard let conn else { return }
        seq += 1
        let msg = Ctl.setClipboard(text, paste: false, seq: seq)
        DispatchQueue.global().async { conn.write(msg) }
    }

    func stop() {
        guard alive else { return }
        alive = false
        conn?.close()
        server?.terminate()
        if port != 0 { adb(["-s", serial, "forward", "--remove", "tcp:\(port)"], adbPath: adbPath) }
    }
}
