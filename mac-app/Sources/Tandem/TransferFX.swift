import AppKit
import SwiftUI

/// The moment a transfer starts: an Android-flavoured take on NameDrop. A shockwave
/// bursts across the screen with glitter riding the wavefront and the screen edges glow,
/// then it settles into a card with Material 3's wavy progress indicator, which turns
/// into a check when the transfer finishes.
final class TransferFX: ObservableObject {
    static let shared = TransferFX()

    struct Job: Equatable {
        var toPhone: Bool
        var title: String
        var total: Int64
        var done: Int64 = 0
        var finished = false
        var failed = false
        var cancelled = false
        var file: URL?
        var started = Date()
    }

    @Published var job: Job?
    @Published var waveStart = Date.distantPast

    private var wave: NSWindow?
    private var hideWork: DispatchWorkItem?

    /// A new transfer, or more files joining the one on screen.
    func begin(toPhone: Bool, title: String, bytes: Int64) {
        hideWork?.cancel()
        if var j = job, !j.finished, j.toPhone == toPhone {
            j.total += bytes
            j.title = "\(fileCount(j.title) + 1) files"
            job = j
            return
        }
        job = Job(toPhone: toPhone, title: title, total: max(bytes, 1))
        waveStart = Date()
        showWave()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in self?.showCard() }
    }

    func progress(_ bytes: Int64) {
        guard var j = job, !j.finished else { return }
        j.done = min(j.total, j.done + bytes)
        job = j
    }

    func finish(ok: Bool, file: URL? = nil, cancelled: Bool = false) {
        guard var j = job, !j.finished else { return }
        if ok { j.done = j.total }
        j.finished = true
        j.failed = !ok
        j.cancelled = cancelled
        j.file = file ?? j.file
        withAnimation(.m3Bouncy) { job = j }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (j.toPhone ? 2.2 : 4), execute: work)
    }

    func dismiss() {
        withAnimation(.m3) { job = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard self?.job == nil else { return }
            HeadsUp.shared.settle()
        }
    }

    private func fileCount(_ title: String) -> Int {
        Int(title.split(separator: " ").first ?? "") ?? 1
    }

    private func showWave() {
        guard let screen = NSScreen.main else { return }
        let w = wave ?? {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.ignoresMouseEvents = true
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.contentView = NSHostingView(rootView: WaveView())
            return w
        }()
        wave = w
        w.setFrame(screen.frame, display: false)
        w.orderFrontRegardless()
        NSSound(named: "Pop")?.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + WaveView.duration) { w.orderOut(nil) }
    }

    private func showCard() {
        HeadsUp.shared.present()
    }
}

/// Full-screen wavy glitter wavefronts + edge glow. Drawn in one Canvas per frame.
struct WaveView: View {
    static let duration = 2.3
    @ObservedObject var fx = TransferFX.shared
    @ObservedObject var p = Palette.shared

    private struct Spark {
        let angle: Double, lag: Double, size: Double, twinkle: Double, star: Bool, hue: Int
    }

    private static let sparks: [Spark] = (0 ..< 900).map { i in
        var g = SystemRandomNumberGenerator()
        return Spark(angle: Double.random(in: 0 ... .pi, using: &g), lag: Double.random(in: -0.12 ... 0.06, using: &g),
                     size: Double.random(in: 1.2 ... 3.6, using: &g), twinkle: Double.random(in: 0 ... 6.28, using: &g),
                     star: i % 4 == 0, hue: i % 3)
    }

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSince(fx.waveStart)
            Canvas { ctx, size in
                guard t >= 0, t < Self.duration else { return }
                let fade = max(0, 1 - t / Self.duration)
                let colors = [Color.white, p.primary, Palette.shared.dark ? p.onPrimaryContainer : p.primaryContainer]

                // A soft glow behind the notch (or top-right when notch is off).
                let glow = sin(min(t / 0.9, 1) * .pi) * fade
                var corner = ctx
                corner.addFilter(.blur(radius: 60))
                let originX: CGFloat = NotchIsland.enabled ? size.width / 2 : size.width - 200
                corner.fill(Path(ellipseIn: CGRect(x: originX - 220, y: -260, width: 440, height: 440)),
                            with: .color(p.primary.opacity(0.45 * glow)))

                // Android's charging ripple, glitter only: three wavy wavefronts of twinkling
                // sparkle roll out from the origin, each trailing the last. No solid rings.
                let origin = CGPoint(x: originX, y: -24)
                let reach = min(hypot(size.width, size.height) * 0.75, 1300)
                for (k, delay) in [0.0, 0.2, 0.38].enumerated() {
                    let x = min(max((t - delay) / 1.9, 0), 1)
                    guard x > 0 else { continue }
                    let e = 1 - pow(1 - x, 1.7) // quick start like the charging ripple, easing out
                    let r = 30 + e * reach
                    let strength = (k == 0 ? 1 : 0.6 - 0.15 * Double(k)) * (1 - x) * fade
                    let band = 150 * (1 - 0.5 * e)
                    let amp = 26 * (1 - 0.6 * e) // the wave calms as it travels, but never goes flat
                    let kk = Double(k)
                    for (i, s) in Self.sparks.enumerated() where k == 0 || i % (k + 1) == 0 {
                        let depth = Double(i % 7) / 7 // 0 = leading edge, 1 = back of the band
                        let a = s.angle
                        let wave = (sin(a * (9 + kk * 3) + t * 5) + 0.6 * sin(a * 17 - t * 7)) * amp
                        let rr = r + wave - band * 0.9 * depth + s.lag * 60
                        let px = origin.x + cos(a) * rr, py = origin.y + sin(a) * rr
                        guard px > -10, px < size.width + 10, py > -10, py < size.height + 10 else { continue }
                        let tw = pow(sin(t * 22 + s.twinkle + depth * 9 + kk), 2)
                        let alpha = min(1, tw * strength * 1.5 * (1 - depth * 0.55))
                        guard alpha > 0.06 else { continue }
                        let c = colors[s.hue].opacity(alpha)
                        let sz = s.size * (0.5 + tw * 0.7)
                        if s.star, depth < 0.3, k == 0 {
                            var star = Path()
                            star.addRoundedRect(in: CGRect(x: px - sz * 2.2, y: py - 0.5, width: sz * 4.4, height: 1), cornerSize: CGSize(width: 0.5, height: 0.5))
                            star.addRoundedRect(in: CGRect(x: px - 0.5, y: py - sz * 2.2, width: 1, height: sz * 4.4), cornerSize: CGSize(width: 0.5, height: 0.5))
                            ctx.fill(star, with: .color(c))
                        }
                        ctx.fill(Path(ellipseIn: CGRect(x: px - sz / 2, y: py - sz / 2, width: sz, height: sz)), with: .color(c))
                    }
                }
            }
        }
        .ignoresSafeArea()
    }
}

/// The settled card: shape, name, direction, wavy progress → check.
struct TransferCard: View {
    @ObservedObject var fx = TransferFX.shared
    @ObservedObject var phone = Phone.shared
    @ObservedObject var p = Palette.shared

    var body: some View {
        Group {
            if let j = fx.job {
                HStack(spacing: 14) {
                    ZStack {
                        (j.finished ? MShape.cookie9 : MShape.cookie4).shape
                            .fill(j.failed ? Color.red.opacity(0.8) : p.primary)
                        Image(systemName: j.failed ? "exclamationmark" : j.finished ? "checkmark" : (j.toPhone ? "arrow.up" : "arrow.down"))
                            .font(.system(size: 18, weight: .bold)).foregroundStyle(p.onPrimary)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .frame(width: 48, height: 48)
                    .rotationEffect(.degrees(j.finished ? 0 : -20))
                    .scaleEffect(j.finished ? 1.08 : 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(j.title).font(.gs(15, .medium)).foregroundStyle(p.onSurface).lineLimit(1)
                        Text(status(j)).font(.gs(13)).foregroundStyle(p.onSurfaceVariant).lineLimit(1)
                            .contentTransition(.opacity)
                        if !j.finished {
                            WavyProgress(progress: Double(j.done) / Double(max(j.total, 1)))
                                .frame(height: 12)
                                .transition(.opacity)
                        }
                    }
                    Spacer(minLength: 0)
                    if !j.finished {
                        Button { phone.cancelTransfers() } label: {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(p.onSurface)
                                .frame(width: 34, height: 34).background(p.cardHigh, in: Circle())
                        }
                        .buttonStyle(Pressable()).help("Cancel")
                    }
                    if j.finished, !j.toPhone, let f = j.file, !j.failed {
                        Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([f]) }
                            .buttonStyle(FilledButton(tonal: true))
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(16)
                .glass(26)
                .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
                .transition(.move(edge: .trailing).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
            }
        }
    }

    private func status(_ j: TransferFX.Job) -> String {
        if j.cancelled { return "Cancelled" }
        if j.failed { return "Didn't finish" }
        if j.finished { return j.toPhone ? "Sent to \(phone.name)" : "Saved to Downloads" }
        let pct = Int(Double(j.done) / Double(max(j.total, 1)) * 100)
        return (j.toPhone ? "Sending to \(phone.name)" : "Receiving from \(phone.name)") + " · \(pct)%"
    }
}

/// Material 3 Expressive wavy linear progress: the filled part is a travelling sine
/// wave, the rest a flat track, with a small gap between them.
struct WavyProgress: View {
    var progress: Double
    var waving = true
    @ObservedObject var p = Palette.shared

    /// Material 3 Expressive: what's done is the waving line, from the left; what's left is
    /// the flat track after a small gap, ending in a stop dot. The wave eases in from flat at
    /// its start and settles flat into its end, so neither end hooks.
    var body: some View {
        TimelineView(.animation) { tl in
            let phase = tl.date.timeIntervalSinceReferenceDate * 7
            Canvas { ctx, size in
                let mid = size.height / 2
                let x1 = max(0, min(1, progress)) * size.width
                let amp = waving ? min(3.2, size.height / 3) : 0
                if x1 > 0.5 {
                    var wave = Path()
                    wave.move(to: CGPoint(x: 2, y: mid))
                    var x: CGFloat = 2
                    while x <= x1 {
                        let ease = min(1, x / 14) * min(1, max(0, (x1 - x) / 10))
                        wave.addLine(to: CGPoint(x: x, y: mid + sin(x / 4.2 - phase) * amp * ease))
                        x += 1
                    }
                    ctx.stroke(wave, with: .color(p.primary), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                }
                if x1 + 8 < size.width {
                    var track = Path()
                    track.move(to: CGPoint(x: x1 + (x1 > 0.5 ? 8 : 2), y: mid))
                    track.addLine(to: CGPoint(x: size.width - 2, y: mid))
                    ctx.stroke(track, with: .color(p.primaryContainer), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    ctx.fill(Path(ellipseIn: CGRect(x: size.width - 4, y: mid - 2, width: 4, height: 4)), with: .color(p.primary))
                }
            }
        }
        .animation(.m3, value: progress)
    }
}
