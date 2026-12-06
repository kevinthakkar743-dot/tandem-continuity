import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Hardware-matched notch shape (boring.notch / DynamicNotchKit)

/// Seamless bezel-hugging shape with outward-flaring top ears and continuous bottom corners.
struct NotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    init(topCornerRadius: CGFloat = 6, bottomCornerRadius: CGFloat = 14) {
        self.topCornerRadius = topCornerRadius
        self.bottomCornerRadius = bottomCornerRadius
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + topCornerRadius, y: rect.minY + topCornerRadius),
            control: CGPoint(x: rect.minX + topCornerRadius, y: rect.minY),
        )
        path.addLine(to: CGPoint(x: rect.minX + topCornerRadius, y: rect.maxY - bottomCornerRadius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + topCornerRadius + bottomCornerRadius, y: rect.maxY),
            control: CGPoint(x: rect.minX + topCornerRadius, y: rect.maxY),
        )
        path.addLine(to: CGPoint(x: rect.maxX - topCornerRadius - bottomCornerRadius, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - topCornerRadius, y: rect.maxY - bottomCornerRadius),
            control: CGPoint(x: rect.maxX - topCornerRadius, y: rect.maxY),
        )
        path.addLine(to: CGPoint(x: rect.maxX - topCornerRadius, y: rect.minY + topCornerRadius))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - topCornerRadius, y: rect.minY),
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        return path
    }
}

// MARK: - Apple Dynamic Island spring physics

extension Animation {
    /// Liquid, bouncy Apple Dynamic Island expansion with crisp elastic settle.
    static let notchOpen = Animation.spring(response: 0.36, dampingFraction: 0.66, blendDuration: 0)
    /// Fast, silky tuck-back into the hardware bezel.
    static let notchClose = Animation.spring(response: 0.36, dampingFraction: 0.92, blendDuration: 0)
    /// Snappy magnetic pull when dragging files into the notch.
    static let notchDrag = Animation.spring(response: 0.30, dampingFraction: 0.64, blendDuration: 0)
    /// Subtle bouncy tab switch inside the open nook.
    static let notchTab = Animation.spring(response: 0.30, dampingFraction: 0.74, blendDuration: 0)
}

// MARK: - Non-activating top panel

private final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init<V: View>(_ view: V) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: NotchIsland.canvasSize.width, height: NotchIsland.canvasSize.height),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false,
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        hidesOnDeactivate = false
        // Start pass-through so transparent areas never block menu bar or app clicks.
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingController(rootView: view)
        host.view.wantsLayer = true
        host.view.clipsToBounds = false
        host.view.layer?.backgroundColor = .clear
        host.view.layer?.masksToBounds = false
        contentViewController = host
        contentView?.wantsLayer = true
        contentView?.clipsToBounds = false
        contentView?.layer?.masksToBounds = false
    }
}

// MARK: - Controller

final class NotchIsland: ObservableObject {
    static let shared = NotchIsland()

    enum Mode: Equatable {
        case closed
        case open
        case drop
        case connected
        case code
        case transfer
        case call
        case handoff
        case toast
    }

    struct Toast: Equatable {
        let id = UUID()
        let title: String
        let subtitle: String
        let symbol: String
        let actionTitle: String?
        let run: (() -> Void)?

        static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    }

    enum Tab: String, CaseIterable {
        case phone = "Phone"
        case drop = "Drop"
    }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "notch.enabled") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "notch.enabled")
            if newValue { shared.start() } else { shared.stop() }
        }
    }

    @Published var mode: Mode = .closed
    @Published var tab: Tab = .phone
    @Published var toast: Toast?
    @Published var codeBannerActive = false
    @Published var callBannerActive = false
    @Published var isHovering = false
    @Published var isDragTargeting = false
    @Published private(set) var closedSize: CGSize = .init(width: 200, height: 32)
    @Published private(set) var hasPhysicalNotch = true

    /// Generous canvas so the drop shadow and bouncy spring overshoot never clip at window edges.
    static let canvasSize = CGSize(width: 800, height: 320)

    private var panel: NotchPanel?
    private var hoverOpenWork: DispatchWorkItem?
    private var hoverCloseWork: DispatchWorkItem?
    private var codePeekWork: DispatchWorkItem?
    private var lastPeekedCodeId: UUID?
    private var callPeekWork: DispatchWorkItem?
    private var lastCallKey: String?
    private var globalMouseMonitor: Any?
    private var globalDragMonitor: Any?
    private var localMouseMonitor: Any?
    private var screenObserver: Any?

    private init() {}

    func start() {
        guard Self.enabled, !snapshotting else { return }
        if panel == nil {
            panel = NotchPanel(NotchIslandRoot())
        }
        updateGeometry()
        panel?.orderFrontRegardless()
        installMonitors()
    }

    func stop() {
        removeMonitors()
        panel?.orderOut(nil)
        panel = nil
        mode = .closed
    }

    func updateGeometry() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let hasNotch = screen.safeAreaInsets.top > 0
        hasPhysicalNotch = hasNotch
        var notchW: CGFloat = 190
        if let left = screen.auxiliaryTopLeftArea?.width, let right = screen.auxiliaryTopRightArea?.width {
            notchW = max(160, screen.frame.width - left - right + 4)
        }
        let notchH: CGFloat = hasNotch ? screen.safeAreaInsets.top : 32
        closedSize = CGSize(width: notchW, height: notchH)

        let origin = NSPoint(
            x: screen.frame.midX - Self.canvasSize.width / 2,
            y: screen.frame.maxY - Self.canvasSize.height,
        )
        panel?.setFrame(NSRect(origin: origin, size: Self.canvasSize), display: true)
    }

    func targetSize(for m: Mode) -> CGSize {
        switch m {
        case .closed:
            let hasCode = CodeMoment.shared.current != nil
            let hasActiveCall = (CallMoment.shared.phone?.call ?? Phone.shared.call).map { $0.state != "idle" } ?? false
            let wings: CGFloat = (hasCode || hasActiveCall) ? 128 : (Phone.shared.connected ? 92 : 0)
            return CGSize(width: closedSize.width + wings, height: closedSize.height)
        case .open: return CGSize(width: 636, height: 214)
        case .drop: return CGSize(width: 480, height: 156)
        case .connected: return CGSize(width: 430, height: 118)
        case .code: return CGSize(width: 396, height: 112)
        case .transfer: return CGSize(width: 440, height: 114)
        case .call: return CGSize(width: 450, height: 118)
        case .handoff: return CGSize(width: 420, height: 112)
        case .toast: return CGSize(width: 450, height: 112)
        }
    }

    func showToast(_ title: String, _ subtitle: String, symbol: String = "sparkles", action: String? = nil, run: (() -> Void)? = nil) {
        let item = Toast(title: title, subtitle: subtitle, symbol: symbol, actionTitle: action, run: run)
        toast = item
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        refreshMode()
        DispatchQueue.main.asyncAfter(deadline: .now() + (action == nil ? 4.0 : 6.0)) { [weak self] in
            guard let self, self.toast?.id == item.id else { return }
            self.toast = nil
            self.refreshMode()
        }
    }

    func dismissToast() {
        toast = nil
        refreshMode()
    }

    /// Briefly pops the notch open for a newly arrived security code (~7 s), then tucks it
    /// back while keeping the code ready in the closed wings and hover preview.
    func onCodeChanged(_ item: CodeMoment.Item?) {
        guard let item else {
            codePeekWork?.cancel()
            codePeekWork = nil
            codeBannerActive = false
            lastPeekedCodeId = nil
            refreshMode()
            return
        }
        guard item.id != lastPeekedCodeId else {
            refreshMode()
            return
        }
        codePeekWork?.cancel()
        lastPeekedCodeId = item.id
        codeBannerActive = true
        refreshMode()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.codePeekWork = nil
            self.codeBannerActive = false
            self.refreshMode()
        }
        codePeekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 7.0, execute: work)
    }

    /// Keeps ringing calls expanded so you can Answer/Decline, and shows a brief (~5 s)
    /// preview when a call becomes active or starts dialing before collapsing into live wings.
    func onCallChanged(_ call: CallInfo?) {
        guard let call, call.state != "idle" else {
            callPeekWork?.cancel()
            callPeekWork = nil
            callBannerActive = false
            lastCallKey = nil
            refreshMode()
            return
        }
        if call.state == "ringing" {
            callPeekWork?.cancel()
            callPeekWork = nil
            lastCallKey = "ringing|\(call.title)"
            callBannerActive = true
            refreshMode()
            return
        }
        let key = "\(call.state)|\(call.title)"
        guard key != lastCallKey else {
            refreshMode()
            return
        }
        callPeekWork?.cancel()
        lastCallKey = key
        callBannerActive = true
        refreshMode()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.callPeekWork = nil
            self.callBannerActive = false
            self.refreshMode()
        }
        callPeekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
    }

    func refreshMode() {
        let next: Mode
        if isDragTargeting {
            next = .drop
        } else if isHovering {
            next = .open
        } else if codeBannerActive && CodeMoment.shared.current != nil {
            next = .code
        } else if callBannerActive, let c = CallMoment.shared.phone?.call ?? Phone.shared.call, !CallMoment.shared.hidden, c.state != "idle" {
            next = .call
        } else if TransferFX.shared.job != nil {
            next = .transfer
        } else if ConnectMoment.shared.shown {
            next = .connected
        } else if PillState.shared.open {
            next = .handoff
        } else if toast != nil {
            next = .toast
        } else {
            next = .closed
        }
        guard next != mode else { return }
        let anim: Animation = switch next {
        case .closed: .notchClose
        case .drop: .notchDrag
        default: .notchOpen
        }
        withAnimation(anim) {
            mode = next
        }
        if next == .closed {
            // Reset to Phone tab quietly once tucked away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                if self?.mode == .closed { self?.tab = .phone }
            }
        }
        updatePassThrough(for: NSEvent.mouseLocation)
    }

    func openNow() {
        hoverCloseWork?.cancel()
        hoverOpenWork?.cancel()
        isHovering = true
        refreshMode()
    }

    func closeNow() {
        hoverOpenWork?.cancel()
        hoverCloseWork?.cancel()
        isHovering = false
        isDragTargeting = false
        refreshMode()
    }

    func setDragTargeting(_ active: Bool) {
        guard isDragTargeting != active else { return }
        isDragTargeting = active
        if active {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        refreshMode()
    }

    // MARK: - Strict localized hover & pass-through hit testing

    private func installMonitors() {
        removeMonitors()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main,
        ) { [weak self] _ in self?.updateGeometry() }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            self?.handlePointer(NSEvent.mouseLocation, dragging: false)
        }
        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { [weak self] _ in
            self?.handlePointer(NSEvent.mouseLocation, dragging: true)
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.handlePointer(NSEvent.mouseLocation, dragging: event.type == .leftMouseDragged)
            return event
        }
    }

    private func removeMonitors() {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m); globalMouseMonitor = nil }
        if let m = globalDragMonitor { NSEvent.removeMonitor(m); globalDragMonitor = nil }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m); localMouseMonitor = nil }
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
    }

    private func updatePassThrough(for pt: NSPoint) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let sz = targetSize(for: mode)
        let midX = screen.frame.midX
        let topY = screen.frame.maxY
        // Only intercept mouse/drop events when the cursor is physically inside the visible notch shape.
        let insideVisible = abs(pt.x - midX) <= sz.width / 2 && pt.y >= topY - sz.height && pt.y <= topY + 2
        panel?.ignoresMouseEvents = !insideVisible && !isDragTargeting
    }

    private func handlePointer(_ pt: NSPoint, dragging: Bool) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let midX = screen.frame.midX
        let topY = screen.frame.maxY

        updatePassThrough(for: pt)

        if dragging {
            // Localized drag zone: strictly over the center notch (never steals top-left/right drags).
            let dragW = mode == .drop ? targetSize(for: .drop).width : closedSize.width * 0.9
            let dragH = mode == .drop ? targetSize(for: .drop).height : closedSize.height + 14
            let inDrag = abs(pt.x - midX) <= dragW / 2 && pt.y >= topY - dragH && pt.y <= topY + 4
            let hasFiles = NSPasteboard(name: .drag).canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            if inDrag && hasFiles {
                hoverCloseWork?.cancel()
                panel?.ignoresMouseEvents = false
                setDragTargeting(true)
            } else if !inDrag && isDragTargeting {
                setDragTargeting(false)
            }
            return
        }

        if mode == .closed {
            // Strictly localized to the physical hardware notch cutout itself (zero menu bar spillover).
            let strictW = closedSize.width * 0.88
            let strictH = closedSize.height
            let inNotch = abs(pt.x - midX) <= strictW / 2 && pt.y >= topY - strictH && pt.y <= topY + 2
            if inNotch {
                hoverCloseWork?.cancel()
                if hoverOpenWork == nil && !isHovering {
                    let work = DispatchWorkItem { [weak self] in
                        self?.hoverOpenWork = nil
                        self?.isHovering = true
                        self?.refreshMode()
                    }
                    hoverOpenWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
                }
            } else {
                hoverOpenWork?.cancel()
                hoverOpenWork = nil
            }
        } else {
            // While open/active, stay open only while pointer remains inside the expanded island bounds.
            let sz = targetSize(for: mode)
            let inExpanded = abs(pt.x - midX) <= sz.width / 2 + 6 && pt.y >= topY - sz.height - 6 && pt.y <= topY + 4
            if inExpanded {
                hoverCloseWork?.cancel()
                hoverCloseWork = nil
            } else if isHovering && hoverCloseWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    self?.hoverCloseWork = nil
                    self?.isHovering = false
                    self?.refreshMode()
                }
                hoverCloseWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
            }
        }
    }
}

// MARK: - Root SwiftUI Surface

struct NotchIslandRoot: View {
    @ObservedObject var island = NotchIsland.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var code = CodeMoment.shared
    @ObservedObject var fx = TransferFX.shared
    @ObservedObject var call = CallMoment.shared
    @ObservedObject var pill = PillState.shared
    @ObservedObject var connect = ConnectMoment.shared

    private var currentCall: CallInfo? { call.phone?.call ?? phone.call }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            NotchIslandView(modeOverride: nil)
        }
        .frame(width: NotchIsland.canvasSize.width, height: NotchIsland.canvasSize.height, alignment: .top)
        .onChange(of: code.current) { _, item in island.onCodeChanged(item) }
        .onChange(of: fx.job) { _, _ in island.refreshMode() }
        .onChange(of: currentCall) { _, c in island.onCallChanged(c) }
        .onChange(of: pill.open) { _, _ in island.refreshMode() }
        .onChange(of: connect.shown) { _, _ in island.refreshMode() }
    }
}

// MARK: - Morphing Notch Container

struct NotchIslandView: View {
    var modeOverride: NotchIsland.Mode?
    @ObservedObject var island = NotchIsland.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var dropTargeted = false

    private var activeMode: NotchIsland.Mode { modeOverride ?? island.mode }
    private var isExpanded: Bool { activeMode != .closed }
    private var topRadius: CGFloat { isExpanded ? 19 : 6 }
    private var bottomRadius: CGFloat { isExpanded ? 28 : 14 }
    private var size: CGSize { island.targetSize(for: activeMode) }

    private static let morphTransition: AnyTransition = .asymmetric(
        insertion: .opacity.combined(with: .scale(scale: 0.90, anchor: .top)),
        removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)),
    )

    var body: some View {
        let shape = NotchShape(topCornerRadius: topRadius, bottomCornerRadius: bottomRadius)
        ZStack(alignment: .top) {
            // Pitch-black hardware bezel shell with a subtle Material You ambient top wash when open.
            shape
                .fill(Color.black)
                .overlay {
                    if isExpanded {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    p.primary.opacity(activeMode == .drop ? 0.22 : 0.08),
                                    Color.clear,
                                ],
                                startPoint: .top,
                                endPoint: .bottom,
                            ),
                        )
                    }
                }
                .overlay {
                    shape.stroke(
                        activeMode == .drop ? p.primary.opacity(0.65) : Color.white.opacity(isExpanded ? 0.10 : 0.03),
                        lineWidth: activeMode == .drop ? 1.5 : 0.75,
                    )
                }

            ZStack {
                switch activeMode {
                case .closed:
                    ClosedWings()
                        .transition(.opacity)
                case .open:
                    NotchNookBody()
                        .transition(Self.morphTransition)
                case .drop:
                    DropTakeoverView()
                        .transition(Self.morphTransition)
                case .connected:
                    NotchConnectedView()
                        .transition(Self.morphTransition)
                case .code:
                    NotchCodeView()
                        .transition(Self.morphTransition)
                case .transfer:
                    NotchTransferView()
                        .transition(Self.morphTransition)
                case .call:
                    NotchCallView()
                        .transition(Self.morphTransition)
                case .handoff:
                    NotchHandoffView()
                        .transition(Self.morphTransition)
                case .toast:
                    NotchToastView()
                        .transition(Self.morphTransition)
                }
            }
            .padding(.horizontal, topRadius + 14)
            .padding(.top, activeMode == .closed ? 0 : (activeMode == .open ? 8 : max(island.closedSize.height - 4, 24)))
            .padding(.bottom, activeMode == .closed ? 0 : 16)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture {
            if activeMode == .closed { island.openNow() }
        }
        .modifier(NotchDropModifier(isTargeted: $dropTargeted, onDrop: handleDrop))
        .onChange(of: dropTargeted) { _, targeted in
            island.setDragTargeting(targeted)
        }
        .shadow(color: .black.opacity(isExpanded ? 0.36 : 0.0), radius: isExpanded ? 16 : 0, y: isExpanded ? 6 : 0)
        .padding(.horizontal, snapshotting ? 28 : 48)
        .padding(.bottom, snapshotting ? 28 : 48)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let u = URL(dataRepresentation: data, relativeTo: nil) {
                    urls.append(u)
                } else if let u = item as? URL {
                    urls.append(u)
                }
            }
        }
        group.notify(queue: .main) {
            island.setDragTargeting(false)
            guard !urls.isEmpty else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            Phone.shared.sendFiles(urls)
        }
        return true
    }
}

// MARK: - Closed Live Wings (Alcove / Glance)

private struct ClosedWings: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var code = CodeMoment.shared
    @ObservedObject var call = CallMoment.shared
    @ObservedObject var p = Palette.shared

    private var activeCall: CallInfo? {
        guard let c = call.phone?.call ?? phone.call, c.state != "idle" else { return nil }
        return c
    }

    var body: some View {
        HStack(spacing: 0) {
            if let item = code.current {
                ZStack {
                    MShape.cookie9.shape.fill(p.primary)
                    if let icon = phone.icons[item.pkg] {
                        Image(nsImage: icon).resizable().scaledToFit().frame(width: 11, height: 11)
                    } else {
                        Image(systemName: "key.fill").font(.system(size: 8.5, weight: .bold)).foregroundStyle(p.onPrimary)
                    }
                }
                .frame(width: 18, height: 18)
            } else if activeCall != nil {
                Image(systemName: "phone.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.green)
                    .frame(width: 18, height: 18)
            } else if phone.connected {
                if let art = phone.media?.art {
                    Image(nsImage: art).resizable().scaledToFill()
                        .frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else {
                    ZStack {
                        MShape.cookie9.shape.fill(p.primary)
                        Image(systemName: "smartphone").font(.system(size: 8.5, weight: .bold)).foregroundStyle(p.onPrimary)
                    }
                    .frame(width: 18, height: 18)
                }
            }
            Spacer(minLength: 0)
            if let item = code.current {
                Text(CodeCard.spaced(item.code))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(p.primary)
            } else if let c = activeCall {
                if c.state == "active" {
                    TimelineView(.periodic(from: .now, by: 1)) { tl in
                        Text(callElapsed(c.since, now: tl.date))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(Color.green)
                    }
                } else {
                    Text(c.state == "ringing" ? "Ring" : "Call")
                        .font(.gs(11, .medium))
                        .foregroundStyle(Color.green)
                }
            } else if phone.connected {
                if phone.media?.playing == true {
                    MiniEqualizer(color: p.primary)
                } else if let b = phone.battery {
                    HStack(spacing: 3) {
                        if phone.charging {
                            Image(systemName: "bolt.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(p.primary)
                        }
                        Text("\(b)%")
                            .font(.gs(11, .medium))
                            .monospacedDigit()
                            .foregroundStyle(b <= 15 ? Color.red : Color.white.opacity(0.88))
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
}

private struct MiniEqualizer: View {
    let color: Color
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.14)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0 ..< 3, id: \.self) { i in
                    let h = 4 + 9 * abs(sin(t * 5.2 + Double(i) * 1.4))
                    Capsule().fill(color).frame(width: 2.5, height: h)
                }
            }
            .frame(height: 14)
        }
    }
}

// MARK: - Spacious NotchNook-Inspired Open Workspace

private struct NotchNookBody: View {
    @ObservedObject var island = NotchIsland.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @ObservedObject var camera = ContinuityCamera.shared

    var body: some View {
        VStack(spacing: 14) {
            // Top bar flanking the hardware camera cutout (NotchNook signature layout).
            HStack(spacing: 10) {
                // Left of camera: Phone | Drop tabs.
                HStack(spacing: 4) {
                    ForEach(NotchIsland.Tab.allCases, id: \.self) { t in
                        let selected = island.tab == t
                        Button {
                            withAnimation(.notchTab) { island.tab = t }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: t == .phone ? "smartphone" : "tray.and.arrow.up.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(t.rawValue)
                                    .font(.gs(12, .medium))
                            }
                            .foregroundStyle(selected ? p.onPrimaryContainer : .white.opacity(0.62))
                            .padding(.horizontal, 11)
                            .frame(height: 26)
                            .background(selected ? p.primaryContainer : Color.white.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(Pressable())
                    }
                }

                // Space directly behind the MacBook camera notch.
                Spacer(minLength: island.closedSize.width - 28)

                // Right of camera: Pixel status + battery + expand to full window.
                HStack(spacing: 8) {
                    if phone.connected {
                        Text(phone.name)
                            .font(.gs(12, .medium))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                        if let b = phone.battery {
                            AndroidBattery(level: b, charging: phone.charging, height: 15, digits: 0.62)
                        }
                    } else {
                        Text("Offline").font(.gs(12)).foregroundStyle(.white.opacity(0.5))
                    }
                    Button {
                        island.closeNow()
                        TandemWindow.shared.show(.phone)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(width: 26, height: 26)
                            .background(Color.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(Pressable())
                    .help("Open Tandem")
                }
            }
            .frame(height: 28)

            // Main airy workspace area (zero stacked clutter).
            Group {
                if island.tab == .phone {
                    HStack(spacing: 16) {
                        GlanceWidgetCard()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        QuickActionsCluster()
                            .frame(width: 248)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                } else {
                    TrayDropTab()
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Left module: active security code preview, Now Playing card, or calm latest notification / status glance.
private struct GlanceWidgetCard: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var code = CodeMoment.shared
    @ObservedObject var call = CallMoment.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        Group {
            if let item = code.current {
                HStack(spacing: 12) {
                    ZStack {
                        MShape.cookie9.shape.fill(p.primaryContainer)
                        if let icon = phone.icons[item.pkg] {
                            Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 24, height: 24)
                        } else {
                            Image(systemName: "key.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(p.onPrimaryContainer)
                        }
                    }
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(item.app) · Security code")
                            .font(.gs(11.5)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                        Text(CodeCard.spaced(item.code))
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .tracking(1.2)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    NotchIconButton(symbol: code.copied ? "checkmark" : "doc.on.doc", filled: true, help: code.copied ? "Copied" : "Copy code") {
                        code.copy()
                    }
                }
            } else if let c = call.phone?.call ?? phone.call, c.state != "idle" {
                let targetPhone = call.phone ?? phone
                HStack(spacing: 14) {
                    PersonAvatar(text: Contact.initialsOf(c.title), size: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(c.title)
                            .font(.gs(15, .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if c.state == "active" {
                            TimelineView(.periodic(from: .now, by: 1)) { tl in
                                Text(callElapsed(c.since, now: tl.date))
                                    .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.green)
                            }
                        } else {
                            Text(c.state == "ringing" ? "Incoming call" : "Calling…")
                                .font(.gs(12.5))
                                .foregroundStyle(Color.green)
                        }
                    }
                    Spacer(minLength: 0)
                    if c.state == "ringing" {
                        Button { targetPhone.answer() } label: {
                            Image(systemName: "phone.fill").font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white).frame(width: 36, height: 36).background(Color.green, in: Circle())
                        }
                        .buttonStyle(Pressable())
                    }
                    Button { targetPhone.endCall() } label: {
                        Image(systemName: "phone.down.fill").font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white).frame(width: 36, height: 36).background(Color.red, in: Circle())
                    }
                    .buttonStyle(Pressable())
                }
            } else if let m = phone.media {
                HStack(spacing: 14) {
                    Group {
                        if let art = m.art {
                            Image(nsImage: art).resizable().scaledToFill()
                        } else {
                            ZStack {
                                p.primaryContainer
                                Image(systemName: "music.note")
                                    .font(.system(size: 24, weight: .semibold))
                                    .foregroundStyle(p.onPrimaryContainer)
                            }
                        }
                    }
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(m.title.isEmpty ? m.app : m.title)
                            .font(.gs(15, .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(m.artist.isEmpty ? m.app : m.artist)
                            .font(.gs(12.5))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        HStack(spacing: 18) {
                            Button { phone.mediaCommand("prev") } label: {
                                Image(systemName: "backward.fill").font(.system(size: 13))
                            }
                            Button { phone.mediaCommand("toggle") } label: {
                                Image(systemName: m.playing ? "pause.fill" : "play.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(p.onPrimary)
                                    .frame(width: 32, height: 32)
                                    .background(p.primary, in: Circle())
                            }
                            Button { phone.mediaCommand("next") } label: {
                                Image(systemName: "forward.fill").font(.system(size: 13))
                            }
                        }
                        .buttonStyle(Pressable())
                        .foregroundStyle(.white.opacity(0.88))
                    }
                    Spacer(minLength: 0)
                }
            } else if let n = phone.notifications.first(where: { !$0.silent }) ?? phone.notifications.first {
                HStack(spacing: 14) {
                    ZStack {
                        MShape.cookie9.shape.fill(p.primaryContainer)
                        if let icon = phone.icons[n.pkg] {
                            Image(nsImage: icon).resizable().scaledToFit().frame(width: 24, height: 24)
                        } else {
                            Image(systemName: "bell.fill").font(.system(size: 16)).foregroundStyle(p.onPrimaryContainer)
                        }
                    }
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(n.title.isEmpty ? n.app : n.title)
                                .font(.gs(14.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text("· " + ago(n.time))
                                .font(.gs(12)).foregroundStyle(.white.opacity(0.5))
                        }
                        Text(n.text)
                            .font(.gs(13)).foregroundStyle(.white.opacity(0.75)).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    NotchIsland.shared.closeNow()
                    phone.act(n, -1)
                }
            } else {
                HStack(spacing: 14) {
                    ZStack {
                        MShape.cookie9.shape.fill(p.primaryContainer)
                        Image(systemName: "checkmark").font(.system(size: 18, weight: .bold)).foregroundStyle(p.onPrimaryContainer)
                    }
                    .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("You're all caught up").font(.gs(15, .semibold)).foregroundStyle(.white)
                        Text(phone.connected ? "Connected · \(phone.wifiName ?? phone.network ?? "Encrypted")" : "Looking for your phone…")
                            .font(.gs(12.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(16)
        .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Right module: 4 spacious squircle quick-actions (NotchNook airy icon tile aesthetic + Material 3).
private struct QuickActionsCluster: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var camera = ContinuityCamera.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 10) {
            SquircleAction(symbol: "rectangle.on.rectangle", label: "Mirror", active: phone.mirroring) {
                NotchIsland.shared.closeNow()
                phone.startMirror()
            }
            SquircleAction(symbol: "camera", label: "Photo", active: camera.activeMode == .photo) {
                camera.request(.photo, phone: phone)
            }
            SquircleAction(symbol: "doc.viewfinder", label: "Scan", active: camera.activeMode == .document) {
                camera.request(.document, phone: phone)
            }
            SquircleAction(symbol: "doc.on.clipboard", label: "Clips", active: false) {
                NotchIsland.shared.closeNow()
                TandemWindow.shared.show(.clipboard)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SquircleAction: View {
    let symbol: String
    let label: String
    let active: Bool
    let action: () -> Void
    @ObservedObject var p = Palette.shared

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(active ? p.onPrimary : .white.opacity(0.92))
                    .frame(width: 54, height: 54)
                    .background(
                        active ? p.primary : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: active ? 16 : 20, style: .continuous),
                    )
                Text(label)
                    .font(.gs(11.5, .medium))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            .animation(.m3Bouncy, value: active)
        }
        .buttonStyle(Pressable())
    }
}

/// Dedicated NotchNook-style Tray / Drop tab: spacious drop shelf + quick send button.
private struct TrayDropTab: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    MShape.cookie9.shape.fill(p.primaryContainer)
                    Image(systemName: "arrow.up.doc.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(p.onPrimaryContainer)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(phone.connected ? "Drop files to send to \(phone.name)" : "Phone not connected")
                        .font(.gs(14.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text("Drag anything from Finder onto the notch · full Wi-Fi speed")
                        .font(.gs(12)).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.25, dash: [6, 5]))
                    .foregroundStyle(p.primary.opacity(0.55)),
            )
            .background(p.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

            Button {
                NotchIsland.shared.closeNow()
                phone.chooseAndSendFiles()
            } label: {
                VStack(spacing: 7) {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .bold))
                    Text("Choose")
                        .font(.gs(12, .semibold))
                }
                .foregroundStyle(p.onPrimary)
                .frame(width: 96)
                .frame(maxHeight: .infinity)
                .background(p.primary, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .buttonStyle(Pressable())
            .disabled(!phone.connected)
            .opacity(phone.connected ? 1 : 0.4)
        }
    }
}

// MARK: - Drag-and-Drop Magnetic Takeover

private struct DropTakeoverView: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                MShape.cookie9.shape.fill(p.primary)
                Image(systemName: "arrow.up.doc.fill").font(.system(size: 20, weight: .bold)).foregroundStyle(p.onPrimary)
            }
            .frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text("Drop to send to \(phone.name)").font(.gs(15.5, .semibold)).foregroundStyle(.white)
                Text("Encrypted 4-lane Wi-Fi transfer").font(.gs(12.5)).foregroundStyle(.white.opacity(0.68))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .foregroundStyle(p.primary.opacity(0.85)),
        )
        .background(p.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

// MARK: - Live Activity: Connected Celebration

private struct NotchConnectedView: View {
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var appeared = snapshotting

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                // Soft Material You pulse halo behind the badge.
                Circle()
                    .fill(p.primary.opacity(appeared ? 0.22 : 0))
                    .frame(width: appeared ? 56 : 32, height: appeared ? 56 : 32)
                MShape.cookie9.shape
                    .fill(p.primary)
                    .frame(width: 44, height: 44)
                    .rotationEffect(.degrees(appeared ? 0 : -24))
                    .scaleEffect(appeared ? 1 : 0.65)
                Image(systemName: "checkmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(p.onPrimary)
                    .scaleEffect(appeared ? 1 : 0.4)
            }
            .frame(width: 52, height: 52)

            VStack(alignment: .leading, spacing: 2) {
                Text(phone.name)
                    .font(.gs(15, .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(phone.viaBluetooth ? "Connected over Bluetooth" : "Connected · Wi-Fi encrypted")
                    .font(.gs(12))
                    .foregroundStyle(p.primary)
                    .lineLimit(1)
            }
            .opacity(appeared ? 1 : 0)
            .offset(x: appeared ? 0 : -6)

            Spacer(minLength: 0)

            if let b = phone.battery {
                AndroidBattery(level: b, charging: phone.charging, height: 18, digits: 0.62)
                    .scaleEffect(appeared ? 1 : 0.85)
                    .opacity(appeared ? 1 : 0)
            }
        }
        .frame(maxHeight: .infinity)
        .onAppear {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.64)) { appeared = true }
        }
    }
}

// MARK: - Live Activity: Security Codes

private struct NotchCodeView: View {
    @ObservedObject var m = CodeMoment.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared
    @State private var appeared = snapshotting

    var body: some View {
        if let item = m.current {
            HStack(spacing: 14) {
                ZStack {
                    MShape.cookie9.shape
                        .fill(p.primaryContainer)
                        .rotationEffect(.degrees(appeared ? 0 : -20))
                        .scaleEffect(appeared ? 1 : 0.68)
                    if let icon = phone.icons[item.pkg] {
                        Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().frame(width: 22, height: 22)
                    } else {
                        Image(systemName: "key.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(p.onPrimaryContainer)
                    }
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(item.app) · Security code").font(.gs(12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    Text(CodeCard.spaced(item.code))
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .tracking(1.4)
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                }
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 4)

                Spacer(minLength: 0)

                NotchIconButton(symbol: m.copied ? "checkmark" : "doc.on.doc", filled: true, help: m.copied ? "Copied" : "Copy code") {
                    m.copy()
                }
            }
            .frame(maxHeight: .infinity)
            .onAppear {
                appeared = false
                withAnimation(.spring(response: 0.40, dampingFraction: 0.68)) { appeared = true }
            }
        }
    }
}

// MARK: - Live Activity: File Transfer

private struct NotchTransferView: View {
    @ObservedObject var fx = TransferFX.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        if let j = fx.job {
            HStack(spacing: 14) {
                ZStack {
                    (j.finished ? MShape.cookie9 : MShape.cookie4).shape
                        .fill(j.failed ? Color.red.opacity(0.85) : p.primary)
                        .rotationEffect(.degrees(j.finished ? 0 : -18))
                        .scaleEffect(j.finished ? 1.06 : 1.0)
                    Image(systemName: j.failed ? "exclamationmark" : j.finished ? "checkmark" : (j.toPhone ? "arrow.up" : "arrow.down"))
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(p.onPrimary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .frame(width: 44, height: 44)
                .animation(.spring(response: 0.38, dampingFraction: 0.62), value: j.finished)

                VStack(alignment: .leading, spacing: 6) {
                    Text(j.title).font(.gs(14, .medium)).foregroundStyle(.white).lineLimit(1)
                    if !j.finished {
                        WavyProgress(progress: Double(j.done) / Double(max(j.total, 1)))
                            .frame(height: 10)
                    } else {
                        Text(j.failed ? (j.cancelled ? "Cancelled" : "Didn't finish") : (j.toPhone ? "Sent to your phone" : "Saved to Downloads"))
                            .font(.gs(12.5)).foregroundStyle(.white.opacity(0.72))
                    }
                }
                Spacer(minLength: 0)
                if !j.finished {
                    Button { Phone.shared.cancelTransfers() } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(Pressable())
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

// MARK: - Live Activity: Call

private func callElapsed(_ since: Date, now: Date) -> String {
    let s = max(0, Int(now.timeIntervalSince(since)))
    if s >= 3600 {
        return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
    return String(format: "%d:%02d", s / 60, s % 60)
}

private struct NotchCallView: View {
    @ObservedObject var cm = CallMoment.shared
    @ObservedObject var fallbackPhone = Phone.shared
    @State private var pulse = false

    var body: some View {
        let phone = cm.phone ?? fallbackPhone
        if let c = phone.call {
            HStack(spacing: 14) {
                ZStack {
                    if c.state == "ringing" {
                        Circle()
                            .stroke(Color.green.opacity(pulse ? 0.0 : 0.7), lineWidth: 2.5)
                            .frame(width: pulse ? 58 : 44, height: pulse ? 58 : 44)
                            .animation(.easeOut(duration: 1.2).repeatForever(autoreverses: false), value: pulse)
                    }
                    PersonAvatar(text: Contact.initialsOf(c.title), size: 44)
                }
                .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.gs(14.5, .semibold)).foregroundStyle(.white).lineLimit(1)
                    if c.state == "active" {
                        TimelineView(.periodic(from: .now, by: 1)) { tl in
                            Text(callElapsed(c.since, now: tl.date))
                                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Color.green)
                        }
                    } else {
                        Text(c.state == "ringing" ? "Incoming call" : "Calling…")
                            .font(.gs(12)).foregroundStyle(c.state == "ringing" ? Color.green : .white.opacity(0.68))
                    }
                }
                Spacer(minLength: 0)
                if c.state == "ringing" {
                    Button { phone.answer() } label: {
                        Image(systemName: "phone.fill").font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white).frame(width: 38, height: 38).background(Color.green, in: Circle())
                    }
                    .buttonStyle(Pressable())
                }
                Button { phone.endCall() } label: {
                    Image(systemName: "phone.down.fill").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white).frame(width: 38, height: 38).background(Color.red, in: Circle())
                }
                .buttonStyle(Pressable())
            }
            .frame(maxHeight: .infinity)
            .onAppear { pulse = true }
        }
    }
}

// MARK: - Live Activity: Browser Continuation (Handoff)

private struct NotchHandoffView: View {
    @ObservedObject var handoff = Handoff.shared
    @ObservedObject var p = Palette.shared
    @State private var appeared = snapshotting

    var body: some View {
        let isPrivate = handoff.privateFromPhone
        let page = handoff.fromPhone
        let host = page?.url.host
        let appName = (isPrivate ? handoff.privateApp : page?.app) ?? ""
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                MShape.cookie9.shape
                    .fill(p.primaryContainer)
                    .frame(width: 46, height: 46)
                    .rotationEffect(.degrees(appeared ? 0 : -16))
                    .scaleEffect(appeared ? 1 : 0.72)
                Image(systemName: isPrivate ? "eye.slash.fill" : (appName.lowercased().contains("youtube") ? "play.rectangle.fill" : "safari.fill"))
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(p.onPrimaryContainer)
                    .frame(width: 46, height: 46)
                Image(systemName: "smartphone")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(p.onPrimary)
                    .frame(width: 17, height: 17)
                    .background(p.primary, in: Circle())
                    .offset(x: 3, y: 2)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 2) {
                Text(isPrivate ? "Private tab on \(Phone.shared.name)" : (page?.title ?? host ?? "Continue from \(Phone.shared.name)"))
                    .font(.gs(14, .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(isPrivate ? (handoff.privateApp ?? "Private browsing") : ([appName.isEmpty ? nil : appName, host].compactMap { $0 }.joined(separator: " · ")))
                    .font(.gs(12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
            .opacity(appeared ? 1 : 0)
            .offset(x: appeared ? 0 : -5)

            Spacer(minLength: 0)

            NotchIconButton(symbol: "arrow.up.forward", filled: true, help: "Open on Mac") {
                Handoff.shared.open()
            }
        }
        .frame(maxHeight: .infinity)
        .onAppear {
            appeared = false
            withAnimation(.spring(response: 0.40, dampingFraction: 0.68)) { appeared = true }
        }
    }
}

// MARK: - Live Activity: Quick Continuity Toasts (Camera, Screenshot, Clipboard)

private struct NotchToastView: View {
    @ObservedObject var island = NotchIsland.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        if let t = island.toast {
            HStack(spacing: 14) {
                ZStack {
                    MShape.cookie9.shape.fill(p.primaryContainer)
                    Image(systemName: t.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(p.onPrimaryContainer)
                }
                .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).font(.gs(14, .semibold)).foregroundStyle(.white).lineLimit(1)
                    if !t.subtitle.isEmpty {
                        Text(t.subtitle).font(.gs(12)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let action = t.actionTitle, let run = t.run {
                    Button(action) {
                        island.dismissToast()
                        run()
                    }
                    .buttonStyle(FilledButton())
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// Compact circular icon action button used across notch live activities.
private struct NotchIconButton: View {
    let symbol: String
    let filled: Bool
    let help: String
    let action: () -> Void
    @ObservedObject var p = Palette.shared

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(filled ? p.onPrimary : .white.opacity(0.92))
                .frame(width: 36, height: 36)
                .background(filled ? p.primary : Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(Pressable())
        .help(help)
    }
}

/// Skips AppKit drop registration during offscreen `ImageRenderer` snapshots.
private struct NotchDropModifier: ViewModifier {
    @Binding var isTargeted: Bool
    let onDrop: ([NSItemProvider]) -> Bool

    func body(content: Content) -> some View {
        if snapshotting {
            content
        } else {
            content.onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: onDrop)
        }
    }
}
