import android.content.AttributionSource;
import android.content.Context;
import android.content.ContextWrapper;
import android.os.Looper;

import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;

/**
 * Starts/stops the phone's Wi-Fi hotspot and prints its credentials, for Tandem's
 * Instant Hotspot. Runs over adb as the shell user, which holds TETHER_PRIVILEGED and
 * NETWORK_SETTINGS (the same app_process trick scrcpy uses):
 *
 *   CLASSPATH=/data/local/tmp/tandem-hotspot.jar app_process / TandemHotspot status|config|start|stop|wifi
 *
 * Output (one line): "on <ssid-hex> <passphrase-hex> [<MHz>]" or "off". Hex keeps spaces and
 * unusual characters intact.
 */
public final class TandemHotspot {
    private static final String SHELL = "com.android.shell";

    /** A Context that says it's the shell package, like scrcpy's FakeContext. */
    private static final class ShellContext extends ContextWrapper {
        ShellContext(Context base) { super(base); }
        @Override public String getPackageName() { return SHELL; }
        @Override public String getOpPackageName() { return SHELL; }
        @Override public AttributionSource getAttributionSource() {
            return new AttributionSource.Builder(2000).setPackageName(SHELL).build();
        }
    }

    public static void main(String[] args) throws Exception {
        Looper.prepareMainLooper();
        Class<?> atClass = Class.forName("android.app.ActivityThread");
        Constructor<?> c = atClass.getDeclaredConstructor();
        c.setAccessible(true);
        Object at = c.newInstance();
        Field cur = atClass.getDeclaredField("sCurrentActivityThread");
        cur.setAccessible(true);
        cur.set(null, at);
        Field sys = atClass.getDeclaredField("mSystemThread");
        sys.setAccessible(true);
        sys.setBoolean(at, true);
        Method gsc = atClass.getDeclaredMethod("getSystemContext");
        Context ctx = new ShellContext((Context) gsc.invoke(at));
        // Make the process itself look like the shell app (as scrcpy does), so system
        // services that read the "current package" see com.android.shell, not "android".
        try {
            Class<?> bindData = Class.forName("android.app.ActivityThread$AppBindData");
            Constructor<?> bc = bindData.getDeclaredConstructor();
            bc.setAccessible(true);
            Object data = bc.newInstance();
            android.content.pm.ApplicationInfo ai = new android.content.pm.ApplicationInfo();
            ai.packageName = SHELL;
            Field appInfo = bindData.getDeclaredField("appInfo");
            appInfo.setAccessible(true);
            appInfo.set(data, ai);
            Field bound = atClass.getDeclaredField("mBoundApplication");
            bound.setAccessible(true);
            bound.set(at, data);

            android.app.Application app = new android.app.Application();
            Method attach = android.content.ContextWrapper.class.getDeclaredMethod("attachBaseContext", Context.class);
            attach.setAccessible(true);
            attach.invoke(app, ctx);
            Field initial = atClass.getDeclaredField("mInitialApplication");
            initial.setAccessible(true);
            initial.set(at, app);
        } catch (Throwable t) {
            System.err.println("app identity: " + t);
        }

        Object wifi = ctx.getSystemService(Context.WIFI_SERVICE);
        Object tether = ctx.getSystemService("tethering");
        // getSystemService builds managers on the base (system) context, so requests would
        // carry package "android" with the shell uid, which Android rejects (error 14).
        // Point them at the shell context instead.
        rebind(tether, ctx);
        wifi = shellWifiManager(ctx, wifi);
        String cmd = args.length > 0 ? args[0] : "status";

        if (cmd.equals("wifi")) {
            printNetworks();
            return;
        }
        if (cmd.equals("daemon")) {
            daemon(wifi, tether, args.length > 1 ? args[1] : "", args.length > 2 ? args[2] : "0");
            return;
        }
        System.out.println(run(cmd, wifi, tether));
    }

    /** One hotspot command; the answer is one line ("on <ssid-hex> <pass-hex>", "off", "error ..."). */
    private static String run(String cmd, Object wifi, Object tether) throws Exception {
        if (cmd.equals("start")) {
            Class<?> cb = Class.forName("android.net.TetheringManager$StartTetheringCallback");
            CountDownLatch done = new CountDownLatch(1);
            final String[] result = {"failed"};
            Object callback = Proxy.newProxyInstance(cb.getClassLoader(), new Class<?>[]{cb}, (p, m, a) -> {
                if (m.getName().equals("onTetheringStarted")) result[0] = "started";
                if (m.getName().equals("onTetheringFailed")) result[0] = "failed " + (a != null && a.length > 0 ? a[0] : "");
                done.countDown();
                return null;
            });
            Executor direct = Runnable::run;
            tether.getClass().getMethod("startTethering", int.class, Executor.class, cb).invoke(tether, 0, direct, callback);
            done.await(10, TimeUnit.SECONDS);
            if (!result[0].equals("started")) return "error " + result[0];
            // Answer as soon as the access point reports enabled (it's beaconing then).
            for (int i = 0; i < 30; i++) {
                if ((boolean) wifi.getClass().getMethod("isWifiApEnabled").invoke(wifi)) break;
                Thread.sleep(100);
            }
        } else if (cmd.equals("stop")) {
            tether.getClass().getMethod("stopTethering", int.class).invoke(tether, 0);
            return "off";
        } else if (!cmd.equals("status") && !cmd.equals("config")) {
            return "error unknown";
        }

        boolean on = (boolean) wifi.getClass().getMethod("isWifiApEnabled").invoke(wifi);
        if (!on && !cmd.equals("config")) return "off";
        Object conf = wifi.getClass().getMethod("getSoftApConfiguration").invoke(wifi);
        String ssid = (String) conf.getClass().getMethod("getSsid").invoke(conf);
        String pass = (String) conf.getClass().getMethod("getPassphrase").invoke(conf);
        // The channel it's on (MHz), so the Mac can look on just that one: a scan of one
        // channel takes ~0.1 s, a full one 5-20 s.
        int freq = on && cmd.equals("status") ? frequency() : 0; // "start" answers at once
        return (on ? "on " : "configured ") + hex(ssid) + " " + hex(pass) + (freq > 0 ? " " + freq : "");
    }

    /** The running hotspot's frequency in MHz, from the Wi-Fi service's state; 0 if unknown. */
    private static int frequency() {
        for (int i = 0; i < 10; i++) {
            try {
                Process p = Runtime.getRuntime().exec(new String[]{"dumpsys", "wifi"});
                java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream()));
                String line;
                int found = 0;
                java.util.regex.Pattern f = java.util.regex.Pattern.compile("frequency=\\s*(\\d+)");
                while ((line = r.readLine()) != null) {
                    if (found == 0 && line.contains("mCurrentSoftApInfoMap")) {
                        java.util.regex.Matcher m = f.matcher(line);
                        if (m.find()) found = Integer.parseInt(m.group(1));
                    }
                }
                p.waitFor();
                if (found > 0) return found;
                Thread.sleep(200); // just started: the info lands a moment later
            } catch (Throwable t) {
                return 0;
            }
        }
        return 0;
    }

    /**
     * Stays running after adb disconnects (started with nohup), so the Tandem app can switch
     * the hotspot on and off over the link even when the Mac has moved networks and adb
     * can't reach the phone. Listens on loopback only; each request is one line,
     * "<token> <status|start|stop|lock|screenshot|ping>", and is refused without the token
     * the Mac set. Lock and screenshot stand in for adb when the phone has no Wi-Fi (it's
     * the hotspot) and Wireless debugging is off, and so does
     * "<token> mirror <bind-ip> <mac-ip> <scrcpy-version> <codec> <fps> <max-size> <audio 0|1>"
     * (see {@link Mirror}). "<token> join:<ssid-hex>" switches to a saved Wi-Fi network (the
     * Mac's, so the link can leave Bluetooth). "<token> notif:<key-hex>" returns one
     * notification's full text ("text <hex>"), for a security code Android hid from the app.
     * One instance: a second exits when the port is taken.
     */
    private static void daemon(Object wifi, Object tether, String token, String version) throws Exception {
        if (token.length() < 32) {
            System.out.println("error token");
            return;
        }
        byte[] want = token.getBytes(java.nio.charset.StandardCharsets.UTF_8);
        java.net.ServerSocket server;
        try {
            server = new java.net.ServerSocket(PORT, 4, java.net.InetAddress.getByName("127.0.0.1"));
        } catch (java.io.IOException e) {
            System.out.println("error running");
            return;
        }
        System.out.println("listening");
        System.out.flush();
        while (true) {
            try (java.net.Socket s = server.accept()) {
                s.setSoTimeout(5000);
                java.io.BufferedReader in = new java.io.BufferedReader(new java.io.InputStreamReader(s.getInputStream(), java.nio.charset.StandardCharsets.UTF_8));
                String line = in.readLine();
                String reply;
                String[] parts = line == null ? new String[0] : line.trim().split(" ");
                boolean mirror = parts.length == 9 && parts[1].equals("mirror");
                if ((parts.length != 2 && !mirror) || !java.security.MessageDigest.isEqual(parts[0].getBytes(java.nio.charset.StandardCharsets.UTF_8), want)) {
                    reply = "error denied";
                } else if (mirror) {
                    try {
                        reply = Mirror.start(java.util.Arrays.copyOfRange(parts, 2, parts.length));
                    } catch (Throwable t) {
                        reply = "error " + t.getClass().getSimpleName();
                    }
                } else if (parts[1].equals("ping")) {
                    reply = "pong " + version;
                } else if (parts[1].equals("quit")) {
                    s.getOutputStream().write("bye\n".getBytes());
                    return;
                } else if (parts[1].equals("lock")) {
                    // Same as the power button: screen off and locked.
                    try {
                        Runtime.getRuntime().exec(new String[]{"input", "keyevent", "KEYCODE_SLEEP"}).waitFor();
                        reply = "ok";
                    } catch (Throwable t) {
                        reply = "error " + t.getClass().getSimpleName();
                    }
                } else if (parts[1].equals("screenshot")) {
                    // The screen as PNG, base64 on the one reply line (loopback only).
                    try {
                        Process p = Runtime.getRuntime().exec(new String[]{"screencap", "-p"});
                        byte[] png = p.getInputStream().readAllBytes();
                        p.waitFor();
                        reply = png.length > 0 ? "png " + java.util.Base64.getEncoder().encodeToString(png) : "error empty";
                    } catch (Throwable t) {
                        reply = "error " + t.getClass().getSimpleName();
                    }
                } else if (parts[1].startsWith("notif:")) {
                    try {
                        reply = notificationText(new String(unhexBytes(parts[1].substring(6)), java.nio.charset.StandardCharsets.UTF_8));
                    } catch (Throwable t) {
                        reply = "error " + t.getClass().getSimpleName();
                    }
                } else if (parts[1].startsWith("join:")) {
                    try {
                        reply = join(wifi, parts[1].substring(5));
                    } catch (Throwable t) {
                        reply = "error " + t.getClass().getSimpleName();
                    }
                } else if (parts[1].equals("status") || parts[1].equals("start") || parts[1].equals("stop")) {
                    try {
                        reply = run(parts[1], wifi, tether);
                    } catch (Throwable t) {
                        reply = "error " + t.getClass().getSimpleName();
                    }
                } else {
                    reply = "error unknown";
                }
                s.getOutputStream().write((reply + "\n").getBytes(java.nio.charset.StandardCharsets.UTF_8));
                s.getOutputStream().flush();
            } catch (Throwable ignored) {
            }
        }
    }

    /**
     * Screen mirroring without adb. Starts scrcpy-server (pushed earlier by the Mac) the way
     * the Mac does over adb, and stands in for "adb forward": a one-shot TCP listener on the
     * link's interface accepts only the Mac's address, and every byte on it is sealed with
     * AES-256-GCM under a fresh key that goes back to the Mac over the encrypted link. So the
     * screen, audio and input never cross the network in the clear, and a connection that
     * can't seal its first frame with the key is dropped.
     *
     * Connections come in scrcpy's order (video, then audio if asked, then control), each
     * piped to the server's abstract socket. A frame is a u32 length and the GCM output; its
     * nonce is the connection's index, the direction (0 phone→Mac, 1 Mac→phone), two zero
     * bytes and a u64 counter. The Mac's first frame on each connection (counter 0) is a
     * hello. One mirroring at a time; it ends when the video or control side closes, or when
     * the Mac doesn't connect within 20 s.
     */
    private static final class Mirror {
        private static final String JAR = "/data/local/tmp/tandem-mirror.jar";
        private static final int MAX_PLAIN = 1 << 16;
        private static Mirror current;

        private final byte[] key;
        private final Process server;
        private final java.net.ServerSocket listener;
        private final java.util.List<java.io.Closeable> open = new java.util.concurrent.CopyOnWriteArrayList<>();
        private volatile boolean ended;

        private Mirror(byte[] key, Process server, java.net.ServerSocket listener) {
            this.key = key;
            this.server = server;
            this.listener = listener;
        }

        /** Answers "mirror <port> <key-hex>" (the key only ever goes to the Tandem app on loopback). */
        static synchronized String start(String[] a) throws Exception {
            String bind = a[0], peer = a[1], version = a[2], codec = a[3];
            String ip = "\\d{1,3}(\\.\\d{1,3}){3}";
            if (!bind.matches(ip) || !peer.matches(ip) || !version.matches("[0-9][0-9.]{0,15}")
                || !(codec.equals("h264") || codec.equals("h265"))) return "error args";
            int fps = Integer.parseInt(a[4]), maxSize = Integer.parseInt(a[5]);
            boolean audio = a[6].equals("1");
            if (fps < 1 || fps > 240 || maxSize < 0 || maxSize > 8192) return "error args";
            java.net.InetAddress bindAddr = java.net.InetAddress.getByName(bind);
            java.net.InetAddress peerAddr = java.net.InetAddress.getByName(peer);
            if (bindAddr.isAnyLocalAddress() || bindAddr.isLoopbackAddress()) return "error args";
            if (!new java.io.File(JAR).isFile()) return "error noserver";
            if (current != null) current.end();

            java.security.SecureRandom rnd = new java.security.SecureRandom();
            byte[] key = new byte[32];
            rnd.nextBytes(key);
            String scid = String.format("%08x", rnd.nextInt() & 0x7fffffff);
            java.net.ServerSocket listener = new java.net.ServerSocket(0, 4, bindAddr);
            java.util.List<String> cmd = new java.util.ArrayList<>(java.util.Arrays.asList(
                "/system/bin/app_process", "/", "com.genymobile.scrcpy.Server", version,
                "scid=" + scid, "log_level=info", "tunnel_forward=true", "control=true",
                "video_codec=" + codec, "video_bit_rate=24000000", "max_fps=" + fps,
                "clipboard_autosync=false", "stay_awake=true", "power_on=true"));
            if (maxSize > 0) cmd.add("max_size=" + maxSize);
            cmd.add(audio ? "audio_codec=raw" : "audio=false");
            ProcessBuilder pb = new ProcessBuilder(cmd).redirectErrorStream(true)
                .redirectOutput(new java.io.File("/data/local/tmp/tandem-mirror.log"));
            pb.environment().put("CLASSPATH", JAR);
            Process server;
            try {
                server = pb.start();
            } catch (java.io.IOException e) {
                listener.close();
                throw e;
            }
            Mirror m = new Mirror(key, server, listener);
            current = m;
            Thread t = new Thread(() -> m.serve(audio ? 3 : 2, scid, peerAddr), "mirror");
            t.setDaemon(true);
            t.start();
            return "mirror " + listener.getLocalPort() + " " + hexBytes(key);
        }

        private void serve(int count, String scid, java.net.InetAddress peer) {
            int index = 0, refused = 0;
            try {
                listener.setSoTimeout(20_000);
                while (index < count && !ended) {
                    java.net.Socket s = listener.accept();
                    boolean ok = false;
                    try {
                        if (s.getInetAddress().equals(peer)) {
                            s.setTcpNoDelay(true);
                            dropWhenGone(s);
                            s.setSoTimeout(5000);
                            java.io.DataInputStream in = new java.io.DataInputStream(new java.io.BufferedInputStream(s.getInputStream(), 1 << 16));
                            readFrame(in, cipher(), index, 0); // the hello: proves the key
                            s.setSoTimeout(0);
                            android.net.LocalSocket local = connectLocal(scid);
                            open.add(s);
                            open.add(local);
                            pipe(index, index == 0 || index == count - 1, s, in, local);
                            ok = true;
                            index++;
                        }
                    } catch (java.io.IOException | java.security.GeneralSecurityException e) {
                        if (index > 0 || !server.isAlive()) throw e; // the server is gone
                    } finally {
                        if (!ok && !open.contains(s)) {
                            try { s.close(); } catch (java.io.IOException ignored) { }
                            if (++refused > 8) throw new java.io.IOException("refused");
                        }
                    }
                }
            } catch (Throwable t) {
                System.err.println("mirror: " + t);
                end();
            } finally {
                try { listener.close(); } catch (java.io.IOException ignored) { }
            }
        }

        /**
         * The Mac leaving (e.g. the hotspot switched off) sends no FIN, so without this the
         * server would keep encoding for minutes: keepalive probes after 5 s of quiet, and
         * the connection drops after 10 s without an answer or an ack.
         */
        private static void dropWhenGone(java.net.Socket s) {
            try (android.os.ParcelFileDescriptor p = android.os.ParcelFileDescriptor.fromSocket(s)) {
                java.io.FileDescriptor fd = p.getFileDescriptor();
                int tcp = android.system.OsConstants.IPPROTO_TCP;
                s.setKeepAlive(true);
                android.system.Os.setsockoptInt(fd, tcp, 4, 5);       // TCP_KEEPIDLE
                android.system.Os.setsockoptInt(fd, tcp, 5, 2);       // TCP_KEEPINTVL
                android.system.Os.setsockoptInt(fd, tcp, 6, 3);       // TCP_KEEPCNT
                android.system.Os.setsockoptInt(fd, tcp, 18, 10_000); // TCP_USER_TIMEOUT (ms)
            } catch (Throwable t) {
                System.err.println("mirror keepalive: " + t);
            }
        }

        /** The server's abstract socket, once it's listening (it takes a moment to start). */
        private android.net.LocalSocket connectLocal(String scid) throws Exception {
            for (int i = 0; ; i++) {
                android.net.LocalSocket l = new android.net.LocalSocket();
                try {
                    l.connect(new android.net.LocalSocketAddress("scrcpy_" + scid));
                    return l;
                } catch (java.io.IOException e) {
                    l.close();
                    if (i >= 100 || !server.isAlive()) throw e;
                    Thread.sleep(100);
                }
            }
        }

        /** Both directions of one connection; [vital]: the session ends with it (video, control). */
        private void pipe(int index, boolean vital, java.net.Socket s, java.io.DataInputStream in, android.net.LocalSocket local) throws java.io.IOException {
            java.io.InputStream localIn = local.getInputStream();
            java.io.OutputStream localOut = local.getOutputStream();
            java.io.OutputStream out = s.getOutputStream();
            Runnable close = () -> {
                try { s.close(); } catch (java.io.IOException ignored) { }
                try { local.close(); } catch (java.io.IOException ignored) { }
                if (vital) end();
            };
            Thread up = new Thread(() -> {
                try {
                    javax.crypto.Cipher c = cipher();
                    byte[] buf = new byte[MAX_PLAIN];
                    long counter = 0;
                    int n;
                    while ((n = localIn.read(buf)) > 0) {
                        c.init(javax.crypto.Cipher.ENCRYPT_MODE, new javax.crypto.spec.SecretKeySpec(key, "AES"),
                            new javax.crypto.spec.GCMParameterSpec(128, nonce(index, 0, counter++)));
                        byte[] frame = new byte[4 + c.getOutputSize(n)];
                        int len = c.doFinal(buf, 0, n, frame, 4);
                        frame[0] = (byte) (len >>> 24);
                        frame[1] = (byte) (len >>> 16);
                        frame[2] = (byte) (len >>> 8);
                        frame[3] = (byte) len;
                        out.write(frame, 0, 4 + len);
                    }
                } catch (Throwable ignored) {
                } finally {
                    close.run();
                }
            }, "mirror-up-" + index);
            Thread down = new Thread(() -> {
                try {
                    javax.crypto.Cipher c = cipher();
                    for (long counter = 1; ; counter++) localOut.write(readFrame(in, c, index, counter));
                } catch (Throwable ignored) {
                } finally {
                    close.run();
                }
            }, "mirror-down-" + index);
            up.setDaemon(true);
            down.setDaemon(true);
            up.start();
            down.start();
        }

        /** One frame from the Mac (direction 1); throws if it doesn't open with the key. */
        private byte[] readFrame(java.io.DataInputStream in, javax.crypto.Cipher c, int index, long counter) throws java.io.IOException, java.security.GeneralSecurityException {
            int len = in.readInt();
            if (len < 16 || len > MAX_PLAIN + 16) throw new java.io.IOException("frame size");
            byte[] sealed = new byte[len];
            in.readFully(sealed);
            c.init(javax.crypto.Cipher.DECRYPT_MODE, new javax.crypto.spec.SecretKeySpec(key, "AES"),
                new javax.crypto.spec.GCMParameterSpec(128, nonce(index, 1, counter)));
            return c.doFinal(sealed);
        }

        private static javax.crypto.Cipher cipher() throws java.security.GeneralSecurityException {
            return javax.crypto.Cipher.getInstance("AES/GCM/NoPadding");
        }

        private static byte[] nonce(int index, int direction, long counter) {
            byte[] n = new byte[12];
            n[0] = (byte) index;
            n[1] = (byte) direction;
            for (int i = 0; i < 8; i++) n[4 + i] = (byte) (counter >>> (56 - 8 * i));
            return n;
        }

        private void end() {
            synchronized (Mirror.class) {
                if (current == this) current = null;
            }
            if (ended) return;
            ended = true;
            for (java.io.Closeable c : open) {
                try { c.close(); } catch (java.io.IOException ignored) { }
            }
            try { listener.close(); } catch (java.io.IOException ignored) { }
            server.destroy();
        }
    }

    private static String hexBytes(byte[] b) {
        StringBuilder s = new StringBuilder();
        for (byte x : b) s.append(String.format("%02x", x));
        return s.toString();
    }

    /**
     * The text of the notification with [key], unredacted (the shell user sees it in full):
     * its big text, else its text, from the notification service's dump. "text <hex>" or
     * "error notfound".
     */
    private static String notificationText(String key) throws Exception {
        Process p = Runtime.getRuntime().exec(new String[]{"dumpsys", "notification", "--noredact"});
        java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream(), java.nio.charset.StandardCharsets.UTF_8));
        String line;
        boolean inside = false;
        String text = null, big = null;
        while ((line = r.readLine()) != null) {
            if (line.contains("NotificationRecord(")) {
                if (inside) break; // past our record
                inside = line.contains("key=" + key + ":") || line.contains("key=" + key + " ");
                continue;
            }
            if (!inside) continue;
            String t = line.trim();
            if (t.startsWith("android.bigText=") && big == null) big = value(t, r);
            else if (t.startsWith("android.text=") && text == null) text = value(t, r);
        }
        p.destroy();
        String out = big != null ? big : text;
        if (out == null) return "error notfound";
        StringBuilder b = new StringBuilder("text ");
        for (byte x : out.getBytes(java.nio.charset.StandardCharsets.UTF_8)) b.append(String.format("%02x", x));
        return b.toString();
    }

    /** "android.text=String (…)": the part in brackets, across lines if the text has line breaks. */
    private static String value(String first, java.io.BufferedReader r) throws java.io.IOException {
        int open = first.indexOf("String (");
        if (open < 0) return null;
        StringBuilder v = new StringBuilder(first.substring(open + 8));
        for (int i = 0; i < 8 && !v.toString().endsWith(")"); i++) {
            String more = r.readLine();
            if (more == null) break;
            v.append('\n').append(more);
        }
        String s = v.toString();
        return s.endsWith(")") ? s.substring(0, s.length() - 1) : s;
    }

    private static byte[] unhexBytes(String h) {
        byte[] out = new byte[h.length() / 2];
        for (int i = 0; i < out.length; i++) out[i] = (byte) Integer.parseInt(h.substring(2 * i, 2 * i + 2), 16);
        return out;
    }

    /** Loopback port of the daemon (the link itself is 47801). */
    private static final int PORT = 47809;

    /**
     * The phone's saved Wi-Fi networks with their keys, for Tandem's Wi-Fi sync. One line
     * each: "net <ssid-hex> <key-hex> <last-connected-ms> <1 if connected now>". Only
     * personal (PSK/SAE) networks with a key; open, WEP and enterprise ones are skipped.
     * Calls IWifiManager directly with an explicit shell AttributionSource, which the
     * privileged calls require.
     */
    private static void printNetworks() throws Exception {
        Object binder = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "wifi");
        Object svc = Class.forName("android.net.wifi.IWifiManager$Stub").getMethod("asInterface", android.os.IBinder.class).invoke(null, binder);
        android.os.Bundle extras = new android.os.Bundle();
        extras.putParcelable("EXTRA_PARAM_KEY_ATTRIBUTION_SOURCE", new AttributionSource.Builder(2000).setPackageName(SHELL).build());
        Method cur = svc.getClass().getMethod("getPrivilegedConnectedNetwork", String.class, String.class, android.os.Bundle.class);
        java.util.List<?> list = savedNetworks();
        Object now = null;
        try { now = cur.invoke(svc, SHELL, null, extras); } catch (Throwable ignored) { }
        int nowId = now == null ? -1 : now.getClass().getField("networkId").getInt(now);
        for (Object c : list) {
            Class<?> k = c.getClass();
            String ssid = unquote((String) k.getField("SSID").get(c));
            String psk = (String) k.getField("preSharedKey").get(c);
            java.util.BitSet mgmt = (java.util.BitSet) k.getField("allowedKeyManagement").get(c);
            boolean enterprise = mgmt != null && (mgmt.get(2) || mgmt.get(3));
            if (ssid == null || ssid.isEmpty() || enterprise || psk == null || psk.equals("*") || psk.isEmpty()) continue;
            long last = 0;
            try { last = k.getField("lastConnected").getLong(c); } catch (Throwable ignored) { }
            int id = k.getField("networkId").getInt(c);
            System.out.println("net " + hex(ssid) + " " + hex(unquote(psk)) + " " + last + " " + (id == nowId ? 1 : 0));
        }
    }

    /** Every saved Wi-Fi network (WifiConfiguration objects, keys included: shell only). */
    private static java.util.List<?> savedNetworks() throws Exception {
        Object binder = Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "wifi");
        Object svc = Class.forName("android.net.wifi.IWifiManager$Stub").getMethod("asInterface", android.os.IBinder.class).invoke(null, binder);
        android.os.Bundle extras = new android.os.Bundle();
        extras.putParcelable("EXTRA_PARAM_KEY_ATTRIBUTION_SOURCE", new AttributionSource.Builder(2000).setPackageName(SHELL).build());
        Method all = svc.getClass().getMethod("getPrivilegedConfiguredNetworks", String.class, String.class, android.os.Bundle.class);
        Object slice = all.invoke(svc, SHELL, null, extras);
        return slice == null ? java.util.Collections.emptyList()
            : (java.util.List<?>) slice.getClass().getMethod("getList").invoke(slice);
    }

    /**
     * Switch to the saved network [ssidHex] now, as tapping it in Settings does (apps can't:
     * they may only suggest networks, and Android stays on the current one). "ok", or
     * "error notsaved" when the phone doesn't have it (the app then opens the Wi-Fi panel).
     */
    private static String join(Object wifi, String ssidHex) throws Exception {
        String ssid = unhex(ssidHex);
        if (ssid == null) return "error args";
        for (Object c : savedNetworks()) {
            Class<?> k = c.getClass();
            if (!ssid.equals(unquote((String) k.getField("SSID").get(c)))) continue;
            int id = k.getField("networkId").getInt(c);
            Class<?> listener = Class.forName("android.net.wifi.WifiManager$ActionListener");
            wifi.getClass().getMethod("connect", int.class, listener).invoke(wifi, id, null);
            return "ok";
        }
        return "error notsaved";
    }

    private static String unhex(String h) {
        if (h.isEmpty() || h.length() % 2 != 0) return null;
        byte[] b = new byte[h.length() / 2];
        try {
            for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(h.substring(2 * i, 2 * i + 2), 16);
        } catch (NumberFormatException e) {
            return null;
        }
        return new String(b, java.nio.charset.StandardCharsets.UTF_8);
    }

    private static String unquote(String s) {
        if (s != null && s.length() >= 2 && s.startsWith("\"") && s.endsWith("\"")) return s.substring(1, s.length() - 1);
        return s;
    }

    /** A WifiManager built on the shell context, so calls carry the shell package. */
    private static Object shellWifiManager(Context ctx, Object fallback) {
        try {
            Class<?> sm = Class.forName("android.os.ServiceManager");
            Object binder = sm.getMethod("getService", String.class).invoke(null, "wifi");
            Class<?> stub = Class.forName("android.net.wifi.IWifiManager$Stub");
            Object service = stub.getMethod("asInterface", android.os.IBinder.class).invoke(null, binder);
            Class<?> iface = Class.forName("android.net.wifi.IWifiManager");
            Class<?> wm = Class.forName("android.net.wifi.WifiManager");
            for (Constructor<?> k : wm.getDeclaredConstructors()) {
                Class<?>[] p = k.getParameterTypes();
                if (p.length >= 2 && p[0] == Context.class && p[1] == iface) {
                    k.setAccessible(true);
                    Object[] args = new Object[p.length];
                    args[0] = ctx;
                    args[1] = service;
                    for (int i = 2; i < p.length; i++) {
                        if (p[i] == android.os.Looper.class) args[i] = Looper.getMainLooper();
                    }
                    return k.newInstance(args);
                }
            }
        } catch (Throwable t) {
            System.err.println("wifi manager: " + t);
        }
        return fallback;
    }

    private static void rebind(Object manager, Context ctx) {
        for (Class<?> c = manager.getClass(); c != null; c = c.getSuperclass()) {
            try {
                Field f = c.getDeclaredField("mContext");
                f.setAccessible(true);
                f.set(manager, ctx);
                return;
            } catch (NoSuchFieldException ignored) {
            } catch (Exception e) {
                return;
            }
        }
    }

    private static String hex(String s) {
        if (s == null) return "-";
        StringBuilder b = new StringBuilder();
        for (byte x : s.getBytes(java.nio.charset.StandardCharsets.UTF_8)) b.append(String.format("%02x", x));
        return b.length() == 0 ? "-" : b.toString();
    }
}
