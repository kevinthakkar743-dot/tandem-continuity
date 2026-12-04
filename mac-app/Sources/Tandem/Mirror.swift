import AppKit
import SwiftUI

private let barHeight: CGFloat = 44
private let inset: CGFloat = 8

/// A round toolbar button with an M3 hover state layer.
final class IconButton: NSView {
    private let image = NSImageView()
    var action: () -> Void
    private var hovering = false { didSet { needsDisplay = true } }
    var active = false {
        didSet {
            image.contentTintColor = active ? NSColor(Palette.shared.primary) : NSColor(Palette.shared.onSurfaceVariant)
            needsDisplay = true
        }
    }

    init(symbol: String, tip: String, action: @escaping () -> Void) {
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 34))
        toolTip = tip
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(config)
        image.contentTintColor = NSColor(Palette.shared.onSurfaceVariant)
        image.frame = bounds.insetBy(dx: 8, dy: 8)
        addSubview(image)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 34, height: 34) }

    override func draw(_ dirtyRect: NSRect) {
        if hovering || active {
            NSColor.white.withAlphaComponent(active ? 0.16 : 0.09).setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { action() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct MirrorLoader: View {
    var title: String
    @ObservedObject var p = Palette.shared
    var message: String?

    var body: some View {
        if let message {
            let locked = message.lowercased().contains("unlocked")
            StatePanel(tone: locked ? .attention : .error, symbol: locked ? "lock" : "exclamationmark",
                       title: locked ? "Unlock \(title) to mirror it" : "Mirroring stopped",
                       message: locked ? "Mirroring starts as soon as the phone is unlocked." : "Close this window and start mirroring again.")
        } else {
            StatePanel(tone: .working, symbol: nil, title: "Starting mirroring…", message: "Connecting to \(title)", orbSize: 96)
        }
    }
}

final class MirrorRoot: NSView {
    let mirror: MirrorView
    let bar = NSStackView()
    let title = NSTextField(labelWithString: "")
    let blur = NSVisualEffectView()
    let loader: NSHostingView<MirrorLoader>

    init(mirror: MirrorView, title name: String) {
        self.mirror = mirror
        loader = NSHostingView(rootView: MirrorLoader(title: name))
        super.init(frame: .zero)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        addSubview(blur)
        addSubview(mirror)
        addSubview(loader)
        title.stringValue = name
        title.font = nsFont(13, .medium)
        title.textColor = NSColor(Palette.shared.onSurface)
        addSubview(title)
        bar.orientation = .horizontal
        bar.spacing = 2
        addSubview(bar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        blur.frame = bounds
        mirror.frame = NSRect(x: inset, y: barHeight, width: bounds.width - inset * 2, height: bounds.height - barHeight - inset)
        loader.frame = mirror.frame
        title.sizeToFit()
        title.frame.origin = CGPoint(x: 80, y: (barHeight - title.frame.height) / 2)
        let s = bar.fittingSize
        bar.frame = NSRect(x: bounds.width - s.width - 10, y: (barHeight - s.height) / 2, width: s.width, height: s.height)
        title.isHidden = title.frame.maxX > bar.frame.minX - 8
    }
}

/// The phone's screen in a Mac window (scrcpy), over ADB or through the phone's helper. One at a time.
final class MirrorController: NSObject, NSWindowDelegate {
    private static var current: MirrorController?

    static func open(serial: String, title: String) {
        if focus() { return }
        var o = settings()
        o.serial = serial
        open(o, title: title)
    }

    /// Mirroring through the phone's helper (no adb), at the address and port it gave.
    static func open(helper: HelperMirror, title: String) {
        if focus() { return }
        var o = settings()
        o.helper = helper
        open(o, title: title)
    }

    /// Brings the open mirroring window forward; false if there isn't one.
    @discardableResult
    static func focus() -> Bool {
        guard let c = current else { return false }
        c.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// The mirroring options from Settings.
    static func settings() -> Options {
        var o = Options()
        o.adb = AdbBridge.shared.adbPath
        o.server = Bundle.main.url(forResource: "scrcpy-server", withExtension: nil)?.path ?? ""
        let d = UserDefaults.standard
        o.codec = d.string(forKey: "mirror.codec") ?? "h265"
        o.fps = d.object(forKey: "mirror.fps") as? Int ?? 120
        o.maxSize = d.integer(forKey: "mirror.maxSize")
        o.audio = d.object(forKey: "mirror.audio") as? Bool ?? true
        return o
    }

    private static func open(_ o: Options, title: String) {
        var o = o
        o.title = title
        let c = MirrorController(opts: o)
        current = c
        c.start()
    }

    private let sink = VideoSink()
    private let session: Session
    private let mirror: MirrorView
    private let root: MirrorRoot
    private var window: NSWindow!
    private var aspect: CGFloat = 2404.0 / 1080.0
    private var screenOff = false

    private init(opts o: Options) {
        session = Session(opts: o, sink: sink)
        mirror = MirrorView(sink: sink)
        root = MirrorRoot(mirror: mirror, title: o.title)
    }

    private func start() {
        window = NSWindow(contentRect: frameFor(aspect), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = session.opts.title
        window.isOpaque = false
        window.backgroundColor = .clear
        window.delegate = self
        window.contentView = root
        window.isReleasedWhenClosed = false
        buildToolbar()
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(mirror)
        NSApp.activate(ignoringOtherApps: true)
        Phone.shared.mirroring = true

        mirror.session = session
        sink.onFirstFrame = { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                self.root.loader.animator().alphaValue = 0
            }, completionHandler: { self.root.loader.isHidden = true })
        }
        session.onSize = { [weak self] w, h in self?.resize(w, h) }
        session.onClipboard = { text in Phone.shared.receiveClipboard(text) }
        session.onEnd = { [weak self] message in
            guard let self else { return }
            if let message {
                self.root.loader.rootView = MirrorLoader(title: self.session.opts.title, message: message)
                self.root.loader.alphaValue = 1
                self.root.loader.isHidden = false
            } else {
                self.window.close()
            }
        }
        session.start()
    }

    private func buildToolbar() {
        let buttons = [
            IconButton(symbol: "chevron.backward", tip: "Back") { [weak self] in self?.mirror.pressKey(Key.back) },
            IconButton(symbol: "circle", tip: "Home") { [weak self] in self?.mirror.pressKey(Key.home) },
            IconButton(symbol: "square.on.square", tip: "Recent apps") { [weak self] in self?.mirror.pressKey(Key.appSwitch) },
            IconButton(symbol: "speaker.wave.1", tip: "Volume down") { [weak self] in self?.mirror.pressKey(Key.volDown) },
            IconButton(symbol: "speaker.wave.3", tip: "Volume up") { [weak self] in self?.mirror.pressKey(Key.volUp) },
            IconButton(symbol: "rotate.right", tip: "Rotate") { [weak self] in self?.session.send([11]) },
        ]
        let screen = IconButton(symbol: "eye.slash", tip: "Turn phone screen off") {}
        screen.action = { [weak self, weak screen] in
            guard let self else { return }
            self.screenOff.toggle()
            self.session.setDisplayPower(!self.screenOff)
            screen?.active = self.screenOff
        }
        for b in buttons + [screen] { root.bar.addArrangedSubview(b) }
    }

    private func frameFor(_ aspect: CGFloat) -> NSRect {
        let v = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var h = v.height * 0.88 - barHeight - inset
        var w = h / aspect
        if w > v.width * 0.8 {
            w = v.width * 0.8
            h = w * aspect
        }
        return NSRect(x: 0, y: 0, width: w + inset * 2, height: h + barHeight + inset)
    }

    private func resize(_ width: Int, _ height: Int) {
        mirror.frameSize = CGSize(width: width, height: height)
        let a = CGFloat(height) / CGFloat(width)
        guard abs(a - aspect) > 0.001 else { return }
        aspect = a
        let old = window.frame
        var f = frameFor(a)
        f.origin = CGPoint(x: old.midX - f.width / 2, y: old.maxY - f.height)
        window.setFrame(f, display: true, animate: true)
    }

    func windowWillResize(_ sender: NSWindow, to size: NSSize) -> NSSize {
        NSSize(width: size.width, height: (size.width - inset * 2) * aspect + barHeight + inset)
    }

    func windowDidBecomeKey(_ n: Notification) {
        window.makeFirstResponder(mirror)
    }

    func windowWillClose(_ n: Notification) {
        if screenOff { session.control?.write([10, 1]) } // turn the phone screen back on
        session.stop()
        Phone.shared.mirroring = false
        MirrorController.current = nil
    }
}
