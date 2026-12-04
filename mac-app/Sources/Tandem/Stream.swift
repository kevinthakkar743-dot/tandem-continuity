import AVFoundation
import AppKit
import CoreMedia
import CryptoKit
import Darwin

// scrcpy 5.0.1 wire protocol (doc/develop.md, app/src/demuxer.c, control_msg.c, device_msg.c).

let scrcpyVersion = "5.0.1"
let codecH264: UInt32 = 0x6832_3634
let codecH265: UInt32 = 0x6832_3635
let codecRaw: UInt32 = 0x0072_6177

func be16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) << 8 | Int(b[o + 1]) }
func be32(_ b: [UInt8], _ o: Int) -> UInt32 {
    UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3])
}
func be64(_ b: [UInt8], _ o: Int) -> UInt64 { UInt64(be32(b, o)) << 32 | UInt64(be32(b, o + 4)) }

/// A blocking TCP connection: to 127.0.0.1 (an adb forward), or to the phone's helper,
/// with every byte sealed (see [Seal]).
final class Conn {
    let fd: Int32
    private let writeLock = NSLock()
    private var closed = false
    private let seal: Seal?
    private var inbox = [UInt8]()
    private var inboxAt = 0

    init?(host: String = "127.0.0.1", port: UInt16, seal: Seal? = nil) {
        self.seal = seal
        fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return nil }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            Darwin.close(fd)
            return nil
        }
        // Non-blocking connect, so an unreachable phone fails in seconds, not a minute.
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        if !ok, errno == EINPROGRESS {
            var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            ok = poll(&p, 1, 4000) == 1 && getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0 && err == 0
        }
        _ = fcntl(fd, F_SETFL, flags)
        if !ok {
            Darwin.close(fd)
            return nil
        }
        var one: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        if seal != nil {
            // The phone can vanish without a FIN (its hotspot switched off): notice in ~10 s.
            var idle: Int32 = 5, interval: Int32 = 2, count: Int32 = 3, drop: Int32 = 10
            let size = socklen_t(MemoryLayout<Int32>.size)
            setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, size)
            setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, size)
            setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &interval, size)
            setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &count, size)
            setsockopt(fd, IPPROTO_TCP, TCP_RXT_CONNDROPTIME, &drop, size)
        }
        if seal != nil, !write(Array("hello".utf8)) { // proves this Mac holds the key
            Darwin.close(fd)
            return nil
        }
    }

    private func readRaw(_ n: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, n - got) }
            if r <= 0 { return nil }
            got += r
        }
        return buf
    }

    func read(_ n: Int) -> [UInt8]? {
        guard let seal else { return readRaw(n) }
        while inbox.count - inboxAt < n {
            guard let h = readRaw(4) else { return nil }
            let len = Int(be32(h, 0))
            guard len >= 16, len <= Seal.maxPlain + 16, let frame = readRaw(len), let plain = seal.open(frame) else { return nil }
            if inboxAt > 0 {
                inbox.removeFirst(inboxAt)
                inboxAt = 0
            }
            inbox += plain
        }
        let out = Array(inbox[inboxAt ..< inboxAt + n])
        inboxAt += n
        return out
    }

    @discardableResult
    func write(_ data: [UInt8]) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let seal else { return writeRaw(data) }
        var at = 0
        repeat {
            let piece = Array(data[at ..< min(data.count, at + Seal.maxPlain)])
            guard let frame = seal.seal(piece) else { return false }
            let n = UInt32(frame.count)
            guard writeRaw([UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] + frame) else { return false }
            at += piece.count
        } while at < data.count
        return true
    }

    private func writeRaw(_ data: [UInt8]) -> Bool {
        var sent = 0
        while sent < data.count {
            let r = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + sent, data.count - sent) }
            if r <= 0 { return false }
            sent += r
        }
        return true
    }

    func close() {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !closed else { return }
        closed = true
        shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
    }

    deinit { close() }
}

/// AES-256-GCM frames for mirroring through the phone's helper (hotspot/src/TandemHotspot.java,
/// class Mirror): u32 length + ciphertext + tag. Nonce: the connection's index, the direction
/// (0 phone→Mac, 1 Mac→phone), two zero bytes, a u64 counter per direction.
final class Seal {
    static let maxPlain = 1 << 16
    private let key: SymmetricKey
    private let index: UInt8
    private var sent: UInt64 = 0 // under Conn's write lock
    private var received: UInt64 = 0 // the reading thread only

    init(key: SymmetricKey, index: UInt8) {
        self.key = key
        self.index = index
    }

    private func nonce(_ direction: UInt8, _ counter: UInt64) -> AES.GCM.Nonce {
        var n: [UInt8] = [index, direction, 0, 0]
        for i in 0 ..< 8 { n.append(UInt8(truncatingIfNeeded: counter >> (56 - 8 * UInt64(i)))) }
        return try! AES.GCM.Nonce(data: n)
    }

    func seal(_ plain: [UInt8]) -> [UInt8]? {
        defer { sent += 1 }
        guard let box = try? AES.GCM.seal(plain, using: key, nonce: nonce(1, sent)) else { return nil }
        return Array(box.ciphertext) + Array(box.tag)
    }

    func open(_ frame: [UInt8]) -> [UInt8]? {
        defer { received += 1 }
        guard let box = try? AES.GCM.SealedBox(nonce: nonce(0, received), ciphertext: frame[..<(frame.count - 16)], tag: frame[(frame.count - 16)...]),
              let plain = try? AES.GCM.open(box, using: key) else { return nil }
        return Array(plain)
    }
}

extension Data {
    /// Bytes from lowercase or uppercase hex; nil if it isn't hex.
    init?(hexString s: String) {
        guard s.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        var it = s.makeIterator()
        while let a = it.next(), let b = it.next() {
            guard let x = UInt8(String([a, b]), radix: 16) else { return nil }
            out.append(x)
        }
        self.init(out)
    }
}

/// Where to mirror from without adb: the phone's helper, at the link's address.
struct HelperMirror {
    var host: String
    var port: UInt16
    var key: Data
}

/// Diagnostics, appended to ~/Library/Logs/Tandem.log.
func log(_ s: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Tandem.log")
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        try? h.close()
    } else {
        try? Data(line.utf8).write(to: url)
    }
}

@discardableResult
func adb(_ args: [String], adbPath: String) -> (code: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: adbPath)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

struct Options {
    var adb = "adb"
    var serial = ""
    var server = ""
    var title = "Phone"
    var codec = "h265"
    var fps = 120
    var maxSize = 0
    var audio = true
    var screenOff = false
    var font: String?
    /// Set: mirror through the phone's helper instead of adb.
    var helper: HelperMirror?

    static func parse(_ args: [String]) -> Options {
        var o = Options()
        var i = 1
        func next() -> String { i += 1; return i < args.count ? args[i] : "" }
        while i < args.count {
            switch args[i] {
            case "--adb": o.adb = next()
            case "--serial": o.serial = next()
            case "--server": o.server = next()
            case "--title": o.title = next()
            case "--codec": o.codec = next()
            case "--fps": o.fps = Int(next()) ?? 120
            case "--max-size": o.maxSize = Int(next()) ?? 0
            case "--no-audio": o.audio = false
            case "--screen-off": o.screenOff = true
            case "--font": o.font = next()
            default: break
            }
            i += 1
        }
        return o
    }
}

/// One mirroring session: starts scrcpy-server on the phone and owns its sockets.
final class Session {
    let opts: Options
    private var server: Process?
    private var port: UInt16 = 0
    private(set) var control: Conn?
    private var video: Conn?
    private var audio: Conn?
    private let remoteJar = "/data/local/tmp/tandem-mirror.jar"

    var onSize: ((Int, Int) -> Void)?
    var onClipboard: ((String) -> Void)?
    var onEnd: ((String?) -> Void)?
    let sink: VideoSink
    private var audioSink: AudioSink?

    init(opts: Options, sink: VideoSink) {
        self.opts = opts
        self.sink = sink
    }

    func start() {
        Thread { self.run() }.start()
    }

    private func run() {
        let open: (UInt8) -> Conn?
        let tries: Int
        if let h = opts.helper {
            // One try: the helper holds each connection until the server takes it.
            let key = SymmetricKey(data: h.key)
            open = { Conn(host: h.host, port: h.port, seal: Seal(key: key, index: $0)) }
            tries = 1
        } else {
            guard startOverAdb() else { return }
            open = { _ in Conn(port: self.port) }
            tries = 100
        }

        // With a forward tunnel, connect() always succeeds; the dummy byte proves the server is up.
        var first: Conn?
        for _ in 0 ..< tries {
            if let c = open(0), c.read(1) != nil { first = c; break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let v = first else { return fail("The phone didn't start mirroring. Is it unlocked?") }
        video = v
        var next: UInt8 = 1
        if opts.audio {
            audio = open(next)
            next += 1
        }
        control = open(next)
        guard control != nil, v.read(64) != nil else { return fail("Mirroring connection failed") }

        if let c = control { Thread { self.readDeviceMessages(c) }.start() }
        if let a = audio { Thread { self.readAudio(a) }.start() }
        if opts.screenOff { setDisplayPower(false) }
        readVideo(v)
    }

    /// Pushes and starts scrcpy-server over adb, behind an adb forward on [port].
    private func startOverAdb() -> Bool {
        let scid = String(format: "%08x", Int32.random(in: 0 ..< Int32.max))
        guard adb(["-s", opts.serial, "push", opts.server, remoteJar], adbPath: opts.adb).code == 0 else {
            fail("Couldn't copy the mirroring server to the phone")
            return false
        }
        let fwd = adb(["-s", opts.serial, "forward", "tcp:0", "localabstract:scrcpy_\(scid)"], adbPath: opts.adb)
        guard let p = UInt16(fwd.out) else {
            fail("adb forward failed: \(fwd.out)")
            return false
        }
        port = p

        var args = [
            "-s", opts.serial, "shell", "CLASSPATH=\(remoteJar)", "app_process", "/",
            "com.genymobile.scrcpy.Server", scrcpyVersion,
            "scid=\(scid)", "log_level=info", "tunnel_forward=true", "control=true",
            "video_codec=\(opts.codec)", "video_bit_rate=24000000", "max_fps=\(opts.fps)",
            "clipboard_autosync=false", "stay_awake=true", "power_on=true",
        ]
        if opts.maxSize > 0 { args.append("max_size=\(opts.maxSize)") }
        args.append(opts.audio ? "audio_codec=raw" : "audio=false")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: opts.adb)
        proc.arguments = args
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = out
        out.fileHandleForReading.readabilityHandler = { h in
            if let s = String(data: h.availableData, encoding: .utf8), !s.isEmpty { FileHandle.standardError.write(Data(("[server] " + s).utf8)) }
        }
        do { try proc.run() } catch {
            fail("Couldn't start adb")
            return false
        }
        server = proc
        return true
    }

    private func readVideo(_ c: Conn) {
        guard let id = c.read(4) else { return fail(nil) }
        let codec = be32(id, 0)
        guard codec == codecH264 || codec == codecH265 else { return fail("This phone can't encode \(opts.codec)") }
        sink.codec = codec
        while let header = c.read(12) {
            if header[0] & 0x80 != 0 { // session packet: new capture size (e.g. rotation)
                let w = Int(be32(header, 4)), h = Int(be32(header, 8))
                log("video session \(w)x\(h)")
                DispatchQueue.main.async { self.onSize?(w, h) }
                continue
            }
            let flags = be64(header, 0)
            let len = Int(be32(header, 8))
            guard let payload = c.read(len) else { break }
            if flags & (1 << 62) != 0 {
                sink.configure(payload)
            } else if sink.enqueue(payload) == false {
                send([17]) // RESET_VIDEO: ask for a fresh keyframe after a decoder error
            }
        }
        fail(nil)
    }

    private func readAudio(_ c: Conn) {
        guard let id = c.read(4), be32(id, 0) == codecRaw else { return }
        let sink = AudioSink()
        audioSink = sink
        while let header = c.read(12) {
            let flags = be64(header, 0)
            let len = Int(be32(header, 8))
            guard let payload = c.read(len) else { break }
            if flags & (1 << 62) == 0 { sink.push(payload) }
        }
    }

    private func readDeviceMessages(_ c: Conn) {
        while let type = c.read(1) {
            switch type[0] {
            case 0:
                guard let l = c.read(4), let text = c.read(Int(be32(l, 0))) else { return }
                let s = String(decoding: text, as: UTF8.self)
                DispatchQueue.main.async { self.onClipboard?(s) }
            case 1:
                _ = c.read(8)
            case 2:
                guard let h = c.read(4) else { return }
                _ = c.read(be16(h, 2))
            default:
                return
            }
        }
    }

    // MARK: control messages

    func send(_ bytes: [UInt8]) {
        guard let c = control else { return }
        DispatchQueue.global(qos: .userInteractive).async { c.write(bytes) }
    }

    func setDisplayPower(_ on: Bool) { send([10, on ? 1 : 0]) }

    private var ended = false
    private func fail(_ message: String?) {
        if ended { return }
        ended = true
        DispatchQueue.main.async { self.onEnd?(message) }
    }

    func stop() {
        ended = true
        if opts.screenOff { control?.write([10, 1]) } // turn the phone screen back on
        video?.close()
        audio?.close()
        control?.close()
        server?.terminate()
        if port != 0 { adb(["-s", opts.serial, "forward", "--remove", "tcp:\(port)"], adbPath: opts.adb) }
    }
}

/// Hardware decode + display in one step: compressed frames go straight to
/// AVSampleBufferDisplayLayer and are shown the moment they're decoded.
final class VideoSink {
    let layer = AVSampleBufferDisplayLayer()
    var codec: UInt32 = codecH265
    private var format: CMVideoFormatDescription?
    var onFirstFrame: (() -> Void)?
    private var shownFirst = false
    private var frames = 0

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
    }

    private func nalType(_ nal: ArraySlice<UInt8>) -> Int {
        guard let b = nal.first else { return -1 }
        return codec == codecH265 ? Int((b >> 1) & 0x3F) : Int(b & 0x1F)
    }

    private func isParameterSet(_ type: Int) -> Bool {
        codec == codecH265 ? (32 ... 34).contains(type) : (type == 7 || type == 8)
    }

    func configure(_ data: [UInt8]) {
        let nals = splitAnnexB(data)
        let wanted: [Int] = codec == codecH265 ? [32, 33, 34] : [7, 8]
        let sets = wanted.compactMap { t in nals.first { nalType($0) == t } }.map { Array($0) }
        guard sets.count == wanted.count else { return }

        let pointers = sets.map { s -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: s.count)
            p.initialize(from: s, count: s.count)
            return p
        }
        defer { pointers.forEach { $0.deallocate() } }
        let ptrs = pointers.map { UnsafePointer($0) }
        let sizes = sets.map(\.count)
        var desc: CMFormatDescription?
        let status: OSStatus
        if codec == codecH265 {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: ptrs,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &desc)
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: ptrs,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
        }
        if status == noErr { format = desc }
    }

    /// Returns false when the renderer failed and needs a new keyframe.
    func enqueue(_ data: [UInt8]) -> Bool {
        guard let format else { return true }
        // Annex B (start codes) → length-prefixed NAL units, as VideoToolbox wants them.
        var avcc = [UInt8]()
        avcc.reserveCapacity(data.count + 16)
        for nal in splitAnnexB(data) where !isParameterSet(nalType(nal)) {
            let n = UInt32(nal.count)
            avcc += [UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]
            avcc += nal
        }
        if avcc.isEmpty { return true }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: avcc.count, flags: 0, blockBufferOut: &block) == noErr, let block else { return true }
        avcc.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count) }

        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
            let sample else { return true }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }

        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
            return false
        }
        renderer.enqueue(sample)
        frames += 1
        if frames % 300 == 1 { log("frames=\(frames) renderer=\(renderer.status.rawValue) bytes=\(data.count)") }
        if !shownFirst {
            shownFirst = true
            DispatchQueue.main.async { self.onFirstFrame?() }
        }
        return true
    }
}

/// Splits an Annex B byte stream on 00 00 01 / 00 00 00 01 start codes.
func splitAnnexB(_ d: [UInt8]) -> [ArraySlice<UInt8>] {
    var nals: [ArraySlice<UInt8>] = []
    var i = 0
    var start = -1
    let n = d.count
    while i + 2 < n {
        if d[i] == 0, d[i + 1] == 0, d[i + 2] == 1 {
            if start >= 0 {
                var end = i
                if end > start, d[end - 1] == 0 { end -= 1 } // 4-byte start code
                nals.append(d[start ..< end])
            }
            i += 3
            start = i
        } else {
            i += 1
        }
    }
    if start >= 0, start < n { nals.append(d[start ..< n]) }
    return nals
}

/// Plays the phone's audio (16-bit stereo PCM at 48 kHz) with a small, bounded buffer.
final class AudioSink {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!
    private let lock = NSLock()
    private var queued = 0

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try? engine.start()
        player.play()
    }

    func push(_ pcm: [UInt8]) {
        let frames = pcm.count / 4
        guard frames > 0 else { return }
        lock.lock()
        let backlog = queued
        lock.unlock()
        if backlog > 8 { return } // drop instead of letting latency build up
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        let l = buf.floatChannelData![0], r = buf.floatChannelData![1]
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0 ..< frames {
                l[i] = Float(Int16(littleEndian: s[2 * i])) / 32768
                r[i] = Float(Int16(littleEndian: s[2 * i + 1])) / 32768
            }
        }
        lock.lock()
        queued += 1
        lock.unlock()
        player.scheduleBuffer(buf) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.queued -= 1
            self.lock.unlock()
        }
    }
}
