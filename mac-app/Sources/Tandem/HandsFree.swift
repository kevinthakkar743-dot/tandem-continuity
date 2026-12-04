import AppKit
import AVFoundation
import IOBluetooth

/// Call audio on the Mac: the Mac acts as the phone's Bluetooth Hands-Free unit (as a car
/// kit does), so a call answered or placed from the Mac uses its mic and speakers.
/// Setup is a one-time classic Bluetooth pairing (confirm the code on the phone). After
/// that Hands-Free connects only for calls taken on the Mac, so calls answered on the phone
/// stay on the phone.
final class HandsFree: NSObject, ObservableObject, IOBluetoothHandsFreeDeviceDelegate, IOBluetoothDevicePairDelegate {
    static let shared = HandsFree()

    enum State: Equatable { case notSetUp, pairing, ready, connecting, connected, audio }
    @Published private(set) var state: State = .notSetUp

    private var device: IOBluetoothDevice?
    private var hf: IOBluetoothHandsFreeDevice?
    private var pairing: IOBluetoothDevicePair?
    private var onConnected: [() -> Void] = []

    private var address: String? {
        get { UserDefaults.standard.string(forKey: "handsfree.address") }
        set { UserDefaults.standard.set(newValue, forKey: "handsfree.address") }
    }

    var isSetUp: Bool { state != .notSetUp && state != .pairing }

    override init() {
        super.init()
        guard !snapshotting else { return } // Offscreen previews have no Bluetooth permission.
        if let a = address, let d = IOBluetoothDevice(addressString: a), d.isPaired() {
            device = d
            state = .ready
        }
    }

    // MARK: setup

    /// This Mac's Bluetooth address ("AA:BB:…"), for the phone to pair with.
    static var macAddress: String? {
        IOBluetoothHostController.default()?.addressAsString()?.replacingOccurrences(of: "-", with: ":").uppercased()
    }

    /// Asks the phone to pair (it shows "Talk from your Mac", then Android's Pair dialog),
    /// with this Mac's Bluetooth settings open so its Connect prompt shows too.
    func setUp() {
        guard Phone.shared.connected, let mac = Self.macAddress else {
            HeadsUp.shared.info("Connect your phone first", "Call audio is set up from your phone.", action: nil, run: nil)
            return
        }
        if isSetUp { return }
        log("handsfree: asking the phone to pair")
        state = .pairing
        Phone.shared.send(["t": "bt_pair", "address": mac])
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Bluetooth")!)
        HeadsUp.shared.info("Tap Pair on your phone", "If this Mac asks, click Connect.", action: nil, run: nil)
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            tries += 1
            guard let self else { return t.invalidate() }
            if self.isSetUp || self.findPaired(name: nil) {
                t.invalidate()
            } else if tries > 90 {
                t.invalidate()
                log("handsfree: pairing not done in 3 minutes")
                if self.state == .pairing { self.state = .notSetUp }
            }
        }
    }

    /// The phone says it's paired with us, and what its Bluetooth name is.
    func phonePaired(name: String) {
        if state == .ready || state == .connected || state == .audio { return }
        _ = findPaired(name: name)
    }

    /// The paired phone, by its remembered address or its Bluetooth name.
    @discardableResult
    private func findPaired(name: String?) -> Bool {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        guard let d = paired.first(where: { d in
            (address.map { d.addressString?.replacingOccurrences(of: "-", with: ":").uppercased() == $0.uppercased() } ?? false)
                || (name != nil && d.name == name)
        }) else { return false }
        device = d
        address = d.addressString?.replacingOccurrences(of: "-", with: ":").uppercased()
        if state != .ready {
            state = .ready
            log("handsfree: paired")
            HeadsUp.shared.info("Call audio is set up", "Calls you answer or place on this Mac use its mic and speakers.", action: nil, run: nil)
        }
        return true
    }

    func devicePairingUserConfirmationRequest(_ sender: Any!, numericValue: BluetoothNumericValue) {
        // The phone shows the same code; confirming there completes it.
        log("handsfree: confirm code \(numericValue) on the phone")
        HeadsUp.shared.info("Confirm on your phone", String(format: "Pair with this Mac: code %06u", numericValue), action: nil, run: nil)
        // Answer after the callback returns (answering inside it is ignored on some versions).
        let pair = (sender as? IOBluetoothDevicePair) ?? pairing
        log("handsfree: confirming on the Mac (\(pair == nil ? "no pairing object" : "ok"))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { pair?.replyUserConfirmation(true) }
    }

    func devicePairingStarted(_ sender: Any!) { log("handsfree: pairing started") }
    func devicePairingConnecting(_ sender: Any!) { log("handsfree: pairing connecting") }
    func devicePairingConnected(_ sender: Any!) { log("handsfree: pairing connected") }
    func devicePairingUserPasskeyNotification(_ sender: Any!, passkey: BluetoothPasskey) { log("handsfree: passkey \(passkey)") }
    func deviceSimplePairingComplete(_ sender: Any!, status: BluetoothHCIEventStatus) { log("handsfree: simple pairing complete (\(status))") }

    func devicePairingPINCodeRequest(_ sender: Any!) {
        log("handsfree: phone asked for a PIN")
    }

    func devicePairingFinished(_ sender: Any!, error: IOReturn) {
        pairing = nil
        log("handsfree: pairing finished (\(error))")
        if error == kIOReturnSuccess {
            state = .ready
            HeadsUp.shared.info("Call audio is set up", "Calls you answer or place on this Mac use its mic and speakers.", action: nil, run: nil)
        } else {
            state = .notSetUp
        }
    }

    // MARK: connecting for a call

    /// Connects Hands-Free, then runs [then] (answer or dial), so the call's audio comes here.
    func connect(then: @escaping () -> Void) {
        guard let device else { return then() }
        AVCaptureDevice.requestAccess(for: .audio) { ok in if !ok { log("handsfree: no microphone access") } }
        if state == .connected || state == .audio { return then() }
        onConnected.append(then)
        guard state != .connecting else { return }
        state = .connecting
        log("handsfree: connecting")
        let h = IOBluetoothHandsFreeDevice(device: device, delegate: self)
        // Narrowband (CVSD) only: no codec negotiation, so the phone picks the codec every
        // Hands-Free unit supports instead of wideband, which the Mac's side refused.
        h?.supportedFeatures = IOBluetoothHandsFreeDeviceFeatures.cliPresentation.rawValue
            | IOBluetoothHandsFreeDeviceFeatures.enhancedCallStatus.rawValue
            | IOBluetoothHandsFreeDeviceFeatures.remoteVolumeControl.rawValue
            | IOBluetoothHandsFreeDeviceFeatures.ecAndOrNRFunction.rawValue
        hf = h
        h?.connect()
        // Don't hold the call hostage: go ahead on the phone if Hands-Free doesn't come up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.state == .connecting else { return }
            log("handsfree: didn't connect in time")
            self.state = .ready
            self.flush()
        }
    }

    /// After the call: let go, so the next call rings on the phone as usual.
    func release() {
        guard state == .connected || state == .audio || state == .connecting else { return }
        hf?.disconnect()
    }

    @Published private(set) var muted = false
    func setMuted(_ m: Bool) {
        hf?.isInputMuted = m
        muted = m
    }

    func audioToMac() { hf?.transferAudioToComputer() }
    func audioToPhone() { hf?.transferAudioToPhone() }

    private func flush() {
        let pending = onConnected
        onConnected = []
        pending.forEach { $0() }
    }

    // MARK: IOBluetoothHandsFreeDelegate

    func handsFree(_ device: IOBluetoothHandsFree!, connected status: NSNumber!) {
        log("handsfree: connected (\(status.intValue))")
        if status.intValue == 0 {
            state = .connected
        } else {
            state = .ready
        }
        flush()
    }

    func handsFree(_ device: IOBluetoothHandsFree!, disconnected status: NSNumber!) {
        log("handsfree: disconnected (\(status.intValue))")
        state = device == nil ? .notSetUp : .ready
        hf = nil
    }

    func handsFree(_ device: IOBluetoothHandsFree!, scoConnectionOpened status: NSNumber!) {
        log("handsfree: audio on the Mac (\(status.intValue)) phone features \(String(device.deviceSupportedFeatures, radix: 2)) ours \(String(device.supportedFeatures, radix: 2))")
        if status.intValue == 0 { state = .audio }
    }

    func handsFree(_ device: IOBluetoothHandsFree!, scoConnectionClosed status: NSNumber!) {
        log("handsfree: audio left the Mac (\(status.intValue))")
        if state == .audio { state = .connected }
    }

    func handsFree(_ device: IOBluetoothHandsFreeDevice!, isServiceAvailable serviceAvailable: NSNumber!) {
        log("handsfree: service \(serviceAvailable.intValue)")
    }

    func handsFree(_ device: IOBluetoothHandsFreeDevice!, isCallActive callActive: NSNumber!) {
        log("handsfree: call active \(callActive.intValue)")
        guard callActive.intValue == 1 else { return }
        // The phone says the call connected: show it as on call, and ask for the audio here.
        if var c = Phone.shared.call, c.state != "active" {
            c.state = "active"
            c.since = Date()
            Phone.shared.call = c
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, let hf = self.hf, !hf.isSCOConnected() else { return }
            log("handsfree: asking for the call's audio")
            hf.connectSCO()
        }
    }
}
