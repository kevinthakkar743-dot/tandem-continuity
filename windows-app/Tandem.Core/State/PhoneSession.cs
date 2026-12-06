using System.Collections.Concurrent;
using System.Text.Json;
using Tandem.Core.Protocol;

namespace Tandem.Core.State;

/// <summary>
/// Central state machine for a connected Android device on Windows.
/// Handles multi-lane TCP connections, instant wake recovery, notifications,
/// OTP codes, calls, media, clipboard (text + image), handoff, camera, and file transfers.
/// </summary>
public sealed class PhoneSession : IDisposable
{
    public PairingStore Pairing { get; }
    public LinkServer Server { get; }
    public FileTransferEngine Transfers { get; }

    private readonly object _linkGate = new();
    private LinkConnection? _primary;
    private readonly List<LinkConnection> _lanes = [];
    private readonly ConcurrentDictionary<string, byte[]> _appIcons = new();
    private readonly List<NotificationItem> _notifications = [];
    private readonly List<ClipItem> _clips = [];

    public bool IsConnected { get; private set; }
    public string PhoneName { get; private set; } = "Android";
    public string? RemoteHost { get; private set; }
    public int? Battery { get; private set; }
    public bool Charging { get; private set; }
    public string? WifiName { get; private set; }
    public CallInfo? ActiveCall { get; private set; }
    public MediaInfo? Media { get; private set; }
    public SecurityCodeItem? CurrentCode { get; private set; }
    public HandoffPage? HandoffFromPhone { get; private set; }
    public TransferProgress? ActiveTransfer { get; private set; }

    public IReadOnlyList<NotificationItem> Notifications
    {
        get { lock (_notifications) return _notifications.ToList(); }
    }

    public IReadOnlyList<ClipItem> Clips
    {
        get { lock (_clips) return _clips.ToList(); }
    }

    public event Action? StateChanged;
    public event Action<NotificationItem>? NotificationArrived;
    public event Action<SecurityCodeItem>? SecurityCodeArrived;
    public event Action<CallInfo?>? CallChanged;
    public event Action<HandoffPage?>? HandoffChanged;
    public event Action<string>? ClipboardTextFromPhone;
    public event Action<byte[], string>? ClipboardImageFromPhone;
    public event Action<byte[], string>? CameraResultArrived;
    public event Action<TransferProgress>? TransferUpdated;
    public event Action<string, IReadOnlyList<RemoteFileEntry>>? RemoteFilesListed;
    public event Action<string, string>? AgentApprovalDecision;
    public event Action<string, string>? ToastRequested;

    public PhoneSession(PairingStore? pairing = null, int port = LinkServer.DefaultPort)
    {
        Pairing = pairing ?? new PairingStore();
        Server = new LinkServer(Pairing, port);
        Transfers = new FileTransferEngine();

        Transfers.ProgressChanged += tp =>
        {
            ActiveTransfer = tp;
            TransferUpdated?.Invoke(tp);
            StateChanged?.Invoke();
        };

        Server.ConnectionAccepted += OnConnectionAccepted;
    }

    public void Start() => Server.Start();

    /// <summary>
    /// Triggered immediately when Windows resumes from sleep or changes Wi-Fi networks.
    /// Drops dead pre-sleep sockets immediately and bursts mDNS announcements so the phone
    /// reconnects in under a second instead of waiting for TCP timeout.
    /// </summary>
    public void OnSystemWakeOrNetworkChange()
    {
        LinkConnection? stalePrimary = null;
        List<LinkConnection> staleLanes;
        lock (_linkGate)
        {
            // Send an immediate keepalive ping; if the socket is dead from sleep, close it fast.
            stalePrimary = _primary;
            staleLanes = _lanes.ToList();
        }

        if (stalePrimary is not null)
        {
            _ = Task.Run(async () =>
            {
                try
                {
                    using var pingCts = new CancellationTokenSource(TimeSpan.FromMilliseconds(900));
                    await stalePrimary.SendJsonAsync(new { t = "ping" }, pingCts.Token).ConfigureAwait(false);
                }
                catch
                {
                    stalePrimary.Close();
                    foreach (var l in staleLanes) l.Close();
                }
            });
        }

        Server.ReannounceForInstantWake();
    }

    private void OnConnectionAccepted(LinkConnection conn)
    {
        conn.Authenticated += devId =>
        {
            var resolvedId = devId ?? Pairing.AdoptPending(conn.RemoteHost);
            if (conn.RemoteHost is not null)
                Pairing.UpdateDevice(resolvedId, "", "", conn.RemoteHost);
        };

        conn.MessageReceived += msg => HandleMessage(conn, msg);
        conn.ChunkReceived += (id, data) => Transfers.HandleChunk(id, data);
        conn.PositionedChunkReceived += (id, offset, data) => Transfers.HandleChunkAt(id, offset, data);

        conn.Closed += () =>
        {
            var wasPrimary = false;
            lock (_linkGate)
            {
                _lanes.Remove(conn);
                if (ReferenceEquals(_primary, conn))
                {
                    _primary = null;
                    wasPrimary = true;
                }
            }

            if (wasPrimary)
            {
                IsConnected = false;
                StateChanged?.Invoke();
            }
        };

        conn.StartServerHandshake(Pairing.Candidates);
    }

    private void HandleMessage(LinkConnection conn, JsonElement m)
    {
        var t = m.TryGetProperty("t", out var tEl) ? tEl.GetString() : null;
        if (string.IsNullOrEmpty(t)) return;

        switch (t)
        {
            case "lane":
                lock (_linkGate)
                {
                    if (!_lanes.Contains(conn)) _lanes.Add(conn);
                }
                break;

            case "hello":
                LinkConnection? oldPrimary;
                lock (_linkGate)
                {
                    oldPrimary = _primary;
                    _primary = conn;
                }
                if (oldPrimary is not null && !ReferenceEquals(oldPrimary, conn))
                    oldPrimary.Close();

                PhoneName = GetString(m, "name") ?? PhoneName;
                RemoteHost = conn.RemoteHost;
                IsConnected = true;
                if (conn.DeviceId is not null)
                    Pairing.UpdateDevice(conn.DeviceId, PhoneName, GetString(m, "kind") ?? "phone", conn.RemoteHost);

                _ = conn.SendJsonAsync(new
                {
                    t = "hello",
                    name = Environment.MachineName,
                    os = "windows",
                    version = 1,
                });
                StateChanged?.Invoke();
                break;

            case "state":
                if (m.TryGetProperty("battery", out var bEl) && bEl.TryGetInt32(out var b)) Battery = b;
                if (m.TryGetProperty("charging", out var cEl) && cEl.ValueKind is JsonValueKind.True or JsonValueKind.False)
                    Charging = cEl.GetBoolean();
                WifiName = GetString(m, "wifi") ?? WifiName;
                StateChanged?.Invoke();
                break;

            case "app_icon":
                if (GetString(m, "pkg") is { Length: > 0 } iconPkg && GetString(m, "png") is { Length: > 0 } b64)
                {
                    try { _appIcons[iconPkg] = Convert.FromBase64String(b64); } catch { }
                }
                break;

            case "notif":
                HandleNotification(m);
                break;

            case "notif_removed":
                if (GetString(m, "key") is { Length: > 0 } rmKey)
                {
                    lock (_notifications) _notifications.RemoveAll(n => n.Key == rmKey);
                    StateChanged?.Invoke();
                }
                break;

            case "security_code":
                if (GetString(m, "code") is { Length: > 0 } code)
                {
                    var item = new SecurityCodeItem(
                        Guid.NewGuid(),
                        code,
                        GetString(m, "pkg") ?? "",
                        GetString(m, "app") ?? "Phone",
                        GetString(m, "title") ?? "",
                        GetString(m, "key") ?? "",
                        DateTimeOffset.Now
                    );
                    CurrentCode = item;
                    SecurityCodeArrived?.Invoke(item);
                    StateChanged?.Invoke();
                }
                break;

            case "call":
                var state = GetString(m, "state") ?? "idle";
                if (state == "idle")
                {
                    ActiveCall = null;
                }
                else
                {
                    var since = ActiveCall is not null && ActiveCall.State == state
                        ? ActiveCall.Since
                        : DateTimeOffset.Now;
                    ActiveCall = new CallInfo(state, GetString(m, "number"), GetString(m, "name"), since);
                }
                CallChanged?.Invoke(ActiveCall);
                StateChanged?.Invoke();
                break;

            case "media":
                var title = GetString(m, "title") ?? "";
                var app = GetString(m, "app") ?? "";
                if (string.IsNullOrEmpty(title) && string.IsNullOrEmpty(app))
                {
                    Media = null;
                }
                else
                {
                    byte[]? art = null;
                    if (GetString(m, "art") is { Length: > 0 } artB64)
                    {
                        try { art = Convert.FromBase64String(artB64); } catch { }
                    }
                    Media = new MediaInfo(
                        app,
                        title,
                        GetString(m, "artist") ?? "",
                        m.TryGetProperty("playing", out var pl) && pl.ValueKind == JsonValueKind.True,
                        art
                    );
                }
                StateChanged?.Invoke();
                break;

            case "clip":
                if (GetString(m, "text") is { Length: > 0 } clipText)
                {
                    RecordClip(new ClipItem(Guid.NewGuid(), clipText, null, null, true, DateTimeOffset.Now));
                    ClipboardTextFromPhone?.Invoke(clipText);
                }
                break;

            case "clip_image":
                if (GetString(m, "data") is { Length: > 0 } imgB64)
                {
                    try
                    {
                        var bytes = Convert.FromBase64String(imgB64);
                        var mime = GetString(m, "mime") ?? "image/png";
                        RecordClip(new ClipItem(Guid.NewGuid(), null, bytes, mime, true, DateTimeOffset.Now));
                        ClipboardImageFromPhone?.Invoke(bytes, mime);
                        ToastRequested?.Invoke("Image copied from phone", "Ready to paste (Ctrl+V)");
                    }
                    catch { }
                }
                break;

            case "handoff":
                var url = GetString(m, "url") ?? "";
                var isPriv = m.TryGetProperty("private", out var prEl) && prEl.ValueKind == JsonValueKind.True;
                if (string.IsNullOrEmpty(url) && !isPriv)
                {
                    HandoffFromPhone = null;
                }
                else
                {
                    HandoffFromPhone = new HandoffPage(
                        url,
                        GetString(m, "title") ?? url,
                        GetString(m, "app") ?? "Browser",
                        isPriv
                    );
                }
                HandoffChanged?.Invoke(HandoffFromPhone);
                StateChanged?.Invoke();
                break;

            case "file_start":
                if (m.TryGetProperty("id", out var fidEl) && fidEl.TryGetUInt32(out var fid))
                {
                    var name = GetString(m, "name") ?? $"file-{fid}";
                    var size = m.TryGetProperty("size", out var szEl) && szEl.TryGetInt64(out var sz) ? sz : 0;
                    Transfers.HandleFileStart(fid, name, size);
                }
                break;

            case "file_end":
                if (m.TryGetProperty("id", out var eidEl) && eidEl.TryGetUInt32(out var eid))
                    Transfers.HandleFileEnd(eid);
                break;

            case "camera_result":
                if (GetString(m, "data") is { Length: > 0 } camB64)
                {
                    try
                    {
                        var bytes = Convert.FromBase64String(camB64);
                        var mime = GetString(m, "mime") ?? "image/jpeg";
                        CameraResultArrived?.Invoke(bytes, mime);
                    }
                    catch { }
                }
                break;

            case "files_list":
                HandleFilesList(m);
                break;

            case "approval_response":
                if (GetString(m, "id") is { Length: > 0 } reqId && GetString(m, "decision") is { Length: > 0 } dec)
                    AgentApprovalDecision?.Invoke(reqId, dec);
                break;
        }
    }

    private void HandleNotification(JsonElement m)
    {
        var key = GetString(m, "key") ?? Guid.NewGuid().ToString();
        var pkg = GetString(m, "pkg") ?? "";
        var app = GetString(m, "app") ?? "App";
        var title = GetString(m, "title") ?? "";
        var text = GetString(m, "text") ?? "";
        var silent = m.TryGetProperty("silent", out var sEl) && sEl.ValueKind == JsonValueKind.True;
        var timeMs = m.TryGetProperty("time", out var tmEl) && tmEl.TryGetInt64(out var ms) ? ms : DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

        byte[]? pic = null;
        if (GetString(m, "picture") is { Length: > 0 } pB64)
        {
            try { pic = Convert.FromBase64String(pB64); } catch { }
        }

        var actions = new List<NotifActionItem>();
        if (m.TryGetProperty("actions", out var aEl) && aEl.ValueKind == JsonValueKind.Array)
        {
            foreach (var a in aEl.EnumerateArray())
            {
                var idx = a.TryGetProperty("index", out var iEl) && iEl.TryGetInt32(out var i) ? i : 0;
                var lbl = GetString(a, "label") ?? "";
                var rep = a.TryGetProperty("reply", out var rEl) && rEl.ValueKind == JsonValueKind.True;
                if (!string.IsNullOrEmpty(lbl)) actions.Add(new NotifActionItem(idx, lbl, rep));
            }
        }

        var item = new NotificationItem(key, pkg, app, title, text, DateTimeOffset.FromUnixTimeMilliseconds(timeMs), pic, actions, silent);
        lock (_notifications)
        {
            _notifications.RemoveAll(n => n.Key == key);
            _notifications.Insert(0, item);
            if (_notifications.Count > 60) _notifications.RemoveRange(60, _notifications.Count - 60);
        }

        if (!silent) NotificationArrived?.Invoke(item);
        StateChanged?.Invoke();
    }

    private void HandleFilesList(JsonElement m)
    {
        var path = GetString(m, "path") ?? "";
        var list = new List<RemoteFileEntry>();
        if (m.TryGetProperty("entries", out var arr) && arr.ValueKind == JsonValueKind.Array)
        {
            foreach (var e in arr.EnumerateArray())
            {
                var name = GetString(e, "name") ?? "";
                var ep = GetString(e, "path") ?? "";
                var isDir = e.TryGetProperty("dir", out var dEl) && dEl.ValueKind == JsonValueKind.True;
                var size = e.TryGetProperty("size", out var sEl) && sEl.TryGetInt64(out var s) ? s : 0;
                var mod = e.TryGetProperty("mtime", out var mEl) && mEl.TryGetInt64(out var mt) ? DateTimeOffset.FromUnixTimeMilliseconds(mt) : DateTimeOffset.MinValue;
                list.Add(new RemoteFileEntry(name, ep, isDir, size, mod));
            }
        }
        RemoteFilesListed?.Invoke(path, list);
    }

    private void RecordClip(ClipItem item)
    {
        lock (_clips)
        {
            _clips.Insert(0, item);
            if (_clips.Count > 30) _clips.RemoveRange(30, _clips.Count - 30);
        }
        StateChanged?.Invoke();
    }

    public byte[]? GetAppIcon(string pkg) => _appIcons.TryGetValue(pkg, out var b) ? b : null;

    // MARK: - Outgoing commands to Android

    public Task SendJsonAsync(object payload)
    {
        LinkConnection? p;
        lock (_linkGate) p = _primary;
        return p is null ? Task.CompletedTask : p.SendJsonAsync(payload);
    }

    public Task SendClipboardTextAsync(string text)
    {
        RecordClip(new ClipItem(Guid.NewGuid(), text, null, null, false, DateTimeOffset.Now));
        return SendJsonAsync(new { t = "clip", text });
    }

    public Task SendClipboardImageAsync(byte[] bytes, string mime = "image/png")
    {
        RecordClip(new ClipItem(Guid.NewGuid(), null, bytes, mime, false, DateTimeOffset.Now));
        return SendJsonAsync(new { t = "clip_image", mime, data = Convert.ToBase64String(bytes) });
    }

    public Task SendFilesAsync(IReadOnlyList<string> paths)
    {
        LinkConnection? p;
        List<LinkConnection> lanes;
        lock (_linkGate)
        {
            p = _primary;
            lanes = _lanes.ToList();
        }
        if (p is null) return Task.CompletedTask;
        return Transfers.SendFilesAsync(paths, p, lanes);
    }

    public Task SendNotificationActionAsync(string key, int actionIndex, string? replyText = null) =>
        SendJsonAsync(replyText is null
            ? new { t = "notif_action", key, index = actionIndex }
            : new { t = "notif_action", key, index = actionIndex, reply = replyText });

    public Task DismissNotificationAsync(string key) => SendJsonAsync(new { t = "notif_dismiss", key });
    public Task MediaCommandAsync(string cmd) => SendJsonAsync(new { t = "media_ctl", cmd });
    public Task AnswerCallAsync() => SendJsonAsync(new { t = "call_ctl", action = "answer" });
    public Task EndCallAsync() => SendJsonAsync(new { t = "call_ctl", action = "end" });
    public Task RequestCameraAsync(string mode) => SendJsonAsync(new { t = "camera_request", mode });
    public Task ListRemoteFilesAsync(string path = "") => SendJsonAsync(new { t = "files_list", path });
    public Task DownloadRemoteFileAsync(string path) => SendJsonAsync(new { t = "file_pull", path });
    public Task SendHandoffUrlAsync(string url, string title) => SendJsonAsync(new { t = "handoff", url, title, app = "Windows" });

    public void DismissSecurityCode()
    {
        CurrentCode = null;
        StateChanged?.Invoke();
    }

    private static string? GetString(JsonElement m, string prop) =>
        m.TryGetProperty(prop, out var el) && el.ValueKind == JsonValueKind.String ? el.GetString() : null;

    public void Dispose()
    {
        Server.Dispose();
        lock (_linkGate)
        {
            _primary?.Dispose();
            foreach (var l in _lanes) l.Dispose();
            _lanes.Clear();
        }
    }
}
