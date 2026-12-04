import AppKit
import ApplicationServices
import Foundation
import Network

/// Mac agent approvals on the phone (PLAN.md v1.13).
/// Two complementary paths:
/// 1. Local loopback HTTP API (`127.0.0.1:47810/approve`) for Claude Code, Codex, Groq,
///    Antigravity, or custom CLI hooks (authenticated with `approval.token`, 0600).
/// 2. Zero-config macOS Accessibility UI watcher that detects approval button pairs
///    (Allow/Approve/Run + Deny/Reject/Cancel) in Antigravity, Claude, Codex, Groq, Cursor,
///    and terminal windows, and clicks the matching AXButton when the user taps on Android.
final class AgentApprovals: ObservableObject {
    static let shared = AgentApprovals()
    static let port: UInt16 = 47810

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: "approvals.enabled") as? Bool ?? true
    }

    private let queue = DispatchQueue(label: "tandem.approvals", qos: .utility)
    private var listener: NWListener?
    private var timer: Timer?

    /// Bearer token stored at `~/Library/Application Support/Tandem/approval.token` (0600).
    let token: String

    private enum PendingSource {
        case http(conn: NWConnection, claudeFormat: Bool, timeoutWork: DispatchWorkItem)
        case ui(signature: String, allowButton: AXUIElement, denyButton: AXUIElement)
    }

    private struct Pending {
        let id: String
        let agent: String
        let source: PendingSource
    }

    private var pending: [String: Pending] = [:]
    /// Signatures of UI prompts currently live or recently answered so we don't re-send them.
    private var activeSignatures: [String: String] = [:] // signature -> id
    private var suppressedSignatures: [String: Date] = [:]

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tandem")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("approval.token")
        if let existing = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= 32
        {
            token = existing
        } else {
            let fresh = (0 ..< 32).map { _ in String(format: "%02x", UInt8.random(in: 0 ... 255)) }.joined()
            token = fresh
            try? fresh.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    func start() {
        startHttpServer()
        DispatchQueue.main.async {
            self.timer?.invalidate()
            self.timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
                self?.scanTick()
            }
        }
    }

    /// Ready-to-use hook command for Claude Code / Codex / Groq / CLI scripts.
    var hookCommand: String {
        let tokenPath = "~/Library/Application Support/Tandem/approval.token"
        return "curl -sS -X POST -H \"Authorization: Bearer $(cat \"\(tokenPath)\")\" -H \"Content-Type: application/json\" --data-binary @- \"http://127.0.0.1:\(Self.port)/approve?format=claude\""
    }

    /// Called on main thread when the phone replies Approve or Deny.
    func handleReply(_ m: [String: Any]) {
        guard let id = m["id"] as? String, let approved = m["approved"] as? Bool else { return }
        guard let item = pending.removeValue(forKey: id) else { return }
        log("approvals: \(item.agent) → \(approved ? "approved" : "denied") from phone")
        // Dismiss on any other connected phones.
        broadcast(["t": "agent_approval_dismiss", "id": id])
        switch item.source {
        case let .http(conn, claudeFormat, timeoutWork):
            timeoutWork.cancel()
            sendHttpDecision(conn: conn, approved: approved, timedOut: false, claudeFormat: claudeFormat)
        case let .ui(signature, allowButton, denyButton):
            activeSignatures.removeValue(forKey: signature)
            suppressedSignatures[signature] = Date()
            let target = approved ? allowButton : denyButton
            queue.async {
                let err = AXUIElementPerformAction(target, kAXPressAction as CFString)
                if err != .success {
                    log("approvals: AXPress failed (\(err.rawValue))")
                }
            }
        }
    }

    private func broadcast(_ msg: [String: Any]) {
        let phones = Devices.shared.all.isEmpty ? [Phone.shared] : Devices.shared.all
        for p in phones where p.connected {
            p.send(msg)
        }
    }

    private var anyPhoneConnected: Bool {
        Phone.shared.connected || Devices.shared.all.contains(where: \.connected)
    }

    // MARK: - 1. Loopback HTTP Hook API (127.0.0.1:47810)

    private func startHttpServer() {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!)
        guard let l = try? NWListener(using: params) else {
            log("approvals: couldn't bind 127.0.0.1:\(Self.port)")
            return
        }
        l.newConnectionHandler = { [weak self] conn in
            self?.handleHttpConnection(conn)
        }
        l.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.startHttpServer() }
            }
        }
        l.start(queue: queue)
        listener = l
    }

    private func handleHttpConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        readHttpRequest(conn: conn, buffer: Data())
    }

    private func readHttpRequest(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let headData = buf[..<range.lowerBound]
                let headStr = String(decoding: headData, as: UTF8.self)
                let contentLen = Self.headerValue(headStr, name: "content-length").flatMap(Int.init) ?? 0
                let bodyStart = range.upperBound
                let body = buf[bodyStart...]
                if body.count >= contentLen || isComplete || error != nil {
                    self.processHttpRequest(conn: conn, head: headStr, body: Data(body.prefix(max(contentLen, body.count))))
                    return
                }
            }
            if isComplete || error != nil || buf.count > 262_144 {
                self.sendHttpJson(conn: conn, status: "400 Bad Request", body: ["error": "bad_request"])
                return
            }
            self.readHttpRequest(conn: conn, buffer: buf)
        }
    }

    private func processHttpRequest(conn: NWConnection, head: String, body: Data) {
        let firstLine = head.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendHttpJson(conn: conn, status: "400 Bad Request", body: ["error": "bad_request"])
            return
        }
        let method = String(parts[0])
        let path = String(parts[1])

        // Authenticate via Bearer or X-Tandem-Token header.
        let auth = Self.headerValue(head, name: "authorization") ?? ""
        let xtok = Self.headerValue(head, name: "x-tandem-token") ?? ""
        let supplied = auth.hasPrefix("Bearer ") ? String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces) : xtok.trimmingCharacters(in: .whitespaces)
        guard supplied == token else {
            sendHttpJson(conn: conn, status: "401 Unauthorized", body: ["error": "unauthorized"])
            return
        }

        if method == "GET", path.hasPrefix("/health") {
            DispatchQueue.main.async {
                self.sendHttpJson(conn: conn, status: "200 OK", body: ["ok": true, "connected": self.anyPhoneConnected])
            }
            return
        }

        guard method == "POST", path.hasPrefix("/approve") else {
            sendHttpJson(conn: conn, status: "404 Not Found", body: ["error": "not_found"])
            return
        }

        let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        let claudeFormat = path.contains("format=claude") || json["hook_event_name"] != nil
        let agent = (json["agent"] as? String)
            ?? (json["hook_event_name"] != nil ? "Claude" : "Agent")
        let toolName = json["tool_name"] as? String
        let toolInput = json["tool_input"] as? [String: Any]
        let title = (json["title"] as? String)
            ?? toolName.map { "Allow \($0)?" }
            ?? "Approval requested"
        let detail = (json["detail"] as? String)
            ?? (toolInput?["command"] as? String)
            ?? (toolInput?["description"] as? String)
            ?? (toolInput?["file_path"] as? String)
            ?? (toolInput?["path"] as? String)
            ?? (json["message"] as? String)
            ?? ""
        let allowLabel = (json["allow"] as? String) ?? "Approve"
        let denyLabel = (json["deny"] as? String) ?? "Deny"
        let timeoutSec = min(max((json["timeout"] as? Double) ?? 120, 5), 300)

        DispatchQueue.main.async {
            guard Self.enabled, self.anyPhoneConnected else {
                self.sendHttpJson(conn: conn, status: "503 Service Unavailable", body: ["decision": "unavailable"])
                return
            }
            let id = "http-\(UUID().uuidString.prefix(8))"
            let work = DispatchWorkItem { [weak self] in
                guard let self, let item = self.pending.removeValue(forKey: id) else { return }
                self.broadcast(["t": "agent_approval_dismiss", "id": id])
                if case let .http(c, cf, _) = item.source {
                    self.sendHttpDecision(conn: c, approved: false, timedOut: true, claudeFormat: cf)
                }
            }
            self.pending[id] = Pending(id: id, agent: agent, source: .http(conn: conn, claudeFormat: claudeFormat, timeoutWork: work))
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSec, execute: work)
            log("approvals: \(agent) hook → phone (\(title))")
            self.broadcast([
                "t": "agent_approval",
                "id": id,
                "agent": agent,
                "title": String(title.prefix(120)),
                "detail": String(detail.prefix(400)),
                "allowLabel": allowLabel,
                "denyLabel": denyLabel,
            ])
        }
    }

    private func sendHttpDecision(conn: NWConnection, approved: Bool, timedOut: Bool, claudeFormat: Bool) {
        if claudeFormat {
            if timedOut {
                sendHttpJson(conn: conn, status: "200 OK", body: [:])
            } else {
                sendHttpJson(conn: conn, status: "200 OK", body: [
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": ["behavior": approved ? "allow" : "deny"],
                    ],
                ])
            }
        } else {
            let decision = timedOut ? "timeout" : (approved ? "allow" : "deny")
            sendHttpJson(conn: conn, status: "200 OK", body: ["decision": decision])
        }
    }

    private func sendHttpJson(conn: NWConnection, status: String, body: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in conn.cancel() })
    }

    private static func headerValue(_ head: String, name: String) -> String? {
        let needle = name.lowercased() + ":"
        for line in head.split(separator: "\r\n").dropFirst() {
            if line.lowercased().hasPrefix(needle) {
                return line.dropFirst(needle.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // MARK: - 2. Zero-Config Accessibility UI Watcher

    private struct WatchedApp {
        let pid: pid_t
        let agent: String
        let isTerminal: Bool
    }

    private struct DetectedPrompt {
        let signature: String
        let agent: String
        let title: String
        let detail: String
        let allowLabel: String
        let denyLabel: String
        let allowButton: AXUIElement
        let denyButton: AXUIElement
    }

    private func scanTick() {
        guard Self.enabled, anyPhoneConnected, AXIsProcessTrusted() else { return }
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> WatchedApp? in
            guard app.activationPolicy == .regular else { return nil }
            let name = (app.localizedName ?? "").lowercased()
            let bid = (app.bundleIdentifier ?? "").lowercased()
            if name.contains("antigravity") || bid.contains("antigravity") { return WatchedApp(pid: app.processIdentifier, agent: "Antigravity", isTerminal: false) }
            if name.contains("claude") || bid.contains("claude") { return WatchedApp(pid: app.processIdentifier, agent: "Claude", isTerminal: false) }
            if name.contains("codex") || bid.contains("codex") { return WatchedApp(pid: app.processIdentifier, agent: "Codex", isTerminal: false) }
            if name.contains("groq") || bid.contains("groq") { return WatchedApp(pid: app.processIdentifier, agent: "Groq", isTerminal: false) }
            if name.contains("cursor") || bid.contains("cursor") { return WatchedApp(pid: app.processIdentifier, agent: "Cursor", isTerminal: false) }
            if name.contains("windsurf") || bid.contains("windsurf") { return WatchedApp(pid: app.processIdentifier, agent: "Windsurf", isTerminal: false) }
            return nil
        }
        guard !apps.isEmpty || !activeSignatures.isEmpty else { return }

        queue.async { [weak self] in
            guard let self else { return }
            var found: [DetectedPrompt] = []
            for a in apps {
                if let p = Self.inspect(app: a) { found.append(p) }
            }
            DispatchQueue.main.async { self.reconcile(found) }
        }
    }

    private func reconcile(_ found: [DetectedPrompt]) {
        let now = Date()
        suppressedSignatures = suppressedSignatures.filter { now.timeIntervalSince($0.value) < 12 }
        let liveSigs = Set(found.map(\.signature))

        // Dismiss any UI prompt that is no longer visible on the Mac.
        for (sig, id) in activeSignatures where !liveSigs.contains(sig) {
            activeSignatures.removeValue(forKey: sig)
            if pending.removeValue(forKey: id) != nil {
                broadcast(["t": "agent_approval_dismiss", "id": id])
            }
        }

        // Send newly detected prompts to the phone.
        for p in found {
            guard activeSignatures[p.signature] == nil, suppressedSignatures[p.signature] == nil else { continue }
            let id = "ui-\(UUID().uuidString.prefix(8))"
            activeSignatures[p.signature] = id
            pending[id] = Pending(id: id, agent: p.agent, source: .ui(signature: p.signature, allowButton: p.allowButton, denyButton: p.denyButton))
            log("approvals: \(p.agent) UI prompt → phone (\(p.title))")
            broadcast([
                "t": "agent_approval",
                "id": id,
                "agent": p.agent,
                "title": p.title,
                "detail": p.detail,
                "allowLabel": p.allowLabel,
                "denyLabel": p.denyLabel,
            ])
        }
    }

    private static let allowWords: Set<String> = [
        "allow", "allow once", "allow always", "always allow", "approve", "accept",
        "run", "run command", "proceed", "yes, allow", "confirm", "trust",
    ]
    private static let denyWords: Set<String> = [
        "deny", "reject", "decline", "don't allow", "dont allow", "cancel", "block", "disallow",
    ]

    private static func inspect(app: WatchedApp) -> DetectedPrompt? {
        let axApp = AXUIElementCreateApplication(app.pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement]
        else { return nil }

        for win in windows.prefix(3) {
            // Check sheets first, then the window itself.
            var containers: [AXUIElement] = []
            var sheetsRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXChildrenAttribute as CFString, &sheetsRef) == .success,
               let children = sheetsRef as? [AXUIElement]
            {
                for child in children where axRole(child) == kAXSheetRole as String {
                    containers.append(child)
                }
            }
            containers.append(win)

            for root in containers {
                var buttons: [(AXUIElement, String)] = []
                var texts: [String] = []
                var visited = 0
                collect(element: root, depth: 0, visited: &visited, buttons: &buttons, texts: &texts)
                guard let allow = buttons.first(where: { allowWords.contains(normalize($0.1)) }),
                      let deny = buttons.first(where: { denyWords.contains(normalize($0.1)) })
                else { continue }

                let filteredTexts = texts.filter { t in
                    let n = normalize(t)
                    return t.count >= 4 && !allowWords.contains(n) && !denyWords.contains(n)
                }
                let title = filteredTexts.first.map { String($0.prefix(100)) } ?? "Waiting for approval"
                let detail = filteredTexts.dropFirst().prefix(3).joined(separator: "\n")
                let sig = "\(app.pid)|\(normalize(allow.1))|\(normalize(deny.1))|\(title.prefix(60))"
                return DetectedPrompt(
                    signature: sig,
                    agent: app.agent,
                    title: title,
                    detail: String(detail.prefix(360)),
                    allowLabel: allow.1,
                    denyLabel: deny.1,
                    allowButton: allow.0,
                    denyButton: deny.0,
                )
            }
        }
        return nil
    }

    private static func collect(
        element: AXUIElement,
        depth: Int,
        visited: inout Int,
        buttons: inout [(AXUIElement, String)],
        texts: inout [String],
    ) {
        if depth > 12 || visited > 350 { return }
        visited += 1
        let role = axRole(element)
        if role == kAXButtonRole as String {
            if let label = axLabel(element), !label.isEmpty {
                buttons.append((element, label))
            }
            return
        }
        if role == kAXStaticTextRole as String || role == kAXTextAreaRole as String {
            if let t = axString(element, kAXValueAttribute as CFString) ?? axLabel(element),
               !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
                if texts.count < 12, !texts.contains(trimmed) { texts.append(trimmed) }
            }
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement]
        else { return }
        for child in children {
            collect(element: child, depth: depth + 1, visited: &visited, buttons: &buttons, texts: &texts)
            if visited > 350 { return }
        }
    }

    private static func axRole(_ el: AXUIElement) -> String? {
        axString(el, kAXRoleAttribute as CFString)
    }

    private static func axLabel(_ el: AXUIElement) -> String? {
        axString(el, kAXTitleAttribute as CFString) ?? axString(el, kAXDescriptionAttribute as CFString)
    }

    private static func axString(_ el: AXUIElement, _ attr: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
