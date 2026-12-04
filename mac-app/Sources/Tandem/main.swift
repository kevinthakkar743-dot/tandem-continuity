import AppKit
import SwiftUI

/// Tandem for Mac: lives in the menu bar and on the desktop, like part of the system.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var shade: Floating?
    private var setup: Floating?
    private var sheet: Floating?
    private let apk = ApkServer()
    private var outsideClick: Any?

    func applicationDidFinishLaunching(_ n: Notification) {
        Fonts.register()
        _ = Palette.shared
        NSApp.servicesProvider = self
        Handoff.shared.start()
        NSUpdateDynamicServices()
        if CommandLine.arguments.contains("--state") {
            let b = MacState.battery()
            print("battery=\(b.map { "\($0.level)% charging=\($0.charging)" } ?? "none") brightness=\(MacState.brightness().map { String(format: "%.2f", $0) } ?? "n/a") volume=\(MacState.volume() ?? -1) muted=\(MacState.muted() ?? false)")
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            MainActor.assumeIsolated { Snapshot.run(to: CommandLine.arguments[i + 1]) }
            exit(0)
        }
        LoginItem.install()

        let phone = Phone.shared
        phone.onConnected = { [weak self] in self?.showConnectSheet() }
        phone.onHeadsUp = { HeadsUp.shared.show($0) }
        phone.onInfo = { title, text, action, run in HeadsUp.shared.info(title, text, action: action, run: run) }
        Devices.shared.start()
        MacState.shared.start()
        BleBackup.shared.start()
        AgentApprovals.shared.start()
        NotchIsland.shared.start()
        apk.start()
        AdbBridge.shared.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "smartphone", accessibilityDescription: "Tandem")
            b.imagePosition = .imageLeading
            b.target = self
            b.action = #selector(statusClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        // Battery next to the icon, like a system status item.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.updateStatusTitle() }

        if Widgets.shared.enabled { Widgets.shared.show() }
        NotificationCenter.default.addObserver(forName: .closeShade, object: nil, queue: .main) { [weak self] _ in self?.closeShade() }
        if phone.linkState == .unpaired { openSetup() }
    }

    private func updateStatusTitle() {
        let p = Phone.shared
        statusItem.button?.title = p.connected ? p.battery.map { " \($0)%" } ?? "" : ""
        statusItem.button?.appearsDisabled = !p.connected
    }

    @objc private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.addItem(withTitle: "Open Tandem", action: #selector(openWindowAction), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Set up / pair a phone…", action: #selector(openSetupAction), keyEquivalent: "").target = self
            let w = menu.addItem(withTitle: "Show desktop widgets", action: #selector(toggleWidgets), keyEquivalent: "")
            w.target = self
            w.state = Widgets.shared.enabled ? .on : .off
            let ni = menu.addItem(withTitle: "Show in notch", action: #selector(toggleNotch), keyEquivalent: "")
            ni.target = self
            ni.state = NotchIsland.enabled ? .on : .off
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Tandem", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        toggleShade()
    }

    @objc private func openSetupAction() { openSetup() }

    /// Finder's right-click "Send to Phone" (an NSServices entry in Info.plist).
    @objc func sendToPhone(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return }
        log("service: send to phone (\(urls.count) item\(urls.count == 1 ? "" : "s"))")
        // Folders go as their files.
        var files: [URL] = []
        for case let u? in urls.map({ ($0 as NSURL).filePathURL }) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue,
               let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                for case let f as URL in e where (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { files.append(f) }
            } else {
                files.append(u)
            }
        }
        Phone.shared.sendFiles(files)
    }
    @objc private func openWindowAction() { closeShade(); TandemWindow.shared.show() }

    func openSetupFromWindow() { openSetup() }
    @objc private func toggleWidgets() { Widgets.shared.enabled.toggle() }
    @objc private func toggleNotch() { NotchIsland.enabled.toggle() }

    /// Cmd-Tab onto the Handoff Dock icon: open the phone's page, unless a Tandem window came forward.
    func applicationDidBecomeActive(_ n: Notification) {
        guard Handoff.shared.dockShown else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard NSApp.isActive, NSApp.keyWindow == nil, NSEvent.pressedMouseButtons == 0 else { return }
            _ = Handoff.shared.activatedFromDock()
        }
    }

    /// "Open with Tandem" / files dropped on the app icon go to the phone.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if Handoff.shared.activatedFromDock() { return false }
        TandemWindow.shared.show()
        return false
    }

    /// `tandem-mac://mirror|find|setup|open` (for Shortcuts, Raycast…) triggers actions.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "tandem-mac" {
            switch url.host {
            case "mirror": Phone.shared.startMirror()
            case "find": Phone.shared.toggleRing()
            case "setup": openSetup()
            case "open": TandemWindow.shared.show()
            case "files": TandemWindow.shared.show(.phoneFiles)
            case "ble": BleBackup.shared.probe()
            case "handsfree":
                switch url.query {
                case "connect": HandsFree.shared.connect {}
                case "release": HandsFree.shared.release()
                default: HandsFree.shared.setUp()
                }
            case "handoff": url.query == "open-private" ? Handoff.shared.openPrivate() : url.query == "test" ? Handoff.shared.test() : url.query?.hasPrefix("private") == true ? Handoff.shared.testPrivate(app: url.query == "private-chrome" ? "Chrome" : "Brave") : Handoff.shared.probe()
            case "hotspot":
                let on = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "on" }?.value != "0"
                MacState.shared.hotspot(on: on)
            default: break
            }
        }
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { Phone.shared.sendFiles(files) }
    }

    private func toggleShade() {
        if let s = shade, s.isVisible {
            closeShade()
            return
        }
        let s = shade ?? Floating(ShadeView(openSetup: { [weak self] in
            self?.closeShade()
            self?.openSetup()
        }), level: .statusBar)
        if shade == nil { s.pin(topRight) }
        shade = s
        s.alphaValue = 0
        s.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            s.animator().alphaValue = 1
        }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.closeShade() }
    }

    private func closeShade() {
        if let m = outsideClick { NSEvent.removeMonitor(m) }
        outsideClick = nil
        guard let s = shade else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            s.animator().alphaValue = 0
        }, completionHandler: { s.orderOut(nil) })
    }

    private func openSetup() {
        if setup == nil {
            let w = Floating(SetupView(apkURL: apk.url, close: { [weak self] in self?.setup?.orderOut(nil) }), level: .floating)
            w.isMovableByWindowBackground = true
            setup = w
        }
        setup?.center()
        setup?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showConnectSheet() {
        setup?.orderOut(nil)
        ConnectMoment.shared.show()
    }
}

/// Opens Tandem at login with a per-user LaunchAgent (works for an unsigned app).
enum LoginItem {
    static func install() {
        let agents = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        try? FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": "com.tandem.mac",
            "ProgramArguments": ["/usr/bin/open", "-a", Bundle.main.bundlePath],
            "RunAtLoad": true,
        ]
        let url = agents.appendingPathComponent("com.tandem.mac.plist")
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            if (try? Data(contentsOf: url)) != data { try? data.write(to: url) }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
