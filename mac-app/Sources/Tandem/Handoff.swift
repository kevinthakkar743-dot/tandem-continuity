import AppKit
import ApplicationServices
import SwiftUI

/// Handoff. Each side tells the other the page in its frontmost browser and whether
/// someone is using it. The offer appears on the device you pick up, at the moment you
/// switch: sit down at the Mac right after putting the phone down, and the phone's page
/// drops out of the notch. While the phone has a page open, it also sits in the Dock (and
/// Cmd-Tab) as your browser's icon with a phone badge, like Handoff on Apple devices.
final class Handoff: ObservableObject {
    static let shared = Handoff()

    struct Page: Equatable {
        var url: URL
        var title: String?
        var app: String?
        var icon: NSImage?
        var quote: String?
        var time: Int?
        static func == (a: Page, b: Page) -> Bool { a.url == b.url && a.title == b.title && (a.icon == nil) == (b.icon == nil) }
    }

    /// The phone's current page.
    @Published private(set) var fromPhone: Page?
    /// The phone is on a page in an incognito tab. Only this is shown ("Private tab on
    /// <phone>"); the address stays in [privateURL], never shown or logged.
    @Published private(set) var privateFromPhone = false
    private var privateURL: URL?
    /// The phone browser the private page is in ("Chrome", "Brave"…), to open it in the same one.
    @Published private(set) var privateApp: String?
    private var privateOffered: URL?
    @Published private(set) var dockShown = false

    private var phoneActive = false
    private var phoneInactiveSince = Date.distantPast
    private var macActive = true
    private var macActiveSince = Date()
    private var locked = false
    private var displaysAsleep = false
    private var offered: [URL] = []
    private var opened: URL?
    private var lastOpen = Date.distantPast

    /// What this Mac last told the phone.
    private var sent: (url: String?, title: String?) = (nil, nil)
    private var sentApp: String?
    private var sentPlace: (quote: String?, time: Int?) = (nil, nil)
    /// The page in this Mac's private window, last offered to the phone (never logged).
    private var sentPrivate: String?
    /// When this Mac was last on the page it offers: in use, browser in front.
    private var pageSeenAt = Date()
    /// The Mac went idle with the browser in front (the page then stays for [stale], not 2 min).
    private var idleInBrowser = false
    private let ax = DispatchQueue(label: "tandem.handoff.ax")
    private var axEnabled: Set<pid_t> = []

    private static let switchWindow: TimeInterval = 30
    /// Only recent sessions are offered: a page is dropped this long after its device was put
    /// down (and two minutes after leaving the browser while still using the device).
    private static let stale: TimeInterval = 10 * 60
    private static let idleAfter: TimeInterval = 8

    func start() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.tick() }
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.displaysAsleep = true
            self?.tick()
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.displaysAsleep = false
            self?.tick()
        }
        let dn = DistributedNotificationCenter.default()
        dn.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = true
            self?.tick()
        }
        dn.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.locked = false
            self?.tick()
        }
    }

    /// On every new link.
    func sendAll() {
        Devices.shared.broadcast(["t": "presence", "active": macActive])
        sendPage(sent.url, sent.title, app: sentApp, quote: sentPlace.quote, time: sentPlace.time, force: true)
        if sentPrivate != nil { Devices.shared.broadcast(privateMessage) }
    }

    func linkDown() {
        fromPhone = nil
        privateURL = nil
        privateFromPhone = false
        updateDock()
        hidePill()
    }

    // MARK: this Mac

    private func tick() {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let now = idle < Self.idleAfter && !locked && !displaysAsleep
        if now != macActive {
            macActive = now
            if now { macActiveSince = Date() }
            Devices.shared.broadcast(["t": "presence", "active": now])
            log("handoff: mac \(now ? "in use" : "idle")")
            if now { consider() } else {
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                idleInBrowser = front.map { Self.browsers[$0] != nil } ?? false
                if idleInBrowser { pageSeenAt = Date() }
                hidePill()
                notePlace()
            }
        }
        // Offer only a page you were on a moment ago: it goes two minutes after you leave the
        // browser, or ten after you leave the Mac. Measured from when you were last on it, so
        // coming back to the Mac later doesn't bring an old page back for two more minutes.
        if sent.url != nil || sentPrivate != nil {
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            if macActive, let front, Self.browsers[front] != nil || front == Bundle.main.bundleIdentifier {
                pageSeenAt = Date()
            } else if Date().timeIntervalSince(pageSeenAt) > (macActive || !idleInBrowser ? 120 : Self.stale) {
                log("handoff: page no longer recent")
                sendPage(nil, nil)
                sendPrivate(nil)
            }
        }
        // The phone's page leaves the Dock once the phone has been put down for a while.
        if dockShown, !phoneActive, Date().timeIntervalSince(phoneInactiveSince) >= Self.stale { updateDock() }
        guard macActive, Phone.shared.connected else { return }
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return }
        guard let name = Self.browsers[id] else { return }
        pageSeenAt = Date()
        let pid = app.processIdentifier
        if AXIsProcessTrusted() {
            ax.async { [weak self] in
                guard let self, let page = self.readPage(pid: pid, chromium: id != "com.apple.Safari") else { return }
                DispatchQueue.main.async { self.current(page, app: name) }
            }
        } else {
            // Keeping your place needs Accessibility; say so once, ever.
            if !UserDefaults.standard.bool(forKey: "handoff.askedAX") {
                UserDefaults.standard.set(true, forKey: "handoff.askedAX")
                HeadsUp.shared.info("Keep your place on your phone",
                                    "Allow Tandem in Privacy & Security → Accessibility so pages open on your phone where you left off. It's the same permission the trackpad uses.",
                                    action: "Open Settings", run: Trackpad.requestPermission)
            }
            // Without Accessibility, ask the browser itself (one "control Brave" prompt, once).
            ax.async { [weak self] in
                guard let self, let page = self.scriptPage(id) else { return }
                DispatchQueue.main.async { self.current(page, app: name) }
            }
        }
    }

    private var scriptDenied: Set<String> = [] // touched only on the ax queue

    /// The front tab's address and title through the browser's own AppleScript dictionary,
    /// and whether its window is incognito (Chromium's window `mode`, Arc's `incognito`).
    private func scriptPage(_ id: String) -> Read? {
        guard !scriptDenied.contains(id), id != "com.operasoftware.Opera" else { return nil }
        let tab = id == "com.apple.Safari" ? "current tab" : "active tab"
        let title = id == "com.apple.Safari" ? "name" : "title"
        let src = """
        tell application id "\(id)"
            if (count of windows) is 0 then return ""
            set m to ""
            try
                set m to (mode of front window) as text
            end try
            try
                if incognito of front window then set m to "incognito"
            end try
            return (URL of \(tab) of front window) & linefeed & m & linefeed & (\(title) of \(tab) of front window)
        end tell
        """
        var err: NSDictionary?
        let out = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue
        if let err {
            let code = err[NSAppleScript.errorNumber] as? Int ?? 0
            if code == -1743 || code == -1744 { // The user said no (or hasn't been asked and can't be).
                scriptDenied.insert(id)
                log("handoff: not allowed to read \(Self.browsers[id] ?? id) (\(code))")
            }
            return nil
        }
        let parts = (out ?? "").components(separatedBy: "\n")
        guard let first = parts.first, let url = URL(string: first), url.scheme == "http" || url.scheme == "https" else { return nil }
        let isPrivate = parts.count > 1 && parts[1] == "incognito"
        let rest = parts.dropFirst(2).joined(separator: " ")
        return (url, isPrivate || rest.isEmpty ? nil : rest, isPrivate)
    }

    /// A page read from the front browser window.
    typealias Read = (url: URL, title: String?, isPrivate: Bool)

    /// The front page: handed off as usual, or, from a private window, offered only as
    /// "open in incognito" (no title, no place, nothing logged).
    private func current(_ page: Read, app: String) {
        if page.isPrivate {
            sendPage(nil, nil)
            sendPrivate(page.url.absoluteString, app: app)
        } else {
            sendPrivate(nil)
            sendPage(page.url.absoluteString, page.title, app: app)
        }
    }

    private var sentPrivateApp: String?

    private func sendPrivate(_ url: String?, app: String? = nil) {
        guard url != sentPrivate || (url != nil && app != sentPrivateApp) else { return }
        if (url == nil) != (sentPrivate == nil) { log("handoff → \(url == nil ? "no private page" : "private page")") }
        sentPrivate = url
        sentPrivateApp = url == nil ? nil : app
        Devices.shared.broadcast(privateMessage)
    }

    private var privateMessage: [String: Any] {
        var m: [String: Any] = ["t": "handoff_private"]
        if let u = sentPrivate { m["url"] = u }
        if let a = sentPrivateApp { m["app"] = a }
        return m
    }

    private func sendPage(_ url: String?, _ title: String?, app: String? = nil, quote: String? = nil, time: Int? = nil, force: Bool = false) {
        // A new page starts without a place; the same page keeps the one it has.
        let sameURL = url == sent.url
        let place = quote != nil || time != nil ? (quote, time) : (sameURL ? sentPlace : (nil, nil))
        guard force || !sameURL || title != sent.title || place != sentPlace else { return }
        sentPlace = place
        if let app { sentApp = app }
        if url != sent.url { log("handoff → \(url.flatMap { URL(string: $0)?.host } ?? "none")") }
        sent = (url, title)
        var m: [String: Any] = ["t": "handoff"]
        if let url { m["url"] = url }
        if let title { m["title"] = title }
        if let app = app ?? sentApp { m["app"] = app }
        if let q = place.0 { m["quote"] = q }
        if let t = place.1 { m["time"] = t }
        Devices.shared.broadcast(m)
    }

    /// The frontmost browser window's page, through Accessibility (already granted for the
    /// trackpad): the web area's AXURL, and the page title. Chromium builds its tree on request.
    private func readPage(pid: pid_t, chromium: Bool, debug: Bool = false) -> Read? {
        readArea(pid: pid, chromium: chromium, debug: debug).map { ($0.url, $0.isPrivate ? nil : $0.title, $0.isPrivate) }
    }

    private func readArea(pid: pid_t, chromium: Bool, debug: Bool = false) -> (url: URL, title: String?, isPrivate: Bool, app: AXUIElement, area: AXUIElement)? {
        let app = AXUIElementCreateApplication(pid)
        if chromium, !axEnabled.contains(pid) {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            axEnabled.insert(pid)
        }
        guard let window: AXUIElement = attr(app, kAXFocusedWindowAttribute) ?? attr(app, kAXMainWindowAttribute)
            ?? (attr(app, kAXWindowsAttribute) as [AXUIElement]?)?.first else {
            if debug {
                var v: CFTypeRef?
                let err = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v)
                log("handoff probe: no window (trusted \(AXIsProcessTrusted()), AXWindows error \(err.rawValue))")
            }
            return nil
        }
        var queue = [window]
        var visited = 0
        while !queue.isEmpty, visited < 600 {
            let e = queue.removeFirst()
            visited += 1
            if (attr(e, kAXRoleAttribute) as String?) == "AXWebArea" {
                guard let url: URL = attr(e, "AXURL"), url.scheme == "http" || url.scheme == "https" else { continue }
                let title = (attr(e, kAXTitleAttribute) as String?).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (attr(window, kAXTitleAttribute) as String?).map(Self.stripBrowserName)
                return (url, title, isPrivate(window), app, e)
            }
            if let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) { queue += kids }
        }
        if debug { log("handoff probe: no web area after \(visited) elements") }
        return nil
    }

    /// An incognito/private window, from the browser's own chrome around the page (never the
    /// page): a private marker in the window title, or the toolbar's Incognito/Private badge.
    /// A false positive only keeps a page private, so the match is loose.
    private func isPrivate(_ window: AXUIElement) -> Bool {
        if let t: String = attr(window, kAXTitleAttribute),
           ["(Incognito)", "(Private)", "Incognito", "- Private", "Private Browsing", "InPrivate"].contains(where: { t.hasSuffix($0) }) { return true }
        var queue = [window]
        var seen = 0
        while !queue.isEmpty, seen < 300 {
            let e = queue.removeFirst()
            seen += 1
            if (attr(e, kAXRoleAttribute) as String?) == "AXWebArea" { continue }
            for name in [kAXDescriptionAttribute, kAXTitleAttribute] {
                if let s: String = attr(e, name),
                   ["incognito", "private", "private browsing", "inprivate"].contains(s.trimmingCharacters(in: .whitespaces).lowercased()) { return true }
            }
            if let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) { queue += kids }
        }
        return false
    }

    /// Leaving the Mac: note where you are on the page (the line at the top of the window, or
    /// the video time on YouTube) and send it along, so the phone opens it right there.
    private func notePlace() {
        guard AXIsProcessTrusted(), Phone.shared.connected, let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier, let name = Self.browsers[id] else { return }
        let pid = app.processIdentifier
        ax.async { [weak self] in
            guard let self, let page = self.readArea(pid: pid, chromium: id != "com.apple.Safari"), !page.isPrivate else { return }
            let host = page.url.host ?? ""
            let youtube = host.hasSuffix("youtube.com") || host == "youtu.be"
            let quote = youtube ? nil : self.lineAtTop(app: page.app, area: page.area)
            let time = youtube ? self.videoTime(page.area) : nil
            DispatchQueue.main.async {
                log("handoff: place \(time.map { "\($0)s" } ?? (quote == nil ? "none" : "line"))")
                self.sendPage(page.url.absoluteString, page.title, app: name, quote: quote, time: time)
            }
        }
    }

    /// Hit-tests a few points near the top of the page for a line of text.
    private func lineAtTop(app: AXUIElement, area: AXUIElement) -> String? {
        guard let origin = point(area), let size = size(area) else { return nil }
        for dy in [50.0, 100, 160, 230, 310] {
            for fx in [0.5, 0.35, 0.65] {
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(app, Float(origin.x + size.width * fx), Float(origin.y + dy), &hit) == .success,
                      var e = hit else { continue }
                for _ in 0 ..< 3 {
                    if (attr(e, kAXRoleAttribute) as String?) == "AXStaticText",
                       let t = (attr(e, kAXValueAttribute) as String?)?.trimmingCharacters(in: .whitespacesAndNewlines), t.count >= 30 {
                        return Self.phrase(t)
                    }
                    guard let parent: AXUIElement = attr(e, kAXParentAttribute) else { break }
                    e = parent
                }
            }
        }
        return nil
    }

    /// YouTube's seek slider holds the current time in seconds.
    private func videoTime(_ area: AXUIElement) -> Int? {
        var queue = [area]
        var seen = 0
        while !queue.isEmpty, seen < 6000 {
            let e = queue.removeFirst()
            seen += 1
            if (attr(e, kAXRoleAttribute) as String?) == "AXSlider" {
                let label = ((attr(e, kAXDescriptionAttribute) as String?) ?? "") + ((attr(e, kAXTitleAttribute) as String?) ?? "")
                if label.localizedCaseInsensitiveContains("seek"), let v: NSNumber = attr(e, kAXValueAttribute) {
                    return v.intValue > 2 ? v.intValue : nil
                }
            }
            if let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) { queue += kids }
        }
        return nil
    }

    private func point(_ e: AXUIElement) -> CGPoint? {
        guard let v: AXValue = attrValue(e, kAXPositionAttribute) else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v, .cgPoint, &p) ? p : nil
    }

    private func size(_ e: AXUIElement) -> CGSize? {
        guard let v: AXValue = attrValue(e, kAXSizeAttribute) else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v, .cgSize, &s) ? s : nil
    }

    private func attrValue(_ e: AXUIElement, _ name: String) -> AXValue? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        return (v as! AXValue)
    }

    /// The first eight words, without trailing punctuation: enough to be unique, short enough to match.
    static func phrase(_ text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
        return String(words.reversed().drop { !$0.isLetter && !$0.isNumber }.reversed())
    }

    /// The page's address at your place: YouTube's t= for videos, a text fragment otherwise.
    static func placed(_ p: Page) -> URL {
        let host = p.url.host ?? ""
        if host.hasSuffix("youtube.com") || host == "youtu.be" {
            guard let t = p.time, var c = URLComponents(url: p.url, resolvingAgainstBaseURL: false) else { return p.url }
            c.queryItems = (c.queryItems ?? []).filter { $0.name != "t" } + [URLQueryItem(name: "t", value: "\(t)s")]
            return c.url ?? p.url
        }
        guard let q = p.quote, !q.isEmpty,
              let enc = q.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")) else { return p.url }
        let base = p.url.absoluteString.split(separator: "#", maxSplits: 1).first.map(String.init) ?? p.url.absoluteString
        return URL(string: base + "#:~:text=" + enc) ?? p.url
    }

    private func attr<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    private static func stripBrowserName(_ s: String) -> String {
        for suffix in [" - Brave", " - Google Chrome", " - Microsoft Edge", " - Vivaldi", " - Opera", " — Arc"] where s.hasSuffix(suffix) {
            return String(s.dropLast(suffix.count))
        }
        return s
    }

    static let browsers = [
        "com.brave.Browser": "Brave", "com.brave.Browser.beta": "Brave Beta", "com.google.Chrome": "Chrome",
        "com.google.Chrome.canary": "Chrome Canary", "com.microsoft.edgemac": "Edge", "company.thebrowser.Browser": "Arc",
        "com.vivaldi.Vivaldi": "Vivaldi", "com.operasoftware.Opera": "Opera", "com.apple.Safari": "Safari",
    ]

    // MARK: the phone

    func phonePage(_ m: [String: Any]) {
        guard let s = m["url"] as? String, let url = URL(string: s) else {
            fromPhone = nil
            updateDock()
            return
        }
        log("handoff ← \(url.host ?? "?") (\(m["app"] as? String ?? "?"))")
        let sameHost = fromPhone?.url.host == url.host
        fromPhone = Page(url: url, title: m["title"] as? String, app: m["app"] as? String, icon: sameHost ? fromPhone?.icon : nil,
                         quote: m["quote"] as? String, time: m["time"] as? Int)
        if let q = m["quote"] as? String { log("handoff ← place: \"\(q.prefix(24))…\"") }
        if let t = m["time"] as? Int { log("handoff ← place: \(t)s") }
        updateDock()
        if let q = Self.videoSearch(url) { resolveVideo(url, query: q) }
        if fromPhone?.title == nil { fetchTitle(url) }
        if fromPhone?.icon == nil { fetchIcon(url) }
    }

    /// The phone's YouTube app said only what's playing (title and channel), as a search:
    /// the search terms, to look up the video itself.
    private static func videoSearch(_ url: URL) -> String? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let host = (c.host ?? "").replacingOccurrences(of: "www.", with: "")
        if host == "youtube.com", c.path == "/results" { return c.queryItems?.first { $0.name == "search_query" }?.value }
        if host == "music.youtube.com", c.path == "/search" { return c.queryItems?.first { $0.name == "q" }?.value }
        return nil
    }

    /// Turns the search into the video: the first result's id (title + channel finds it).
    private func resolveVideo(_ url: URL, query: String) {
        var c = URLComponents(string: "https://www.youtube.com/results")!
        c.queryItems = [URLQueryItem(name: "search_query", value: query)]
        var req = URLRequest(url: c.url!, timeoutInterval: 6)
        req.setValue("Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let data, let html = String(data: data, encoding: .utf8),
                  let r = html.range(of: "\"videoId\":\"[A-Za-z0-9_-]{11}\"", options: .regularExpression) else { return }
            let id = html[r].dropFirst(11).dropLast()
            let music = url.host == "music.youtube.com"
            guard let video = URL(string: "https://\(music ? "music" : "www").youtube.com/watch?v=\(id)") else { return }
            DispatchQueue.main.async {
                guard let self, self.fromPhone?.url == url else { return }
                log("handoff ← found the video")
                self.fromPhone?.url = video
            }
        }.resume()
    }

    /// The phone is on a page in an incognito tab (url nil: not any more). Never logged or shown.
    func phonePrivate(_ m: [String: Any]) {
        guard let s = m["url"] as? String, let url = URL(string: s), url.scheme == "http" || url.scheme == "https" else {
            if privateURL != nil { log("handoff ← no private page") }
            privateURL = nil
            privateApp = nil
            privateFromPhone = false
            if PillState.shared.open, fromPhone == nil { hidePill() }
            return
        }
        if privateURL == nil { log("handoff ← private page") }
        privateURL = url
        privateApp = m["app"] as? String
        privateFromPhone = true
    }

    func phonePresence(_ active: Bool) {
        log("handoff: phone \(active ? "in use" : "put down")")
        if !active, phoneActive { phoneInactiveSince = Date() }
        phoneActive = active
        if !active { consider() }
        updateDock()
    }

    /// You just switched from the phone to this Mac: offer what was on the phone.
    private func consider() {
        guard macActive, !phoneActive,
              Date().timeIntervalSince(macActiveSince) < Self.switchWindow,
              Date().timeIntervalSince(phoneInactiveSince) < Self.stale else { return }
        if fromPhone == nil, let u = privateURL, u != privateOffered {
            // Quietly: the card says only that there's a private tab.
            privateOffered = u
            log("handoff: offering the phone's private page")
            PillState.shared.show()
            HeadsUp.shared.present()
            return
        }
        guard let p = fromPhone, !offered.contains(p.url) else { return }
        offered.append(p.url)
        if offered.count > 50 { offered.removeFirst() }
        showPill()
    }

    func open() {
        guard let p = fromPhone, Date().timeIntervalSince(lastOpen) > 1.5 else { return }
        lastOpen = Date()
        opened = p.url
        offered.append(p.url)
        log("handoff: open \(p.url.host ?? "?")")
        NSWorkspace.shared.open(Self.placed(p))
        hidePill()
        updateDock()
    }

    /// Opens the phone's private page in a private window of this Mac's browser.
    func openPrivate() {
        guard let url = privateURL, Date().timeIntervalSince(lastOpen) > 1.5 else { return }
        lastOpen = Date()
        privateOffered = url
        hidePill()
        guard let browser = Self.privateBrowser(like: privateApp) else {
            log("handoff: no browser for a private window")
            HeadsUp.shared.info("No private browser", "Install Chrome, Brave, Edge or Firefox to open private tabs from your phone.", action: nil, run: nil)
            return
        }
        log("handoff: open private page in \(browser.lastPathComponent)")
        let cfg = NSWorkspace.OpenConfiguration()
        // A second instance hands its command line to the running browser, which opens the
        // page in a private window (or starts with only that window).
        cfg.createsNewApplicationInstance = true
        cfg.arguments = [Bundle(url: browser)?.bundleIdentifier == "org.mozilla.firefox" ? "--private-window" : "--incognito", url.absoluteString]
        NSWorkspace.shared.openApplication(at: browser, configuration: cfg) { _, err in
            if let err { log("handoff: private open failed (\((err as NSError).code))") }
        }
    }

    /// The browser the page was in on the phone (Chrome → Chrome, Brave → Brave) when it's
    /// here; else the default browser if it takes a private-window flag, else one that does.
    private static func privateBrowser(like app: String?) -> URL? {
        let ws = NSWorkspace.shared
        let name = app?.lowercased() ?? ""
        let same = name.hasPrefix("chrome") ? ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary"]
            : name.hasPrefix("brave") ? ["com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly"]
            : name.hasPrefix("edge") ? ["com.microsoft.edgemac"]
            : name.hasPrefix("vivaldi") ? ["com.vivaldi.Vivaldi"]
            : name.hasPrefix("firefox") ? ["org.mozilla.firefox"] : []
        if let match = same.lazy.compactMap({ ws.urlForApplication(withBundleIdentifier: $0) }).first { return match }
        let flagged = ["com.brave.Browser", "com.google.Chrome", "com.microsoft.edgemac", "com.vivaldi.Vivaldi",
                       "com.brave.Browser.beta", "com.google.Chrome.canary", "org.mozilla.firefox"]
        if let def = ws.urlForApplication(toOpen: URL(string: "https://example.com")!),
           let id = Bundle(url: def)?.bundleIdentifier, flagged.contains(id) { return def }
        return flagged.lazy.compactMap { ws.urlForApplication(withBundleIdentifier: $0) }.first
    }

    /// What the private offer's button says, in the words of the browser it opens in.
    var privateAction: String {
        let id = Self.privateBrowser(like: privateApp).flatMap { Bundle(url: $0)?.bundleIdentifier } ?? ""
        return id.hasPrefix("com.google.Chrome") || id == "com.vivaldi.Vivaldi" ? "Open in Incognito"
            : id == "com.microsoft.edgemac" ? "Open InPrivate" : "Open in Private Window"
    }

    // MARK: Dock

    /// The phone's page sits in the Dock while it's fresh: your browser's icon with a phone badge.
    private func updateDock() {
        let show = fromPhone != nil && fromPhone?.url != opened && (phoneActive || Date().timeIntervalSince(phoneInactiveSince) < Self.stale)
        guard show != dockShown || show else { return }
        if show {
            NSApp.applicationIconImage = dockIcon()
            if !dockShown { NSApp.setActivationPolicy(.regular) }
        } else {
            NSApp.setActivationPolicy(.accessory)
            NSApp.applicationIconImage = nil
        }
        dockShown = show
    }

    /// Dock click or Cmd-Tab onto the Handoff icon (with no Tandem window coming forward).
    func activatedFromDock() -> Bool {
        guard dockShown, fromPhone != nil else { return false }
        open()
        return true
    }

    private func dockIcon() -> NSImage {
        let size = NSSize(width: 512, height: 512)
        let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
            .map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(named: NSImage.applicationIconName)!
        return NSImage(size: size, flipped: false) { rect in
            browser.draw(in: rect.insetBy(dx: 20, dy: 20))
            // Phone badge, bottom right.
            let badge = NSRect(x: rect.maxX - 230, y: 14, width: 216, height: 216)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: badge).fill()
            NSColor(Palette.shared.primary).setFill()
            NSBezierPath(ovalIn: badge.insetBy(dx: 10, dy: 10)).fill()
            if let phone = NSImage(systemSymbolName: "smartphone", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 110, weight: .semibold).applying(.init(paletteColors: [.white]))) {
                let s = phone.size
                phone.draw(in: NSRect(x: badge.midX - s.width / 2, y: badge.midY - s.height / 2, width: s.width, height: s.height))
            }
            return true
        }
    }

    // MARK: pill

    /// Diagnostic (tandem-mac://handoff): read every running browser's page through Accessibility.
    func probe() {
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, let name = Self.browsers[id] else { continue }
            ax.async { [weak self] in
                let page = self?.readPage(pid: app.processIdentifier, chromium: id != "com.apple.Safari", debug: true)
                log("handoff probe: \(name) → \(page.map { $0.isPrivate ? "a private window" : "\($0.url.host ?? "?") “\($0.title ?? "")”" } ?? "nothing")")
            }
            if !AXIsProcessTrusted() {
                ax.async { [weak self] in
                    let page = self?.scriptPage(id)
                    log("handoff probe (AppleScript): \(name) → \(page.map { $0.isPrivate ? "a private window" : "\($0.url.host ?? "?") “\($0.title ?? "")”" } ?? "nothing")")
                }
            }
        }
    }

    /// Diagnostic (tandem-mac://handoff?test): show the pill for the phone's page, and hand the
    /// phone a sample page as if this Mac had just been put down.
    func test() {
        if fromPhone == nil { phonePage(["url": "https://en.wikipedia.org/wiki/Handoff", "app": "Chrome"]) }
        showPill()
        Phone.shared.send(["t": "handoff", "url": "https://en.wikipedia.org/wiki/Continuity_(Apple)", "title": "Continuity (Apple) - Wikipedia", "app": "Brave"])
        Phone.shared.send(["t": "presence", "active": false])
    }

    /// Diagnostic (tandem-mac://handoff?private, ?private-chrome): hand the phone a sample
    /// private page, as if this Mac had just been put down on a Brave (Chrome) private window.
    func testPrivate(app: String) {
        Phone.shared.send(["t": "handoff", "app": app])
        Phone.shared.send(["t": "handoff_private", "url": "https://example.com/", "app": app])
        Phone.shared.send(["t": "presence", "active": false])
    }

    private func showPill() {
        log("handoff: offering \(fromPhone?.url.host ?? "?") from the phone")
        PillState.shared.show()
        HeadsUp.shared.present()
        NSSound(named: "Morse")?.play()
    }

    private func hidePill() {
        guard PillState.shared.open else { return }
        PillState.shared.hide { HeadsUp.shared.settle() }
    }

    func dismissPill() { hidePill() }

    // MARK: title / icon

    private func fetchTitle(_ url: URL) {
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let data, let html = String(data: data.prefix(300_000), encoding: .utf8) ?? String(data: data.prefix(300_000), encoding: .isoLatin1),
                  let r = html.range(of: "<title[^>]*>([^<]*)</title>", options: [.regularExpression, .caseInsensitive]) else { return }
            let raw = html[r].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let title = Self.decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, self.fromPhone?.url == url else { return }
                self.fromPhone?.title = title
            }
        }.resume()
    }

    private func fetchIcon(_ url: URL) {
        guard let scheme = url.scheme, let host = url.host, let ico = URL(string: "\(scheme)://\(host)/favicon.ico") else { return }
        URLSession.shared.dataTask(with: URLRequest(url: ico, timeoutInterval: 5)) { [weak self] data, resp, _ in
            guard let data, (resp as? HTTPURLResponse)?.statusCode == 200, let img = NSImage(data: data), img.isValid else { return }
            DispatchQueue.main.async {
                guard let self, self.fromPhone?.url.host == host else { return }
                self.fromPhone?.icon = img
            }
        }.resume()
    }

    private static func decodeEntities(_ s: String) -> String {
        var out = s
        for (k, v) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&nbsp;": " ", "&ndash;": "–", "&mdash;": "—"] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out
    }
}

/// Drives the pill's notch-to-card morph and its auto-dismiss.
final class PillState: ObservableObject {
    static let shared = PillState()
    @Published var open = false
    @Published var hovering = false
    private var hideWork: DispatchWorkItem?

    func show() {
        withAnimation(.m3Bouncy) { open = true }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        schedule()
    }

    func schedule() {
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.hovering else { self?.schedule(); return }
            Handoff.shared.dismissPill()
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: w)
    }

    func hide(_ done: @escaping () -> Void) {
        hideWork?.cancel()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) { open = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { if !self.open { done() } }
    }
}

/// "Continue from <phone>": a card at the top of the notification stack. Click to open it here.
struct HandoffCard: View {
    @ObservedObject var h = Handoff.shared
    @ObservedObject var s = PillState.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        if s.open, h.fromPhone == nil, h.privateFromPhone {
            HStack(spacing: 12) {
                PrivateBadge()
                Text("Private tab on \(phone.name)")
                    .font(.gs(14, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                Spacer(minLength: 0)
                Button(h.privateAction) { h.openPrivate() }.buttonStyle(FilledButton(tonal: true))
            }
            .padding(12)
            .glass(26)
            .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
            .onHover { s.hovering = $0 }
            .transition(.move(edge: .trailing).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
        } else if s.open, let page = h.fromPhone {
            HStack(spacing: 12) {
                SiteBadge(icon: page.icon)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Continue from \(phone.name)" + (page.app.map { " · \($0)" } ?? ""))
                        .font(.gs(12)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
                    Text(page.title ?? page.url.host ?? page.url.absoluteString)
                        .font(.gs(15, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button("Open") { h.open() }.buttonStyle(FilledButton(tonal: false))
            }
            .padding(12)
            .glass(26)
            .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
            .contentShape(Rectangle())
            .onTapGesture { h.open() }
            .onHover { s.hovering = $0 }
            .transition(.move(edge: .trailing).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
        }
    }
}

/// A private tab's badge: no favicon, nothing about the page.
struct PrivateBadge: View {
    @ObservedObject var p = Palette.shared

    var body: some View {
        ZStack {
            MShape.cookie9.shape.fill(p.cardHigh)
            Image(systemName: "eyeglasses").font(.system(size: 16, weight: .semibold)).foregroundStyle(p.onSurfaceVariant)
        }
        .frame(width: 42, height: 42)
    }
}

/// The site's favicon in a cookie, or the phone glyph.
struct SiteBadge: View {
    var icon: NSImage?
    @ObservedObject var p = Palette.shared

    var body: some View {
        ZStack {
            MShape.cookie9.shape.fill(p.primaryContainer)
            if let icon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 22, height: 22)
            } else {
                Image(systemName: "smartphone").font(.system(size: 17, weight: .semibold)).foregroundStyle(p.onPrimaryContainer)
            }
        }
        .frame(width: 42, height: 42)
    }
}
