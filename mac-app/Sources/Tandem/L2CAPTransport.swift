import CoreBluetooth
import Foundation

/// The link over a Bluetooth LE L2CAP channel (the phone listens, the Mac opens it), for
/// when the two aren't on the same network. Stream events arrive on the main run loop;
/// callbacks to the link go to its queue.
final class L2CAPTransport: NSObject, LinkTransport, StreamDelegate {
    let channel: CBL2CAPChannel
    private let queue: DispatchQueue
    private var inBuf = Data()
    private var pending: (n: Int, done: (Data?) -> Void)?
    private var outBuf = Data()
    private var queued: UInt64 = 0
    private var written: UInt64 = 0
    private var completions: [(end: UInt64, run: () -> Void)] = []
    private var onClose: (() -> Void)?
    private var closed = false

    private let input: InputStream
    private let output: OutputStream

    init(_ channel: CBL2CAPChannel, queue: DispatchQueue) {
        self.channel = channel
        self.queue = queue
        input = channel.inputStream
        output = channel.outputStream
    }

    var remoteHost: String? { nil }
    var bluetooth: Bool { true }

    func start(onClose: @escaping () -> Void) {
        DispatchQueue.main.async {
            self.onClose = onClose
            for s in [self.input as Stream, self.output as Stream] {
                s.delegate = self
                s.schedule(in: .main, forMode: .common)
                s.open()
            }
        }
    }

    func receive(_ n: Int, _ done: @escaping (Data?) -> Void) {
        DispatchQueue.main.async {
            guard !self.closed else { return self.queue.async { done(nil) } }
            self.pending = (n, done)
            self.drain()
        }
    }

    func send(_ data: Data, completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            guard !self.closed else { return }
            self.outBuf.append(data)
            self.queued += UInt64(data.count)
            self.completions.append((self.queued, completion))
            self.pump()
        }
    }

    func cancel() {
        DispatchQueue.main.async { self.shut() }
    }

    func stream(_ s: Stream, handle e: Stream.Event) {
        switch e {
        case .hasBytesAvailable:
            var buf = [UInt8](repeating: 0, count: 8192)
            while input.hasBytesAvailable {
                let n = input.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                inBuf.append(buf, count: n)
            }
            drain()
        case .hasSpaceAvailable:
            pump()
        case .errorOccurred, .endEncountered:
            shut()
        default:
            break
        }
    }

    private func drain() {
        guard let p = pending, inBuf.count >= p.n else { return }
        let d = inBuf.prefix(p.n)
        inBuf.removeFirst(p.n)
        pending = nil
        let data = Data(d)
        queue.async { p.done(data) }
    }

    private func pump() {
        let out = output
        while out.hasSpaceAvailable, !outBuf.isEmpty {
            let n = outBuf.withUnsafeBytes { out.write($0.bindMemory(to: UInt8.self).baseAddress!, maxLength: min($0.count, 4096)) }
            if n <= 0 { break }
            outBuf.removeFirst(n)
            written += UInt64(n)
        }
        while let c = completions.first, c.end <= written {
            completions.removeFirst()
            queue.async { c.run() }
        }
    }

    private func shut() {
        guard !closed else { return }
        closed = true
        for s in [input as Stream, output as Stream] {
            s.close()
            s.remove(from: .main, forMode: .common)
        }
        if let p = pending {
            pending = nil
            queue.async { p.done(nil) }
        }
        let c = onClose
        queue.async { c?() }
    }
}
