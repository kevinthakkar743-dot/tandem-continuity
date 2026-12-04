import AppKit
import AudioToolbox
import CoreAudio
import CoreLocation
import CoreWLAN
import IOKit.ps
import ImageIO
import Network

/// The Mac as seen from the phone (`mac_state`), and the phone's commands for it
/// (`mac_cmd`): brightness, volume, mute, lock, display sleep and Instant Hotspot.
final class MacState {
    static let shared = MacState()

    private var last: [String: AnyHashable] = [:]
    private let path = NWPathMonitor()
    private var netType = "none"
    private(set) var onHotspot = false {
        didSet {
            guard oldValue != onHotspot else { return }
            Phone.shared.hotspot = onHotspot ? .on : .off
            if onHotspot { dialPhone() }
        }
    }
    private var hotspotSSID: String? {
        get { UserDefaults.standard.string(forKey: "hotspot.ssid") }
        set { UserDefaults.standard.set(newValue, forKey: "hotspot.ssid") }
    }

    func start() {
        askForLocation()
        // Testing aid, off unless `defaults write com.tandem.mac debugHooks -bool true`:
        // a local notification flips Instant Hotspot as the switch would.
        if UserDefaults.standard.bool(forKey: "debugHooks") {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.tandem.debug.hotspot"), object: nil, queue: .main) { [weak self] n in
                log("debug: hotspot \(n.object as? String ?? "?")")
                self?.hotspot(on: (n.object as? String) == "on")
            }
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.tandem.debug.phonectl"), object: nil, queue: .main) { n in
                guard let action = n.object as? String, action == "lock" || action == "screenshot" else { return }
                log("debug: phone_ctl \(action)")
                Phone.shared.phoneCtl(action)
            }
        }
        path.pathUpdateHandler = { [weak self] p in
            let t = p.status != .satisfied ? "none" : p.usesInterfaceType(.wiredEthernet) ? "ethernet" : p.usesInterfaceType(.wifi) ? "wifi" : "none"
            DispatchQueue.main.async {
                self?.netType = t
                self?.push()
            }
        }
        path.start(queue: .global())
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.push() }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.sendWallpaper() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sendWallpaper()
        }
    }

    var wifiOn: Bool { CWWiFiClient.shared().interface()?.powerOn() ?? false }
    var currentSSID: String? { CWWiFiClient.shared().interface()?.ssid() }
    /// On a Wi-Fi network (true even when macOS hides its name for lack of Location access).
    var onWiFi: Bool { netType == "wifi" }

    /// macOS shows Wi-Fi names only to apps with Location access; Tandem needs the name to
    /// ask the phone to join this Mac's network. Asked once.
    private let location = CLLocationManager()
    func askForLocation() {
        guard location.authorizationStatus == .notDetermined else { return }
        location.requestWhenInUseAuthorization()
    }

    /// Re-check now (e.g. the phone's hotspot changed).
    func refresh() {
        DispatchQueue.main.async { self.push() }
    }

    /// The Mac is on the phone's hotspot exactly when its gateway is the phone: one of the
    /// phone's own addresses, the gateway it got when Tandem joined, or the Wi-Fi is the
    /// hotspot's name. True however it got there (Tandem, the user, or macOS auto-join).
    private func detectHotspot() {
        let phoneHosts = Set(Phone.shared.state.ips + [Phone.shared.linkHost].compactMap { $0 })
        let known = hotspotGateway
        let savedSSID = hotspotSSID ?? Self.savedHotspot()?.0
        DispatchQueue.global().async {
            let gw = Self.gateway()
            let ssid = CWWiFiClient.shared().interface()?.ssid()
            DispatchQueue.main.async {
                let byGateway = gw.map { phoneHosts.contains($0) || $0 == known } ?? false
                let byName = ssid != nil && ssid == savedSSID
                let detected = byGateway || byName
                if detected, self.hotspotGateway == nil { self.hotspotGateway = gw }
                if !detected { self.hotspotGateway = nil }
                switch Phone.shared.hotspot {
                case .joining, .leaving: break // let the action finish
                default:
                    if detected != self.onHotspot {
                        log("mac on phone hotspot: \(detected)")
                        self.onHotspot = detected
                        self.push()
                    }
                }
            }
        }
    }

    /// Send the full state now (on connect).
    func sendNow() {
        sendHelperKey()
        last = [:]
        lastWallpaper = nil
        push()
        sendWallpaper()
    }

    // MARK: wallpaper (shown on the phone's MacBook drawing)

    private var lastWallpaper: URL?

    /// The real wallpaper, only from its image file. If the file is gone (macOS then shows
    /// it from memory), the phone is told to show its neutral gradient. Never a guess, and
    /// never a screen capture.
    func sendWallpaper() {
        guard Phone.shared.connected, let screen = NSScreen.main,
              let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return }
        let exists = FileManager.default.fileExists(atPath: url.path)
        let key = exists ? url : URL(fileURLWithPath: "/missing")
        guard key != lastWallpaper else { return }
        lastWallpaper = key
        if exists {
            DispatchQueue.global().async {
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceThumbnailMaxPixelSize: 640,
                      ] as CFDictionary) else { return }
                Self.send(cg)
            }
        } else {
            log("wallpaper: file missing; clearing it on the phone")
            Devices.shared.broadcast(["t": "mac_wallpaper", "jpeg": NSNull()])
        }
    }

    private static func send(_ cg: CGImage) {
        guard let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return }
        DispatchQueue.main.async { Devices.shared.broadcast(["t": "mac_wallpaper", "jpeg": jpeg.base64EncodedString()]) }
    }

    // MARK: state and commands

    private func push() {
        // Keep checking while the link is down too: on the hotspot that's when the Mac must
        // keep dialling the phone.
        detectHotspot()
        guard Phone.shared.connected else { return }
        let battery = Self.battery()
        var s: [String: AnyHashable] = [
            "t": "mac_state",
            "name": Host.current().localizedName ?? "Mac",
            "kind": battery == nil ? "desktop" : "laptop",
            "charging": battery?.charging ?? false,
            "volume": Self.volume() ?? 50,
            "muted": Self.muted() ?? false,
            "netType": onHotspot ? "hotspot" : netType,
            "hotspotAvailable": Phone.shared.adbSerial != nil,
            "onHotspot": onHotspot,
            "hotspotState": Self.hotspotWord(Phone.shared.hotspot),
        ]
        if let b = battery?.level { s["battery"] = b }
        if let br = Self.brightness() { s["brightness"] = Int((br * 100).rounded()) }
        if let ssid = CWWiFiClient.shared().interface()?.ssid() { s["netName"] = ssid }
        if let bt = HandsFree.macAddress { s["btAddress"] = bt }
        guard s != last else { return }
        last = s
        Devices.shared.broadcast(s)
    }

    private static func hotspotWord(_ h: Phone.Hotspot) -> String {
        switch h {
        case .off: "off"
        case .joining: "joining"
        case .on: "on"
        case .leaving: "leaving"
        }
    }

    func handle(_ m: [String: Any]) {
        let value = (m["value"] as? Int) ?? Int(m["value"] as? Double ?? 0)
        switch m["cmd"] as? String {
        case "brightness": Self.setBrightness(Float(value) / 100)
        case "volume": Self.setVolume(Float(value) / 100)
        case "mute": Self.setMuted(m["on"] as? Bool ?? true)
        case "lock": Self.lock()
        case "sleep_display": run("/usr/bin/pmset", "displaysleepnow")
        case "hotspot": hotspot(on: m["on"] as? Bool ?? !onHotspot)
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.push() }
    }

    // MARK: battery

    static func battery() -> (level: Int, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for src in list {
            guard let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool ?? false) || d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return (cur * 100 / max, charging)
        }
        return nil
    }

    // MARK: brightness (built-in display, via DisplayServices)

    private typealias GetB = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetB = @convention(c) (UInt32, Float) -> Int32
    private static let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    static func brightness() -> Float? {
        guard let ds, let sym = dlsym(ds, "DisplayServicesGetBrightness") else { return nil }
        var v: Float = 0
        return unsafeBitCast(sym, to: GetB.self)(CGMainDisplayID(), &v) == 0 ? v : nil
    }

    static func setBrightness(_ v: Float) {
        guard let ds, let sym = dlsym(ds, "DisplayServicesSetBrightness") else { return }
        _ = unsafeBitCast(sym, to: SetB.self)(CGMainDisplayID(), max(0, min(1, v)))
    }

    // MARK: volume (default output device)

    private static func outputDevice() -> AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr ? id : nil
    }

    private static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }

    static func volume() -> Int? {
        guard let dev = outputDevice() else { return nil }
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = property(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? Int((v * 100).rounded()) : nil
    }

    static func setVolume(_ v: Float) {
        guard let dev = outputDevice() else { return }
        var value = Float32(max(0, min(1, v)))
        var addr = property(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        if value > 0 { setMuted(false) }
    }

    static func muted() -> Bool? {
        guard let dev = outputDevice() else { return nil }
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = property(kAudioDevicePropertyMute)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? v != 0 : nil
    }

    static func setMuted(_ on: Bool) {
        guard let dev = outputDevice() else { return }
        var v: UInt32 = on ? 1 : 0
        var addr = property(kAudioDevicePropertyMute)
        AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
    }

    // MARK: lock

    static func lock() {
        if let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
           let sym = dlsym(h, "SACLockScreenImmediate") {
            typealias Lock = @convention(c) () -> Int32
            _ = unsafeBitCast(sym, to: Lock.self)()
        } else {
            run("/usr/bin/pmset", "displaysleepnow")
        }
    }

    // MARK: Instant Hotspot
    //
    // One switch, on either device: the phone's hotspot comes on, this Mac joins it, and the
    // link moves onto it (the Mac dials the phone, which is the hotspot's gateway). Off: the
    // hotspot stops and the Mac goes back to its usual Wi-Fi and link.
    //
    // The hotspot is switched by a small helper running on the phone as the shell user
    // (apps can't switch it). The Mac starts the helper over adb whenever adb is around; it
    // keeps running after adb drops, and the phone app reaches it on loopback with a key
    // from this Mac. So the Mac asks over the link ("hotspot_ctl"), which works on any
    // network, and falls back to running the helper over adb.

    /// The gateway this Mac got on the phone's hotspot (how it knows it's still there,
    /// without needing the Wi-Fi name, which macOS hides from apps without Location).
    private var hotspotGateway: String?
    /// The phone's address on the usual network, to get the link back fast after leaving.
    private var homeHost: String?
    /// Bumped to cancel a join in progress.
    private var joinGeneration = 0
    private var joining = false

    func hotspot(on: Bool) {
        if !on {
            leaveHotspot()
            return
        }
        guard Phone.shared.hotspot == .off || Phone.shared.hotspot == .on else { return }
        if onHotspot { return }
        Phone.shared.hotspot = .joining
        push()
        let began = Date()
        if let h = Phone.shared.linkHost, !Phone.shared.viaBluetooth { homeHost = h }
        ask("start", timeout: 15) { [weak self] result in
            // Switched off (or asked again) meanwhile: this answer is stale.
            guard let self, Phone.shared.hotspot == .joining else { return }
            if let result, result.hasPrefix("on ") {
                self.took(result)
                log("hotspot: on after \(Int(Date().timeIntervalSince(began) * 1000)) ms (link)")
                // Its channel (from the phone; ~1-2 s to read) lets the Mac look on just that
                // one. With a channel from last time, start now and let the answer correct it.
                let known = Self.savedChannel() != nil
                if known { self.startJoin(began: began) }
                self.ask("status", timeout: 8) { [weak self] status in
                    guard let self, Phone.shared.hotspot == .joining else { return }
                    if let status, status.hasPrefix("on ") { self.took(status) }
                    if !known { self.startJoin(began: began) }
                }
            } else if result == nil || result == "unavailable" {
                // No helper running on the phone (just rebooted?): run it over adb.
                self.startOverAdb(began: began)
            } else {
                self.failed("Couldn't start the hotspot", "Turn it on from your phone's Quick Settings and try again.", why: result ?? "")
            }
        }
    }

    // MARK: asking the phone's helper

    private var pendingAsk: (action: String, done: (String?) -> Void)?

    /// Asks the phone's helper over the link; nil if the link is down or no answer in time.
    private func ask(_ action: String, timeout: TimeInterval, done: @escaping (String?) -> Void) {
        guard Phone.shared.connected else { return done(nil) }
        pendingAsk?.done(nil)
        pendingAsk = (action, done)
        Phone.shared.send(["t": "hotspot_ctl", "action": action])
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, let p = self.pendingAsk, p.action == action else { return }
            self.pendingAsk = nil
            p.done(nil)
        }
    }

    /// [ask], again if the answer is lost (e.g. the link was just moving between networks):
    /// waits up to 5 s for the link before each retry.
    private func askAgain(_ action: String, tries: Int, done: @escaping (String?) -> Void) {
        ask(action, timeout: 4) { [weak self] result in
            guard let self, result == nil, tries > 1 else { return done(result) }
            if Phone.shared.state.hotspot == false, action == "stop" { return done(nil) }
            self.whenLinked(within: 5) { self.askAgain(action, tries: tries - 1, done: done) }
        }
    }

    private func whenLinked(within seconds: Double, _ then: @escaping () -> Void) {
        if Phone.shared.connected || seconds <= 0 { return then() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.whenLinked(within: seconds - 0.25, then) }
    }

    /// The phone's answer to `hotspot_ctl`.
    func hotspotReply(action: String, result: String) {
        guard let p = pendingAsk, p.action == action else { return }
        pendingAsk = nil
        p.done(result)
    }

    /// Saves the hotspot's name and password from a helper answer ("on <ssid-hex> <pass-hex>").
    @discardableResult
    private func took(_ result: String) -> Bool {
        let parts = result.split(separator: " ").map(String.init)
        guard parts.count >= 3, let ssid = Self.unhex(parts[1]) else { return false }
        Self.saveHotspot(ssid: ssid, password: Self.unhex(parts[2]) ?? "")
        if parts.count >= 4, let mhz = Int(parts[3]), mhz > 0 { Self.updateStore { $0.mhz = mhz } }
        return true
    }

    private func failed(_ title: String, _ detail: String, why: String) {
        log("hotspot: \(title.lowercased()) (\(why.prefix(60)))")
        guard Phone.shared.hotspot == .joining else { return }
        joinGeneration += 1
        Phone.shared.hotspot = .off
        push()
        HeadsUp.shared.info(title, detail, action: nil, run: nil)
    }

    /// The helper key, made once and kept with the hotspot details.
    private static var helperKey: String {
        if let k = keychain("helper") { return k }
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let k = bytes.map { String(format: "%02x", $0) }.joined()
        setKeychain("helper", k)
        return k
    }

    /// Hands the phone app the helper key (on every connect; it's tiny).
    func sendHelperKey() {
        Phone.shared.send(["t": "hotspot_key", "token": Self.helperKey])
    }

    /// Makes sure this version of the helper is running on the phone (called when adb
    /// connects). Runs off the main thread.
    func ensureHelper(serial: String) {
        guard let jar = Bundle.main.url(forResource: "tandem-hotspot", withExtension: "jar") else { return }
        let adbPath = AdbBridge.shared.adbPath
        let key = Self.helperKey
        let remote = "/data/local/tmp/tandem-hotspot.jar"
        let version = String(Int((try? jar.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0))
        // The mirroring server, for the helper to start when adb can't reach the phone.
        if let server = Bundle.main.url(forResource: "scrcpy-server", withExtension: nil),
           let size = (try? server.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           adb(["-s", serial, "shell", "stat -c %s /data/local/tmp/tandem-mirror.jar"], adbPath: adbPath).out != String(size) {
            adb(["-s", serial, "push", server.path, "/data/local/tmp/tandem-mirror.jar"], adbPath: adbPath)
        }
        let ping = adb(["-s", serial, "shell", "echo '\(key) ping' | nc -w 2 127.0.0.1 47809"], adbPath: adbPath).out
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if ping == "pong \(version)" { return }
        // An older helper (or one started with another key) is replaced.
        if !ping.isEmpty { adb(["-s", serial, "shell", "pkill -f 'TandemHotspot daemon'"], adbPath: adbPath) }
        adb(["-s", serial, "push", jar.path, remote], adbPath: adbPath)
        adb(["-s", serial, "shell", "CLASSPATH=\(remote) nohup app_process / TandemHotspot daemon \(key) \(version) >/dev/null 2>&1 &"], adbPath: adbPath)
        Thread.sleep(forTimeInterval: 1.5)
        let ok = adb(["-s", serial, "shell", "echo '\(key) ping' | nc -w 2 127.0.0.1 47809"], adbPath: adbPath).out.hasPrefix("pong")
        log("hotspot helper: \(ok ? "running" : "didn't start")")
        DispatchQueue.main.async { self.sendHelperKey() }
    }

    /// Without the helper: run it over adb (and leave it running for next time).
    private func startOverAdb(began: Date) {
        guard let serial = Phone.shared.adbSerial, let jar = Bundle.main.url(forResource: "tandem-hotspot", withExtension: "jar") else {
            // No adb at all: the phone asks you to turn it on, and this Mac joins with what it remembers.
            joinGeneration += 1
            Phone.shared.hotspot = .off
            return waitForPhoneHotspot(prompt: true)
        }
        let adbPath = AdbBridge.shared.adbPath
        DispatchQueue.global(qos: .userInitiated).async {
            self.ensureHelper(serial: serial)
            let remote = "/data/local/tmp/tandem-hotspot.jar"
            if !FileManager.default.fileExists(atPath: jar.path) { return }
            var out = adb(["-s", serial, "shell", "CLASSPATH=\(remote) app_process / TandemHotspot status"], adbPath: adbPath).out
            if !out.hasPrefix("on ") {
                out = adb(["-s", serial, "shell", "CLASSPATH=\(remote) app_process / TandemHotspot start"], adbPath: adbPath).out
            }
            DispatchQueue.main.async {
                guard Phone.shared.hotspot == .joining else { return } // switched off meanwhile
                guard out.hasPrefix("on "), self.took(out.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    return self.failed("Couldn't start the hotspot", "Turn it on from your phone's Quick Settings and try again.", why: out)
                }
                log("hotspot: on after \(Int(Date().timeIntervalSince(began) * 1000)) ms (adb)")
                self.startJoin(began: began)
            }
        }
    }

    /// Joins the saved hotspot (re-reading its name and password each try, so a fresh
    /// answer from the phone takes effect), then moves the link onto it.
    private func startJoin(began: Date) {
        guard !joining else { return }
        joining = true
        joinGeneration += 1
        let gen = joinGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            let before = Self.gateway()
            var joined = false
            var ssid = ""
            // macOS gives an app about one real scan every ~10 s (in between it answers "busy"
            // with cached results), so the first one must land once the hotspot is beaconing:
            // this runs after the phone says it's on. With its channel known, the scan covers
            // just that channel (0.1-6 s instead of 5-20 s). Without one, or if that hasn't
            // found it in 15 s (moved channel, other details), full scans.
            let started = Date()
            var quickTries = 0
            var waited = false
            let deadline = Date().addingTimeInterval(45)
            while !joined, Date() < deadline, DispatchQueue.main.sync(execute: { self.joinGeneration == gen }) {
                guard let (s, pass) = Self.savedHotspot() else { break }
                ssid = s
                let mhz = Self.savedChannel()
                let quick = mhz != nil && Date().timeIntervalSince(started) < 15
                if !quick, !waited {
                    waited = true
                    if quickTries == 0 { Thread.sleep(forTimeInterval: 1.5) }
                    log("hotspot: \(quickTries == 0 ? "no channel known" : "not found on its channel after \(quickTries) tries"), scanning all")
                }
                if quick, quickTries == 0 { Thread.sleep(forTimeInterval: 0.5) } // just switched on
                if quick { quickTries += 1 }
                joined = Self.join(ssid: s, password: pass, mhz: quick ? mhz : nil, fallback: Date().timeIntervalSince(started) > 25)
                if !joined { Thread.sleep(forTimeInterval: 1) }
            }
            // Wait for an address on the new network (DHCP from the phone).
            var gw: String?
            if joined {
                for _ in 0 ..< 40 {
                    if let g = Self.gateway(), g != before { gw = g; break }
                    Thread.sleep(forTimeInterval: 0.25)
                }
                gw = gw ?? Self.gateway()
            }
            DispatchQueue.main.async {
                self.joining = false
                guard self.joinGeneration == gen else { return } // cancelled (switched off, or failed)
                log("hotspot: \(joined ? "joined" : "couldn't join") after \(Int(Date().timeIntervalSince(began) * 1000)) ms")
                self.wantHotspot = false
                guard joined else {
                    return self.failed("Couldn't join your phone's hotspot", ssid, why: "join")
                }
                self.hotspotSSID = ssid
                self.hotspotGateway = gw
                // The old link went with the old network: dial the phone on the hotspot now
                // rather than waiting for the old one to time out.
                if let gw {
                    self.movedTo = gw
                    Phone.shared.dial(host: gw, force: true)
                }
                self.onHotspot = true
                self.push()
                self.dialPhone()
            }
        }
    }

    // MARK: hotspot without the helper

    /// Set when the user asked for the hotspot while Tandem can't switch it (no helper, no
    /// adb): the Mac joins as soon as the phone reports its hotspot on.
    private(set) var wantHotspot = false

    /// "Use hotspot" from anywhere: switches it on when Tandem can; otherwise the phone asks
    /// you to (one tap), and this Mac joins with the name and password it remembers.
    func useHotspot(prompt: Bool = true) {
        if Phone.shared.hotspot == .off, Phone.shared.connected || Phone.shared.adbSerial != nil, !wantHotspot, prompt {
            return hotspot(on: true)
        }
        waitForPhoneHotspot(prompt: prompt)
    }

    /// Tandem can't switch it: ask the phone to show its hotspot switch (one tap), and join
    /// as soon as it reports the hotspot on.
    private func waitForPhoneHotspot(prompt: Bool) {
        guard Self.savedHotspot() != nil else {
            HeadsUp.shared.info("Turn on your phone's hotspot", "Then pick it in this Mac's Wi-Fi menu. Next time Tandem joins it for you.", action: nil, run: nil)
            if prompt { Phone.shared.send(["t": "hotspot_prompt"]) }
            return
        }
        wantHotspot = true
        Phone.shared.hotspot = .joining
        push()
        if Phone.shared.state.hotspot { startJoin(began: Date()) } else if prompt { Phone.shared.send(["t": "hotspot_prompt"]) }
        // Don't wait forever for the phone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            guard let self, self.wantHotspot else { return }
            self.wantHotspot = false
            if !self.onHotspot {
                self.joinGeneration += 1
                Phone.shared.hotspot = .off
                self.push()
            }
        }
    }

    /// The phone's hotspot came on.
    func phoneHotspotOn() {
        if wantHotspot { startJoin(began: Date()) }
    }

    /// Learn the hotspot's name and password while adb is around, for the times it isn't.
    func rememberHotspot(serial: String) {
        guard Self.savedHotspot() == nil, let jar = Bundle.main.url(forResource: "tandem-hotspot", withExtension: "jar") else { return }
        let adbPath = AdbBridge.shared.adbPath
        DispatchQueue.global().async {
            let remote = "/data/local/tmp/tandem-hotspot.jar"
            adb(["-s", serial, "push", jar.path, remote], adbPath: adbPath)
            let parts = adb(["-s", serial, "shell", "CLASSPATH=\(remote) app_process / TandemHotspot config"], adbPath: adbPath).out
                .split(separator: " ").map(String.init)
            guard parts.count == 3, let ssid = Self.unhex(parts[1]), let pass = Self.unhex(parts[2]) else { return }
            Self.saveHotspot(ssid: ssid, password: pass)
            log("hotspot: remembered for later")
        }
    }

    // The hotspot's name and password and the helper key live in a file only this user can
    // read (0600, next to pairing.json, which holds the link key), cached in memory. Not the
    // keychain: this app's signature has no team ID, so macOS ties keychain items to one
    // exact build and asks again after every update, which also blocked the app.

    private struct HotspotFile: Codable {
        var ssid: String?
        var password: String?
        var helper: String?
        /// The hotspot's frequency (MHz) as the phone last reported it.
        var mhz: Int?
    }

    private static let storeLock = NSLock()
    private static var store: HotspotFile = loadStore()

    private static var storeURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tandem").appendingPathComponent("hotspot.json")
    }

    private static func loadStore() -> HotspotFile {
        if let d = try? Data(contentsOf: storeURL), let f = try? JSONDecoder().decode(HotspotFile.self, from: d) { return f }
        // Once: bring over what an earlier version kept in the keychain, without asking
        // (unreadable items are dropped; the next adb or switch refills them).
        var f = HotspotFile()
        if let s = keychainNoUI("phone") {
            let parts = s.split(separator: "\n", maxSplits: 1).map(String.init)
            if parts.count == 2 { f.ssid = parts[0]; f.password = parts[1] }
        }
        f.helper = keychainNoUI("helper")
        writeStore(f)
        return f
    }

    private static func writeStore(_ f: HotspotFile) {
        guard let d = try? JSONEncoder().encode(f) else { return }
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: storeURL.path, contents: d, attributes: [.posixPermissions: 0o600])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeURL.path)
    }

    private static func updateStore(_ change: (inout HotspotFile) -> Void) {
        storeLock.lock()
        defer { storeLock.unlock() }
        change(&store)
        writeStore(store)
    }

    private static func keychainNoUI(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Tandem Hotspot",
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private static func keychain(_ account: String) -> String? {
        storeLock.lock()
        defer { storeLock.unlock() }
        return account == "helper" ? store.helper : nil
    }

    private static func setKeychain(_ account: String, _ value: String) {
        if account == "helper" { updateStore { $0.helper = value } }
    }

    private static func saveHotspot(ssid: String, password: String) {
        updateStore {
            $0.ssid = ssid
            $0.password = password
        }
    }

    private static func savedChannel() -> Int? {
        storeLock.lock()
        defer { storeLock.unlock() }
        return store.mhz
    }

    private static func savedHotspot() -> (String, String)? {
        storeLock.lock()
        defer { storeLock.unlock() }
        guard let s = store.ssid, let p = store.password else { return nil }
        return (s, p)
    }

    /// On the phone's hotspot the phone can't discover the Mac, so the Mac dials the phone,
    /// which is the network's gateway. Checks every 3 s while on the hotspot and dials
    /// whenever the link is down (or only on Bluetooth).
    private var dialing = false
    private var movedTo: String?
    private func dialPhone() {
        guard onHotspot, !dialing else { return }
        dialing = true
        func tick() {
            guard onHotspot else {
                dialing = false
                return
            }
            if let gw = hotspotGateway ?? Self.gateway() {
                if hotspotGateway == nil { hotspotGateway = gw }
                if !Phone.shared.connected || Phone.shared.viaBluetooth {
                    log("hotspot: dialling phone at \(gw)")
                    Phone.shared.dial(host: gw)
                } else if Phone.shared.linkHost != gw, movedTo != gw {
                    // The link still looks up on the old network (it may take 15 s to notice
                    // it's gone): move it now, once.
                    movedTo = gw
                    log("hotspot: moving the link to \(gw)")
                    Phone.shared.dial(host: gw, force: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { tick() }
        }
        tick()
    }

    private static func gateway() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/route")
        p.arguments = ["-n", "get", "default"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return out.split(separator: "\n").first { $0.contains("gateway:") }?
            .split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Stops the phone's hotspot (over the link, else adb), takes this Mac off it, and gets
    /// the link back on the usual network.
    private func leaveHotspot() {
        guard Phone.shared.hotspot != .leaving else { return }
        joinGeneration += 1 // stops a join in progress
        Phone.shared.hotspot = .leaving
        push()
        let ssid = hotspotSSID ?? Self.savedHotspot()?.0
        let wasOn = onHotspot
        let serial = Phone.shared.adbSerial
        let adbPath = AdbBridge.shared.adbPath
        askAgain("stop", tries: 3) { [weak self] result in
            guard let self else { return }
            // The answer can be lost as the hotspot goes down; the phone saying it's off counts too.
            let reportedOff = !Phone.shared.state.hotspot
            DispatchQueue.global().async {
                var stopped = result == "off" || (result == nil && reportedOff)
                if !stopped, let serial {
                    stopped = adb(["-s", serial, "shell", "CLASSPATH=/data/local/tmp/tandem-hotspot.jar app_process / TandemHotspot stop"], adbPath: adbPath).out.hasPrefix("off")
                }
                log("hotspot: \(stopped ? "stopped on the phone" : "couldn't stop it on the phone")")
                let dev = Self.wifiDevice()
                if let ssid, wasOn {
                    Self.networksetup("-removepreferredwirelessnetwork", dev, ssid)
                    // Still on it (the phone couldn't be reached)? Cycle Wi-Fi so macOS rejoins a known network.
                    if !stopped || CWWiFiClient.shared().interface()?.ssid() == ssid {
                        Self.networksetup("-setairportpower", dev, "off")
                        Thread.sleep(forTimeInterval: 1)
                        Self.networksetup("-setairportpower", dev, "on")
                    }
                }
                log("hotspot: left")
                DispatchQueue.main.async {
                    self.hotspotSSID = nil
                    self.hotspotGateway = nil
                    self.movedTo = nil
                    self.onHotspot = false
                    Phone.shared.hotspot = .off
                    self.push()
                    if wasOn {
                        // Whatever link ran over the hotspot is dead now (even one to the phone's
                        // home address, routed through it): don't wait 15 s to notice.
                        if !Phone.shared.viaBluetooth { Phone.shared.closeLink() }
                        self.relinkHome()
                    }
                }
            }
        }
    }

    /// After leaving the hotspot: the old link is dead; dial the phone at its usual address
    /// as soon as this Mac has a network again (for up to 30 s; discovery covers the rest).
    private func relinkHome(tries: Int = 30) {
        guard tries > 0, !onHotspot else { return }
        if let gw = Self.gateway(), gw != hotspotGateway, let host = homeHost {
            if !Phone.shared.connected || Phone.shared.linkHost != host {
                Phone.shared.dial(host: host, force: true)
            }
            if Phone.shared.connected, Phone.shared.linkHost == host { return }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.relinkHome(tries: tries - 1) }
    }

    @discardableResult
    private static func networksetup(_ args: String...) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Joins [ssid]: CoreWLAN first (scan for it, then associate; no admin prompt, no
    /// password shown), networksetup as the fallback.
    private static func join(ssid: String, password: String, mhz: Int? = nil, fallback: Bool = false) -> Bool {
        if let iface = CWWiFiClient.shared().interface() {
            if iface.powerOn() == false { try? iface.setPower(true) }
            if iface.ssid() == ssid { return true }
            do {
                let t0 = Date()
                let found: Set<CWNetwork>
                if let mhz {
                    // One channel only; nothing yet just means it isn't beaconing yet.
                    guard let net = channelScan(iface, ssid: ssid, mhz: mhz) else { return false }
                    found = [net]
                } else {
                    found = try iface.scanForNetworks(withName: ssid)
                }
                let scanMs = Int(Date().timeIntervalSince(t0) * 1000)
                if let net = found.first {
                    // The phone's hotspot uses WPA3; its handshake sometimes fails (challenge
                    // failure, -3912), mostly in its first seconds. Try twice, then look again
                    // from the top (networksetup only after 25 s: it takes 15-25 s itself).
                    for attempt in 1 ... 2 {
                        let t1 = Date()
                        do {
                            try iface.associate(to: net, password: password.isEmpty ? nil : password)
                            log("hotspot: scan \(scanMs) ms, found; associated in \(Int(Date().timeIntervalSince(t1) * 1000)) ms (try \(attempt))")
                            return true
                        } catch {
                            log("hotspot: associate try \(attempt) failed (\((error as NSError).code))")
                            Thread.sleep(forTimeInterval: 0.5)
                        }
                    }
                    if !fallback { return false }
                } else {
                    log("hotspot: scan \(scanMs) ms, not seen yet")
                    return false // Not beaconing yet: the caller retries.
                }
            } catch {
                log("hotspot: scan failed (\((error as NSError).code))")
            }
        }
        guard fallback else { return false }
        log("hotspot: trying networksetup")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        p.arguments = ["-setairportnetwork", wifiDevice(), ssid] + (password.isEmpty ? [] : [password])
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        // networksetup prints nothing on success, an error message otherwise.
        return p.terminationStatus == 0 && !out.lowercased().contains("could not") && !out.lowercased().contains("error")
    }

    /// Scans one channel for [ssid] (CoreWLAN's channel-scoped scan, not public API; nil if
    /// it's missing, so the caller falls back to a full scan). ~0.1 s instead of 5-20 s.
    private static func channelScan(_ iface: CWInterface, ssid: String, mhz: Int) -> CWNetwork? {
        let sel = NSSelectorFromString("scanForNetworksWithChannels:ssid:bssid:error:")
        guard iface.responds(to: sel), let imp = class_getMethodImplementation(object_getClass(iface), sel) else { return nil }
        let (number, band): (Int, Int) = mhz < 3000 ? ((mhz - 2407) / 5, 1) : mhz < 5925 ? ((mhz - 5000) / 5, 2) : ((mhz - 5950) / 5, 3)
        let channels = (iface.supportedWLANChannels() ?? []).filter { $0.channelNumber == number && $0.channelBand.rawValue == band }
        guard !channels.isEmpty else { return nil }
        // NSError ** is autoreleasing: an UnsafeMutablePointer here over-released the error
        // (a crash once a scan came back "busy").
        typealias Scan = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, AutoreleasingUnsafeMutablePointer<NSError?>?) -> NSSet?
        return autoreleasepool {
            var error: NSError?
            let found = unsafeBitCast(imp, to: Scan.self)(iface, sel, NSSet(array: Array(channels)), Data(ssid.utf8) as NSData, nil, &error)
            return (found as? Set<CWNetwork>)?.first { $0.ssid == ssid }
        }
    }

    /// The Wi-Fi interface (usually en0).
    private static func wifiDevice() -> String {
        CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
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

private func run(_ path: String, _ args: String...) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    try? p.run()
}
