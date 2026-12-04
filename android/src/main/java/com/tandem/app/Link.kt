package com.tandem.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import com.tandem.shared.LINK_PORT
import com.tandem.shared.Msg
import com.tandem.shared.decodeMsg
import com.tandem.shared.encode
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.withTimeoutOrNull
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.IOException
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.random.Random

/**
 * The phone's end of Tandem Link v1: a direct, encrypted TCP connection to the paired
 * Mac (see PLAN.md). Finds the Mac with NSD, falls back to the address stored at
 * pairing, and retries every 3 s. [LinkService] keeps the process alive.
 */
object Link {
    enum class State { Unpaired, Looking, Connected }

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _state = MutableStateFlow(State.Unpaired)
    val state: StateFlow<State> = _state
    val connected get() = _state.value == State.Connected

    /** The link runs over Bluetooth (not on the same network). */
    val viaBluetooth = MutableStateFlow(false)

    /** The Mac's latest `mac_state`. Kept after the link drops, so the UI can show it dimmed while reconnecting. */
    val macState = MutableStateFlow<Msg.MacState?>(null)

    /** When the link went down or the search (re)started (elapsedRealtime ms): drives the 10 s / 30 s escalation. */
    val downSince = MutableStateFlow(SystemClock.elapsedRealtime())
    /** The link dropped from Connected (rather than never coming up): "Reconnecting…" for the first 20 s. */
    val dropped = MutableStateFlow(false)
    /** Epoch ms the link was last up, persisted; 0 = never. */
    val lastConnectedAt = MutableStateFlow(0L)
    /** The Mac answered with a different key: its first frame didn't decrypt, or it hung up right after hello 3 times. */
    val mismatch = MutableStateFlow(false)
    private var hangups = 0

    lateinit var app: Context
        private set
    private var started = false
    private val wake = Channel<Unit>(Channel.CONFLATED)
    private var lastStatus: Msg.Status? = null

    /** A file frame; [written] runs on the writer once its bytes are on the socket. */
    private class Out(val bytes: ByteArray, val transferId: Int, val written: (() -> Unit)? = null)

    /** The live connection's outgoing queues: control messages jump ahead of file data. */
    /**
     * One link. [close] ends it from outside; [bluetooth]: it runs over Bluetooth, not Wi-Fi;
     * [peer]: the Mac's address on it (lanes come from the same address); [local]: this
     * phone's address on it.
     */
    private class Session(val close: () -> Unit, val bluetooth: Boolean, val peer: java.net.InetAddress? = null, val local: java.net.InetAddress? = null) {
        val control = Channel<ByteArray>(Channel.UNLIMITED)
        val data = Channel<Out>(8) // ~8 MB of file pieces queued, so the socket never waits
        val closed = CompletableDeferred<Unit>()
    }

    /** Outgoing transfers in flight, and the ones cancelled by either side. */
    private val sending: MutableSet<Int> = java.util.concurrent.ConcurrentHashMap.newKeySet()
    private val cancelled: MutableSet<Int> = java.util.concurrent.ConcurrentHashMap.newKeySet()

    @Volatile private var session: Session? = null
    private val transferIds = AtomicInteger(Random.nextInt(1, 1 shl 30))

    /** Packages whose icon the Mac already has on this connection. */
    val sentIcons: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()

    @Synchronized
    fun start(context: Context) {
        if (started) return
        started = true
        app = context.applicationContext
        lastConnectedAt.value = app.getSharedPreferences("tandem", 0).getLong("last_connected_at", 0L)
        app.registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) = sendStatus(force = false)
        }, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        History.load(app)
        Photos.watch(app)
        Controls.watch(app)
        Wallpapers.start(app)
        ConnectedMoment.watch(app)
        Handoff.start(app)
        Calls.start(app)
        Signal.start(app)
        scope.launch { loop() }
        scope.launch { listen() }
    }

    /** After pairing (or forgetting): drop the current attempt and try again now with the new key. */
    fun reconnect() {
        Ble.start(app, restart = true) // New pairing (new key) or none: the Bluetooth channel follows.
        mismatch.value = false
        hangups = 0
        retryNow()
    }

    /** "Try again": restart discovery and the escalation clock, and dial straight away. */
    fun retryNow() {
        downSince.value = SystemClock.elapsedRealtime()
        dropped.value = false
        Discovery.stop()
        session?.close?.invoke()
        wake.trySend(Unit)
    }

    fun networkChanged() {
        if (!started) return
        // A new interface (e.g. the hotspot coming up): retry now if down. The listener is bound
        // to every interface, so it keeps working; closing it here dropped the Mac's lanes.
        if (!connected) {
            Discovery.stop()
            wake.trySend(Unit)
        }
    }

    private fun markConnected() {
        val now = System.currentTimeMillis()
        lastConnectedAt.value = now
        app.getSharedPreferences("tandem", 0).edit().putLong("last_connected_at", now).apply()
    }

    /** (this phone, the Mac) addresses of a Wi-Fi link, as IPv4 text; null over Bluetooth or when down. */
    fun wifiAddresses(): Pair<String, String>? {
        val s = session ?: return null
        if (s.bluetooth) return null
        val local = s.local as? java.net.Inet4Address ?: return null
        val peer = s.peer as? java.net.Inet4Address ?: return null
        return local.hostAddress!! to peer.hostAddress!!
    }

    fun send(msg: Msg) {
        session?.control?.trySend(msg.encode().toByteArray())
    }

    private suspend fun loop() {
        while (true) {
            val pairing = Pairing.load(app)
            if (pairing == null) {
                _state.value = State.Unpaired
                Discovery.stop()
                wake.receive()
                continue
            }
            // A Wi-Fi link is up that the Mac opened (it's on this phone's hotspot, or dialled
            // in): nothing to look for. Saying "Looking" here made the phone flicker between
            // looking and connected every few seconds, and restart discovery each time.
            val live = session
            if (live != null && !live.bluetooth) {
                withTimeoutOrNull(3000) { wake.receive() }
                continue
            }
            if (_state.value == State.Unpaired) downSince.value = SystemClock.elapsedRealtime()
            // Over Bluetooth the link is up too: keep looking for Wi-Fi without saying so.
            if (live == null) _state.value = State.Looking
            Discovery.start(app, pairing.id) { found ->
                if (found.hostString != pairing.host || found.port != pairing.port) {
                    Pairing.updateAddress(app, found.hostString, found.port)
                }
                if (!connected) wake.trySend(Unit)
            }
            // While the link runs over Bluetooth, keep trying Wi-Fi: it takes over when it can.
            val targets = if (busy.get() && session?.bluetooth != true) emptyList()
                else listOfNotNull(Discovery.found, InetSocketAddress(pairing.host, pairing.port)).distinct()
            for (target in targets) {
                try {
                    connect(pairing, target)
                    break // A session ran and ended; start over from discovery.
                } catch (e: Exception) {
                    // Not reachable at this address, or not a Tandem Mac.
                    android.util.Log.w("TandemLink", "connect $target failed: $e")
                }
            }
            withTimeoutOrNull(3000) { wake.receive() }
        }
    }

    /** True while a session (outbound or inbound) holds the link; the other direction backs off. */
    private val busy = AtomicBoolean(false)
    @Volatile private var server: ServerSocket? = null

    /**
     * Inbound side, for when the Mac is on this phone's hotspot and NSD can't see it: listen
     * on [LINK_PORT] on all interfaces while paired. An accepted socket runs the same
     * client handshake (the phone still speaks first) and session as an outbound one.
     * Whichever direction gets there first wins; extra sockets are closed.
     */
    private suspend fun listen() {
        while (true) {
            if (Pairing.load(app) == null) {
                delay(3000)
                continue
            }
            try {
                ServerSocket().use { ss ->
                    ss.reuseAddress = true
                    ss.bind(InetSocketAddress(LINK_PORT))
                    server = ss
                    while (true) {
                        val socket = ss.accept()
                        val pairing = Pairing.load(app)
                        val claimed = pairing != null && busy.compareAndSet(false, true)
                        // The Mac dialing in from somewhere new takes over: from Bluetooth, or from a
                        // Wi-Fi link at another address (it just joined this phone's hotspot, so
                        // the old connection is dead even if it hasn't timed out yet).
                        val bt = if (claimed) null else session?.takeIf { it.bluetooth || it.peer != socket.inetAddress }
                        // With a Wi-Fi link up, another connection from the same Mac address is a data lane.
                        if (pairing != null && !claimed && bt == null && session?.bluetooth == false) {
                            scope.launch { addLane(pairing, socket) }
                            continue
                        }
                        if (pairing == null || (!claimed && bt == null)) {
                            runCatching { socket.close() }
                            continue
                        }
                        scope.launch {
                            if (bt != null) {
                                android.util.Log.i("TandemLink", "the Mac dialled in from a new place: moving the link there")
                                bt.close()
                                var got = false
                                for (i in 0 until 40) {
                                    if (busy.compareAndSet(false, true)) { got = true; break }
                                    delay(100)
                                }
                                if (!got) {
                                    runCatching { socket.close() }
                                    return@launch
                                }
                            }
                            try {
                                socket.use { session(pairing, it) }
                            } catch (e: Exception) {
                                android.util.Log.w("TandemLink", "inbound from ${socket.inetAddress} failed: $e")
                            } finally {
                                busy.set(false)
                                wake.trySend(Unit)
                            }
                        }
                    }
                }
            } catch (e: IOException) {
                // EADDRINUSE, or closed on a network change: rebind shortly.
                android.util.Log.w("TandemLink", "listener: $e")
            } finally {
                server = null
            }
            delay(3000)
        }
    }

    private suspend fun connect(pairing: Pairing, target: InetSocketAddress) {
        Socket().use { socket ->
            socket.connect(target, 3000)
            if (!busy.compareAndSet(false, true)) {
                // Wi-Fi reaches the Mac again while the link is on Bluetooth: move it over.
                val bt = session?.takeIf { it.bluetooth } ?: return // Otherwise an inbound link got there first.
                android.util.Log.i("TandemLink", "Wi-Fi is back: moving the link off Bluetooth")
                bt.close()
                var got = false
                for (i in 0 until 40) {
                    if (busy.compareAndSet(false, true)) { got = true; break }
                    delay(100)
                }
                if (!got) return
            }
            try {
                session(pairing, socket)
            } finally {
                busy.set(false)
            }
        }
    }

    /**
     * The Mac opened the Bluetooth channel (we're not on the same network). Runs the same
     * session as Wi-Fi does; Wi-Fi takes over again as soon as it reaches the Mac.
     */
    fun acceptBluetooth(socket: android.bluetooth.BluetoothSocket) {
        val pairing = Pairing.load(app)
        if (pairing == null || !busy.compareAndSet(false, true)) {
            runCatching { socket.close() }
            return
        }
        android.util.Log.i("TandemLink", "link over Bluetooth")
        scope.launch {
            try {
                session(pairing, socket.inputStream, socket.outputStream, { runCatching { socket.close() } }, bluetooth = true)
            } catch (e: Exception) {
                android.util.Log.w("TandemLink", "Bluetooth link failed: $e")
            } finally {
                runCatching { socket.close() }
                busy.set(false)
                wake.trySend(Unit)
            }
        }
    }

    /** One link over a connected socket, in either TCP direction; returns when it ends. */
    private suspend fun session(pairing: Pairing, socket: Socket) {
        socket.tcpNoDelay = true
        // Big buffers: on fast Wi-Fi the default ones cap a single connection well below the link.
        runCatching {
            socket.sendBufferSize = 4 shl 20
            socket.receiveBufferSize = 4 shl 20
        }
        socket.soTimeout = 10_000
        session(pairing, socket.getInputStream(), socket.getOutputStream(), { runCatching { socket.close() } }, bluetooth = false, peer = socket.inetAddress, local = socket.localAddress) {
            socket.soTimeout = 25_000 // The Mac pings every 5 s: 25 s of silence means it's gone.
        }
    }

    /** One link over any reliable byte stream (TCP or a Bluetooth L2CAP channel). */
    private suspend fun session(
        pairing: Pairing,
        input: java.io.InputStream,
        output: java.io.OutputStream,
        close: () -> Unit,
        bluetooth: Boolean,
        peer: java.net.InetAddress? = null,
        local: java.net.InetAddress? = null,
        afterHandshake: () -> Unit = {},
    ) {
        // Bluetooth sockets have no read timeout: a watchdog closes a silent link instead.
        val lastReadAt = java.util.concurrent.atomic.AtomicLong(SystemClock.elapsedRealtime())
        val shookFlag = java.util.concurrent.atomic.AtomicBoolean(false)
        val watchdog = if (!bluetooth) null else scope.launch {
            while (true) {
                delay(5000)
                val quiet = SystemClock.elapsedRealtime() - lastReadAt.get()
                if (quiet > (if (shookFlag.get()) 25_000 else 10_000)) {
                    close()
                    break
                }
            }
        }
        try { run {
            var gotFrame = false
            val channel = LinkCrypto.clientHandshake(BufferedInputStream(input, 1 shl 16), BufferedOutputStream(output, 1 shl 16), pairing.key)
            shookFlag.set(true)
            lastReadAt.set(SystemClock.elapsedRealtime())
            afterHandshake()
            val s = Session(close, bluetooth, peer, local)
            viaBluetooth.value = bluetooth
            if (!bluetooth) WifiJoin.clear(app)
            s.control.trySend(hello().encode().toByteArray()) // Must be the first message, before anyone else can send.
            session = s
            sentIcons.clear()
            Photos.resetSession()
            val writer = scope.launch {
                try {
                    while (true) {
                        select {
                            s.control.onReceive { channel.write(it) }
                            s.data.onReceive { out ->
                                // Chunks still queued for a cancelled transfer are dropped.
                                if (out.transferId !in cancelled) {
                                    channel.write(out.bytes)
                                    out.written?.invoke()
                                }
                            }
                        }
                    }
                } catch (_: Exception) {
                    close()
                }
            }
            val pinger = scope.launch {
                while (true) {
                    delay(8_000)
                    send(Msg.Ping)
                }
            }
            try {
                sendStatus(force = true)
                Controls.sendAll()
                scope.launch { Wallpapers.sendPhone(force = true) }
                send(Msg.Ping) // Its pong proves the Mac holds the same key.
                NotificationListener.instance?.sendAll()
                Handoff.sendAll()
                Calls.sendAll()
                scope.launch { Photos.sendNewest(app) }
                while (true) {
                    val plain = channel.read()
                    lastReadAt.set(SystemClock.elapsedRealtime())
                    if (!gotFrame) {
                        gotFrame = true
                        mismatch.value = false
                        hangups = 0
                    }
                    if (!connected) {
                        _state.value = State.Connected
                        Ble.linkChanged()
                        dropped.value = false
                        markConnected()
                        Discovery.stop()
                    }
                    runCatching { handle(plain) } // A bad message (or a full disk) doesn't drop the link.
                }
            } catch (e: IOException) {
                // Closed, 60 s of silence, or a frame that didn't decrypt (wrong key).
                android.util.Log.w("TandemLink", "link ended: $e")
                if (!gotFrame) {
                    // The Mac never got a word through: a different key, or it hung up on our hello.
                    if (e is BadFrame || ++hangups >= 3) mismatch.value = true
                }
            } finally {
                session = null
                closeLanes()
                Handoff.linkDown()
                if (connected) {
                    markConnected()
                    dropped.value = true
                    downSince.value = SystemClock.elapsedRealtime()
                }
                s.closed.complete(Unit)
                if (connected) {
                    _state.value = State.Looking
                    Ble.linkChanged()
                }
                writer.cancel()
                pinger.cancel()
                s.control.close()
                s.data.close()
                Incoming.abortAll(app)
                Files.abortAll()
                AgentApprovals.clearAll(app)
            }
        } } finally {
            watchdog?.cancel()
        }
    }

    private fun handle(plain: ByteArray) {
        if (plain.isEmpty()) return
        if (plain[0] == LinkCrypto.CHUNK_TAG) {
            if (plain.size < 5) return
            val id = ByteBuffer.wrap(plain, 1, 4).int
            if (!Files.chunk(id, plain, 5, plain.size - 5)) Incoming.chunk(app, id, plain, 5, plain.size - 5)
            return
        }
        if (plain[0] == LinkCrypto.CHUNK_AT_TAG) {
            if (plain.size < 13) return
            val b = ByteBuffer.wrap(plain, 1, 12)
            Incoming.chunkAt(app, b.int, b.long, plain, 13, plain.size - 13)
            return
        }
        when (val msg = decodeMsg(String(plain, Charsets.UTF_8))) {
            is Msg.DoNotifAction -> NotificationListener.instance?.act(msg.key, msg.index, msg.reply)
            is Msg.DismissNotif -> NotificationListener.instance?.cancelNotification(msg.key)
            is Msg.Ring -> if (msg.on) Ringer.start(app) else Ringer.stop()
            is Msg.RequestStatus -> sendStatus(force = true)
            is Msg.Clipboard -> Clip.fromMac(app, msg.text)
            is Msg.ClipboardImage -> Clip.fromMacImage(app, msg.data, msg.mime, msg.hash)
            is Msg.FileStart -> if (msg.dir != null) Files.uploadStart(app, msg) else Incoming.start(app, msg)
            is Msg.FileEnd -> if (!Files.end(app, msg.id)) Incoming.end(app, msg.id)
            is Msg.FileCancel -> when {
                msg.id in sending -> cancelled.add(msg.id)
                !Files.cancel(msg.id) -> Incoming.cancel(app, msg.id, fromMac = true)
            }
            is Msg.FsList, is Msg.FsGet, is Msg.FsThumb, is Msg.FsMkdir, is Msg.FsDelete, is Msg.FsRename -> Files.handle(app, msg)
            is Msg.MacState -> {
                macState.value = msg
                if (CallAudio.bonded(app, msg.btAddress)) CallAudio.announce(app)
            }
            is Msg.MacWallpaper -> Wallpapers.fromMac(msg)
            is Msg.MediaCmd -> Controls.media(msg)
            is Msg.SetVolume -> Controls.setVolume(msg.value)
            is Msg.SetRinger -> Controls.setRinger(msg.mode)
            is Msg.SetDnd -> Controls.setDnd(msg.on)
            is Msg.SetTorch -> Controls.setTorch(msg.on)
            is Msg.OpenUrl -> Controls.openUrl(msg.url)
            is Msg.Handoff -> Handoff.onMac(msg)
            is Msg.PrivateHandoff -> Handoff.onMacPrivate(msg)
            is Msg.Presence -> Handoff.onMacPresence(msg.active)
            is Msg.HotspotPrompt -> HotspotOffer.prompt(app)
            is Msg.HotspotKey -> HotspotHelper.setKey(app, msg.token)
            is Msg.PhoneCtl -> scope.launch(Dispatchers.IO) {
                send(Msg.PhoneCtlReply(msg.action, HotspotHelper.phoneCtl(app, msg.action)))
            }
            is Msg.HotspotCtl -> scope.launch(Dispatchers.IO) {
                send(Msg.HotspotReply(msg.action, HotspotHelper.call(app, msg.action)))
            }
            is Msg.CallCmd -> Calls.handle(msg)
            is Msg.CameraRequest -> ContinuityCamera.handleRequest(app, msg)
            is Msg.AgentApproval -> AgentApprovals.show(app, msg)
            is Msg.AgentApprovalDismiss -> AgentApprovals.dismiss(app, msg.id)
            is Msg.JoinWifi -> WifiJoin.offer(app, msg.ssid)
            is Msg.BtPair -> CallAudio.requested(app, msg.address)
            is Msg.Ping -> send(Msg.Pong)
            else -> Unit
        }
    }

    enum class SendResult { Sent, Failed, Cancelled }

    /**
     * Streams a file to the Mac: file_start, ≤256 KiB chunks, file_end. Suspends on the
     * small data queue, so large files never pile up in memory. [onStart] gets the
     * transfer id (for [cancelSend]); [onProgress] gets bytes actually written to the
     * socket, from the writer. Returns once file_end is on the wire.
     */
    suspend fun sendFile(
        file: File,
        name: String,
        mime: String,
        req: Int? = null,
        onStart: (id: Int) -> Unit = {},
        onProgress: (written: Long) -> Unit = {},
    ): SendResult {
        val s = session ?: return SendResult.Failed
        val id = transferIds.getAndIncrement()
        sending += id
        onStart(id)
        return try {
            busy(true)
            s.data.send(Out(Msg.FileStart(id, name, file.length(), mime, req = req).encode().toByteArray(), id))
            val written = java.util.concurrent.atomic.AtomicLong()
            val ls = lanes
            file.inputStream().use { input ->
                val buf = ByteArray(LinkCrypto.MAX_CHUNK)
                var pos = 0L
                var next = 0
                while (id !in cancelled) {
                    val n = input.read(buf)
                    if (n < 0) break
                    if (ls.isNotEmpty()) {
                        // Spread over the lanes; each piece says where it goes.
                        val lane = ls[next++ % ls.size]
                        lane.out.send(Out(LinkCrypto.chunkAt(id, pos, buf, 0, n), id) { onProgress(written.addAndGet(n.toLong())) })
                    } else {
                        s.data.send(Out(LinkCrypto.chunk(id, buf, 0, n), id) { onProgress(written.addAndGet(n.toLong())) })
                    }
                    pos += n
                }
            }
            // The end message goes on the main link once every lane has written its share.
            for (lane in ls) {
                val flushed = CompletableDeferred<Unit>()
                lane.out.send(Out(ByteArray(0), id) { flushed.complete(Unit) })
                flushed.await()
            }
            if (id in cancelled) return SendResult.Cancelled
            val end = CompletableDeferred<Unit>()
            s.data.send(Out(Msg.FileEnd(id).encode().toByteArray(), id) { end.complete(Unit) })
            select {
                end.onAwait { if (id in cancelled) SendResult.Cancelled else SendResult.Sent }
                s.closed.onAwait { SendResult.Failed }
            }
        } catch (_: Exception) {
            send(Msg.FileCancel(id))
            SendResult.Failed
        } finally {
            sending -= id
            busy(false)
        }
    }

    // ---- lanes: extra connections that carry file pieces in parallel ----

    private class Lane(val socket: Socket, val channel: LinkCrypto.SecureChannel) {
        val out = Channel<Out>(4)
    }

    @Volatile private var lanes: List<Lane> = emptyList()

    /**
     * A lane the Mac opened to this phone (after the link came up over Wi-Fi). The Mac opens
     * them because connections its networking framework *accepts* send far slower (measured
     * 4 MB/s vs 52 MB/s) than ones it opens. Same handshake (this phone speaks first), then
     * "lane" so the Mac files it as a lane, not a new link.
     */
    private fun addLane(pairing: Pairing, sock: Socket) {
        val owner = session ?: return run { runCatching { sock.close() } }
        val lane = runCatching {
            sock.tcpNoDelay = true
            sock.soTimeout = 10_000
            val ch = LinkCrypto.clientHandshake(BufferedInputStream(sock.getInputStream(), 1 shl 16), BufferedOutputStream(sock.getOutputStream(), 1 shl 16), pairing.key)
            ch.write(Msg.Lane(lanes.size).encode().toByteArray())
            sock.soTimeout = 0 // Lanes idle between transfers; the main link watches the connection.
            Lane(sock, ch)
        }.onFailure { android.util.Log.w("TandemLink", "lane: $it"); runCatching { sock.close() } }.getOrNull() ?: return
        if (session !== owner) return run { runCatching { sock.close() } }
        scope.launch {
            try {
                for (o in lane.out) {
                    if (o.bytes.isNotEmpty() && o.transferId !in cancelled) lane.channel.write(o.bytes)
                    o.written?.invoke()
                }
            } catch (_: Exception) {
                runCatching { lane.socket.close() }
            }
        }
        scope.launch {
            try {
                while (true) runCatching { handle(lane.channel.read()) }.getOrElse { if (it is IOException) throw it }
            } catch (_: Exception) {
            } finally {
                runCatching { lane.socket.close() }
                lane.out.close()
                synchronized(this@Link) { lanes = lanes - lane }
            }
        }
        synchronized(this) { lanes = lanes + lane }
    }

    private fun closeLanes() {
        val ls = lanes
        lanes = emptyList()
        ls.forEach { runCatching { it.socket.close() }; it.out.close() }
    }

    // ---- Wi-Fi at full speed while files move ----

    private var wifiLock: android.net.wifi.WifiManager.WifiLock? = null
    private var busyCount = 0

    /** Holds a high-performance Wi-Fi lock while anything transfers, so power saving doesn't throttle it. */
    @Synchronized
    fun busy(on: Boolean) {
        busyCount = (busyCount + if (on) 1 else -1).coerceAtLeast(0)
        val lock = wifiLock ?: runCatching {
            @Suppress("DEPRECATION")
            app.getSystemService(android.net.wifi.WifiManager::class.java)
                .createWifiLock(android.net.wifi.WifiManager.WIFI_MODE_FULL_HIGH_PERF, "tandem:transfer")
                .apply { setReferenceCounted(false) }
        }.getOrNull()?.also { wifiLock = it } ?: return
        if (busyCount > 0 && !lock.isHeld) runCatching { lock.acquire() }
        if (busyCount == 0 && lock.isHeld) runCatching { lock.release() }
    }

    /** Cancels an outgoing transfer from the phone: stops the chunks and tells the Mac. */
    fun cancelSend(id: Int) {
        if (id !in sending || !cancelled.add(id)) return
        send(Msg.FileCancel(id))
    }

    fun hello() = Msg.Hello(
        name = Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL,
        model = Build.MODEL,
        sdk = Build.VERSION.SDK_INT,
        appVersion = BuildInfo.VERSION,
        notificationAccess = NotificationManagerCompat.getEnabledListenerPackages(app).contains(app.packageName),
        adbWifi = AdbWifi.isOn(app),
        secureSettings = AdbWifi.canWrite(app),
        kind = if (app.resources.configuration.smallestScreenWidthDp >= 600) "tablet" else "phone",
    )

    /** Wi-Fi or Bluetooth changed: update the Mac. */
    fun statusChanged() {
        if (started && connected) sendStatus(force = false)
    }

    private fun sendStatus(force: Boolean) {
        val battery = app.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return
        val level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
        val plugged = battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
        val status = Msg.Status(
            battery = level * 100 / scale, charging = plugged, network = networkName(),
            wifi = Ble.currentSsid(), bluetooth = Ble.enabled(app),
            signal = Signal.bars, radio = Signal.radio, wifiLevel = Ble.wifiLevel,
        )
        if (force || status != lastStatus) {
            lastStatus = status
            send(status)
        }
    }

    private fun networkName(): String? {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return null
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "Mobile data"
            else -> null
        }
    }
}

object BuildInfo {
    const val VERSION = "0.2.0"
}
