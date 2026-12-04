import AppKit

// Android constants (android/input.h, android/keycodes.h).
private enum Action: UInt8 { case down = 0, up = 1, move = 2 }
private let fingerID: UInt64 = 0xFFFF_FFFF_FFFF_FFFE // SC_POINTER_ID_GENERIC_FINGER
private let virtualFingerID: UInt64 = 0xFFFF_FFFF_FFFF_FFFD // SC_POINTER_ID_VIRTUAL_FINGER
private let metaShift: UInt32 = 0x41, metaCtrl: UInt32 = 0x3000, metaAlt: UInt32 = 0x12

enum Key {
    static let home: UInt32 = 3, back: UInt32 = 4, volUp: UInt32 = 24, volDown: UInt32 = 25, power: UInt32 = 26
    static let appSwitch: UInt32 = 187
}

/// Control message encoding (scrcpy app/src/control_msg.c).
enum Ctl {
    static func u16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    static func u64(_ v: UInt64) -> [UInt8] { u32(UInt32(v >> 32)) + u32(UInt32(v & 0xFFFF_FFFF)) }

    static func position(_ p: CGPoint, _ size: CGSize) -> [UInt8] {
        u32(UInt32(bitPattern: Int32(p.x))) + u32(UInt32(bitPattern: Int32(p.y))) + u16(Int(size.width)) + u16(Int(size.height))
    }

    static func touch(_ action: UInt8, _ pointer: UInt64, _ p: CGPoint, _ size: CGSize) -> [UInt8] {
        let pressure: [UInt8] = action == 1 ? [0, 0] : [0xFF, 0xFF]
        return [2, action] + u64(pointer) + position(p, size) + pressure + u32(0) + u32(0)
    }

    static func scroll(_ p: CGPoint, _ size: CGSize, h: Double, v: Double) -> [UInt8] {
        func fixed(_ x: Double) -> [UInt8] {
            let n = max(-1, min(1, x / 16))
            let i = Int16(max(-32768, min(32767, (n * 32768).rounded())))
            return u16(Int(UInt16(bitPattern: i)))
        }
        return [3] + position(p, size) + fixed(h) + fixed(v) + u32(0)
    }

    static func key(_ action: UInt8, _ code: UInt32, meta: UInt32 = 0) -> [UInt8] {
        [0, action] + u32(code) + u32(0) + u32(meta)
    }

    static func text(_ s: String) -> [UInt8] {
        let b = Array(s.utf8.prefix(300))
        return [1] + u32(UInt32(b.count)) + b
    }

    static func setClipboard(_ s: String, paste: Bool, seq: UInt64) -> [UInt8] {
        let b = Array(s.utf8)
        return [9] + u64(seq) + [paste ? 1 : 0] + u32(UInt32(b.count)) + b
    }
}

/// The phone screen. Mouse, trackpad and keyboard become touches and key presses.
final class MirrorView: NSView {
    let sink: VideoSink
    weak var session: Session?
    var frameSize = CGSize(width: 1080, height: 2400)
    private var clipSeq: UInt64 = 1

    // trackpad scroll → finger drag, so Android gets real flings
    private var scrollPoint: CGPoint?
    // pinch → two fingers
    private var pinchCenter = CGPoint.zero
    private var pinchSpread: CGFloat = 0

    init(sink: VideoSink) {
        self.sink = sink
        super.init(frame: .zero)
        wantsLayer = true
        layer = sink.layer
        sink.layer.cornerRadius = 22
        sink.layer.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func send(_ b: [UInt8]) { session?.send(b) }

    /// View point → phone pixel, accounting for letterboxing.
    private func phonePoint(_ event: NSEvent) -> CGPoint {
        phonePoint(convert(event.locationInWindow, from: nil))
    }

    private func phonePoint(_ p: CGPoint) -> CGPoint {
        let scale = min(bounds.width / frameSize.width, bounds.height / frameSize.height)
        let ox = (bounds.width - frameSize.width * scale) / 2
        let oy = (bounds.height - frameSize.height * scale) / 2
        let x = ((p.x - ox) / scale).clamped(0, frameSize.width - 1)
        let y = ((p.y - oy) / scale).clamped(0, frameSize.height - 1)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    private var pointsToPixels: CGFloat {
        frameSize.width / max(bounds.width, 1)
    }

    // MARK: mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        send(Ctl.touch(Action.down.rawValue, fingerID, phonePoint(e), frameSize))
    }

    override func mouseDragged(with e: NSEvent) {
        send(Ctl.touch(Action.move.rawValue, fingerID, phonePoint(e), frameSize))
    }

    override func mouseUp(with e: NSEvent) {
        send(Ctl.touch(Action.up.rawValue, fingerID, phonePoint(e), frameSize))
    }

    override func rightMouseDown(with e: NSEvent) { pressKey(Key.back) }
    override func otherMouseDown(with e: NSEvent) { pressKey(Key.home) }

    override func scrollWheel(with e: NSEvent) {
        guard e.hasPreciseScrollingDeltas else {
            send(Ctl.scroll(phonePoint(e), frameSize, h: Double(e.scrollingDeltaX), v: Double(e.scrollingDeltaY)))
            return
        }
        if e.momentumPhase != [] { return } // Android does its own fling
        switch e.phase {
        case .began:
            let p = phonePoint(e)
            scrollPoint = p
            send(Ctl.touch(Action.down.rawValue, fingerID, p, frameSize))
        case .changed:
            guard var p = scrollPoint else { return }
            p.x = (p.x + e.scrollingDeltaX * pointsToPixels).clamped(0, frameSize.width - 1)
            p.y = (p.y + e.scrollingDeltaY * pointsToPixels).clamped(0, frameSize.height - 1)
            scrollPoint = p
            send(Ctl.touch(Action.move.rawValue, fingerID, p, frameSize))
        case .ended, .cancelled:
            if let p = scrollPoint { send(Ctl.touch(Action.up.rawValue, fingerID, p, frameSize)) }
            scrollPoint = nil
        default:
            break
        }
    }

    override func magnify(with e: NSEvent) {
        func fingers(_ action: Action) {
            let a = CGPoint(x: (pinchCenter.x - pinchSpread).clamped(0, frameSize.width - 1), y: pinchCenter.y)
            let b = CGPoint(x: (pinchCenter.x + pinchSpread).clamped(0, frameSize.width - 1), y: pinchCenter.y)
            send(Ctl.touch(action.rawValue, fingerID, a, frameSize))
            send(Ctl.touch(action.rawValue, virtualFingerID, b, frameSize))
        }
        switch e.phase {
        case .began:
            pinchCenter = phonePoint(e)
            pinchSpread = frameSize.width * 0.12
            fingers(.down)
        case .changed:
            pinchSpread = max(10, pinchSpread * (1 + e.magnification))
            fingers(.move)
        case .ended, .cancelled:
            fingers(.up)
        default:
            break
        }
    }

    // MARK: keyboard

    func pressKey(_ code: UInt32, meta: UInt32 = 0) {
        send(Ctl.key(Action.down.rawValue, code, meta: meta))
        send(Ctl.key(Action.up.rawValue, code, meta: meta))
    }

    private static let special: [UInt16: UInt32] = [
        36: 66, 76: 66, // return, enter
        51: 67, // delete (backspace)
        117: 112, // forward delete
        48: 61, // tab
        53: 4, // escape → back
        123: 21, 124: 22, 125: 20, 126: 19, // arrows
        115: 122, 119: 123, // home, end
        116: 92, 121: 93, // page up/down
    ]

    private func meta(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.shift) { m |= metaShift }
        if flags.contains(.option) { m |= metaCtrl } // ⌥← jumps a word on the Mac; Ctrl+← does on Android
        if flags.contains(.control) { m |= metaCtrl }
        return m
    }

    override func keyDown(with e: NSEvent) {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), let ch = e.charactersIgnoringModifiers?.lowercased() {
            switch ch {
            case "v":
                if let s = NSPasteboard.general.string(forType: .string) {
                    clipSeq += 1
                    send(Ctl.setClipboard(s, paste: true, seq: clipSeq))
                }
            case "c": send([8, 1]) // GET_CLIPBOARD, copy
            case "x": send([8, 2]) // GET_CLIPBOARD, cut
            case "a", "z", "y":
                let code: UInt32 = ch == "a" ? 29 : ch == "z" ? 54 : 53
                pressKey(code, meta: metaCtrl | (flags.contains(.shift) ? metaShift : 0))
            case "\u{7f}": pressKey(67, meta: metaCtrl) // ⌘⌫ delete word-ish
            default: super.keyDown(with: e)
            }
            return
        }
        if let code = Self.special[e.keyCode] {
            send(Ctl.key(Action.down.rawValue, code, meta: meta(flags)))
            return
        }
        if let chars = e.characters, !chars.isEmpty, !flags.contains(.control),
           chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 && !(0xF700 ... 0xF8FF).contains($0.value) }) {
            send(Ctl.text(chars))
        }
    }

    override func keyUp(with e: NSEvent) {
        if let code = Self.special[e.keyCode] {
            send(Ctl.key(Action.up.rawValue, code, meta: meta(e.modifierFlags)))
        }
    }
}

extension CGFloat {
    func clamped(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { Swift.min(Swift.max(self, lo), hi) }
}
