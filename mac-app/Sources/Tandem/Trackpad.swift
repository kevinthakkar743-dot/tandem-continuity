import AppKit
import ApplicationServices

/// The phone as a trackpad for the Mac: `tp_*` messages become real mouse and keyboard
/// events. Posting events needs Accessibility permission (System Settings → Privacy &
/// Security → Accessibility → Tandem).
enum Trackpad {
    private static var leftDown = false
    private static var asked = false

    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt (once per launch) and opens the Accessibility pane.
    static func requestPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func handle(_ m: [String: Any]) {
        guard trusted else {
            if !asked {
                asked = true
                HeadsUp.shared.info("Let your phone control this Mac",
                                    "Allow Tandem in Privacy & Security → Accessibility to use your phone as a trackpad.",
                                    action: "Open Settings", run: requestPermission)
            }
            return
        }
        let d = { (k: String) in (m[k] as? Double) ?? Double(m[k] as? Int ?? 0) }
        switch m["t"] as? String {
        case "tp_move": move(dx: d("dx"), dy: d("dy"))
        case "tp_button": button(right: m["button"] as? String == "right", down: m["down"] as? Bool ?? false)
        case "tp_click": click(right: m["button"] as? String == "right", count: m["count"] as? Int ?? 1)
        case "tp_scroll": scroll(dx: d("dx"), dy: d("dy"))
        case "tp_gesture": gesture(m["name"] as? String ?? "")
        case "tp_key": key(m["key"] as? String ?? "")
        case "tp_text": type(m["text"] as? String ?? "")
        default: break
        }
    }

    /// Current pointer position in CG coordinates (origin top-left of the main display).
    private static var cursor: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    private static func clamp(_ p: CGPoint) -> CGPoint {
        let bounds = NSScreen.screens.reduce(CGRect.null) { r, s in
            // NSScreen frames are bottom-left based; convert to CG's top-left space.
            let main = NSScreen.screens.first?.frame.height ?? 0
            let f = s.frame
            return r.union(CGRect(x: f.minX, y: main - f.maxY, width: f.width, height: f.height))
        }
        return CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX - 1), y: min(max(p.y, bounds.minY), bounds.maxY - 1))
    }

    private static func move(dx: Double, dy: Double) {
        let p = clamp(CGPoint(x: cursor.x + dx, y: cursor.y + dy))
        let type: CGEventType = leftDown ? .leftMouseDragged : .mouseMoved
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
        e?.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
        e?.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
        e?.post(tap: .cghidEventTap)
    }

    private static func button(right: Bool, down: Bool) {
        if !right { leftDown = down }
        let type: CGEventType = right ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .leftMouseDown : .leftMouseUp)
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: cursor, mouseButton: right ? .right : .left)?
            .post(tap: .cghidEventTap)
    }

    private static func click(right: Bool, count: Int) {
        let p = cursor
        for n in 1 ... max(1, min(count, 3)) {
            for down in [true, false] {
                let type: CGEventType = right ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .leftMouseDown : .leftMouseUp)
                let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: right ? .right : .left)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                e?.post(tap: .cghidEventTap)
            }
        }
    }

    private static func scroll(dx: Double, dy: Double) {
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)?
            .post(tap: .cghidEventTap)
    }

    private static func gesture(_ name: String) {
        let mc = "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control"
        switch name {
        case "mission_control": run(mc)
        case "app_expose": run(mc, "2")
        case "show_desktop": run(mc, "1")
        // Like a real trackpad: swiping left brings in the Space on the right.
        case "space_left": keyStroke(124, flags: .maskControl)
        case "space_right": keyStroke(123, flags: .maskControl)
        default: break
        }
    }

    private static let keyCodes: [String: CGKeyCode] = [
        "return": 36, "delete": 51, "escape": 53, "tab": 48, "space": 49,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    private static func key(_ name: String) {
        if let code = keyCodes[name] { keyStroke(code) }
    }

    private static func keyStroke(_ code: CGKeyCode, flags: CGEventFlags = []) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Types arbitrary text (any language, emoji) by attaching the string to key events.
    private static func type(_ text: String) {
        var units = Array(text.utf16)
        while !units.isEmpty {
            let chunk = Array(units.prefix(16))
            units.removeFirst(chunk.count)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                e?.post(tap: .cghidEventTap)
            }
        }
    }

    private static func run(_ path: String, _ args: String...) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
    }
}
