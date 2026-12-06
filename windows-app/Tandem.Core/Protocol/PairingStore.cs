using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json;

namespace Tandem.Core.Protocol;

public sealed record PairedDevice(
    string Id,
    byte[] Key,
    string Name,
    string Kind = "phone",
    string? LastHost = null
);

/// <summary>
/// Persists paired devices, host ID, and pending QR key in %AppData%\Tandem\pairing.json.
/// </summary>
public sealed class PairingStore
{
    private readonly string _path;
    private readonly object _gate = new();
    private readonly List<PairedDevice> _devices = [];

    public string HostId { get; private set; }
    public byte[] PendingKey { get; private set; }

    public PairingStore(string? customPath = null)
    {
        var dir = customPath is not null
            ? Path.GetDirectoryName(customPath)!
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Tandem");
        Directory.CreateDirectory(dir);
        _path = customPath ?? Path.Combine(dir, "pairing.json");
        HostId = NewId();
        PendingKey = TandemCrypto.RandomBytes(32);
        Load();
        Save();
    }

    public IReadOnlyList<PairedDevice> Devices
    {
        get { lock (_gate) return _devices.ToList(); }
    }

    public bool IsPaired
    {
        get { lock (_gate) return _devices.Count > 0; }
    }

    public IReadOnlyList<(string? Id, byte[] Key)> Candidates
    {
        get
        {
            lock (_gate)
            {
                var list = _devices.Select(d => ((string?)d.Id, d.Key)).ToList();
                list.Add((null, PendingKey));
                return list;
            }
        }
    }

    public string AdoptPending(string? remoteHost = null)
    {
        lock (_gate)
        {
            var id = NewId();
            _devices.Add(new PairedDevice(id, PendingKey, "Android phone", "phone", remoteHost));
            PendingKey = TandemCrypto.RandomBytes(32);
            Save();
            return id;
        }
    }

    public void UpdateDevice(string id, string name, string kind, string? lastHost = null)
    {
        lock (_gate)
        {
            var idx = _devices.FindIndex(d => d.Id == id);
            if (idx < 0) return;
            var cur = _devices[idx];
            var next = cur with
            {
                Name = string.IsNullOrWhiteSpace(name) ? cur.Name : name,
                Kind = string.IsNullOrWhiteSpace(kind) ? cur.Kind : kind,
                LastHost = string.IsNullOrWhiteSpace(lastHost) ? cur.LastHost : lastHost,
            };
            if (next != cur)
            {
                _devices[idx] = next;
                Save();
            }
        }
    }

    public void Forget(string id)
    {
        lock (_gate)
        {
            if (_devices.RemoveAll(d => d.Id == id) > 0)
                Save();
        }
    }

    public string BuildQrText(int port = LinkServer.DefaultPort)
    {
        var keyB64Url = Convert.ToBase64String(PendingKey)
            .Replace('+', '-')
            .Replace('/', '_')
            .TrimEnd('=');
        var hostName = Uri.EscapeDataString(Environment.MachineName);
        var ip = GetLocalLanIPv4() ?? "";
        return $"tandem://pair?id={HostId}&k={keyB64Url}&h={ip}&p={port}&n={hostName}";
    }

    public static string? GetLocalLanIPv4()
    {
        string? fallback = null;
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (nic.OperationalStatus != OperationalStatus.Up) continue;
            if (nic.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel) continue;
            var desc = nic.Description.ToLowerInvariant();
            if (desc.Contains("virtual") || desc.Contains("vethernet") || desc.Contains("wsl") || desc.Contains("hyper-v"))
                continue;

            foreach (var ua in nic.GetIPProperties().UnicastAddresses)
            {
                if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                if (IPAddress.IsLoopback(ua.Address)) continue;
                var ip = ua.Address.ToString();
                if (ip.StartsWith("169.254.", StringComparison.Ordinal)) continue;
                if (nic.NetworkInterfaceType == NetworkInterfaceType.Wireless80211)
                    return ip;
                fallback ??= ip;
            }
        }
        return fallback;
    }

    private static string NewId()
    {
        var bytes = TandemCrypto.RandomBytes(4);
        return Convert.ToHexString(bytes).ToLowerInvariant();
    }

    private void Load()
    {
        if (!File.Exists(_path)) return;
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllText(_path));
            var root = doc.RootElement;
            if (root.TryGetProperty("id", out var idEl) && idEl.GetString() is { Length: > 0 } id)
                HostId = id;
            if (root.TryGetProperty("pending", out var pEl) && pEl.GetString() is { Length: > 0 } p)
                PendingKey = Convert.FromBase64String(p);
            if (root.TryGetProperty("devices", out var devs) && devs.ValueKind == JsonValueKind.Array)
            {
                _devices.Clear();
                foreach (var d in devs.EnumerateArray())
                {
                    var devId = d.GetProperty("id").GetString();
                    var keyStr = d.GetProperty("key").GetString();
                    if (string.IsNullOrEmpty(devId) || string.IsNullOrEmpty(keyStr)) continue;
                    var name = d.TryGetProperty("name", out var nEl) ? nEl.GetString() ?? "Device" : "Device";
                    var kind = d.TryGetProperty("kind", out var kEl) ? kEl.GetString() ?? "phone" : "phone";
                    var lastHost = d.TryGetProperty("lastHost", out var hEl) ? hEl.GetString() : null;
                    _devices.Add(new PairedDevice(devId, Convert.FromBase64String(keyStr), name, kind, lastHost));
                }
            }
        }
        catch
        {
            // Ignore malformed pairing file and regenerate clean defaults.
        }
    }

    private void Save()
    {
        var payload = new
        {
            id = HostId,
            pending = Convert.ToBase64String(PendingKey),
            devices = _devices.Select(d => new
            {
                id = d.Id,
                key = Convert.ToBase64String(d.Key),
                name = d.Name,
                kind = d.Kind,
                lastHost = d.LastHost,
            }).ToArray(),
        };
        var json = JsonSerializer.Serialize(payload, new JsonSerializerOptions { WriteIndented = true });
        var tmp = _path + ".tmp";
        File.WriteAllText(tmp, json);
        File.Move(tmp, _path, overwrite: true);
    }
}
