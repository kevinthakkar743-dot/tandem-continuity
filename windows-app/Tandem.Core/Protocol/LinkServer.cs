using System.Net;
using System.Net.Sockets;
using Makaretu.Dns;

namespace Tandem.Core.Protocol;

/// <summary>
/// Listens on TCP port 47801 for paired Android devices and advertises `_tandem._tcp` over mDNS.
/// Supports instant wake re-announcement so phones reconnect within milliseconds after laptop resume.
/// </summary>
public sealed class LinkServer : IDisposable
{
    public const int DefaultPort = 47801;

    private readonly PairingStore _pairing;
    private readonly int _port;
    private TcpListener? _listener;
    private MulticastService? _mdns;
    private ServiceDiscovery? _sd;
    private ServiceProfile? _profile;
    private CancellationTokenSource? _cts;

    public event Action<LinkConnection>? ConnectionAccepted;

    public LinkServer(PairingStore pairing, int port = DefaultPort)
    {
        _pairing = pairing;
        _port = port;
    }

    public void Start()
    {
        Stop();
        _cts = new CancellationTokenSource();

        _listener = new TcpListener(IPAddress.Any, _port);
        _listener.Server.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        _listener.Start(backlog: 32);

        StartMdns();
        _ = Task.Run(() => AcceptLoopAsync(_cts.Token));
    }

    /// <summary>
    /// Called immediately on Windows wake (`PowerModes.Resume`) or Wi-Fi change to flush
    /// stale mDNS state and burst fresh `_tandem._tcp` announcements so Android reconnects instantly.
    /// </summary>
    public void ReannounceForInstantWake()
    {
        try
        {
            StopMdns();
            StartMdns();
            if (_sd is not null && _profile is not null)
            {
                _sd.Announce(_profile);
                // Second burst 400ms later once Wi-Fi DHCP/ARP settles after standby.
                _ = Task.Run(async () =>
                {
                    await Task.Delay(400).ConfigureAwait(false);
                    try { _sd?.Announce(_profile); } catch { }
                    await Task.Delay(1200).ConfigureAwait(false);
                    try { _sd?.Announce(_profile); } catch { }
                });
            }
        }
        catch
        {
            // Ignore transient NIC errors immediately after wake.
        }
    }

    private void StartMdns()
    {
        try
        {
            _mdns = new MulticastService();
            _sd = new ServiceDiscovery(_mdns);
            var instanceName = $"Tandem on {Environment.MachineName}";
            _profile = new ServiceProfile(instanceName, "_tandem._tcp", (ushort)_port);
            _profile.AddProperty("id", _pairing.HostId);
            _sd.Advertise(_profile);
            _mdns.Start();
            _sd.Announce(_profile);
        }
        catch
        {
            // mDNS is best-effort; direct last-IP connection still works even on strict networks.
        }
    }

    private void StopMdns()
    {
        try { if (_profile is not null) _sd?.Unadvertise(_profile); } catch { }
        try { _sd?.Dispose(); } catch { }
        try { _mdns?.Stop(); _mdns?.Dispose(); } catch { }
        _profile = null;
        _sd = null;
        _mdns = null;
    }

    private async Task AcceptLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested && _listener is not null)
        {
            try
            {
                var client = await _listener.AcceptTcpClientAsync(ct).ConfigureAwait(false);
                var conn = new LinkConnection(client);
                ConnectionAccepted?.Invoke(conn);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch
            {
                await Task.Delay(250, ct).ConfigureAwait(false);
            }
        }
    }

    public void Stop()
    {
        try { _cts?.Cancel(); } catch { }
        try { _listener?.Stop(); } catch { }
        StopMdns();
        _listener = null;
        _cts?.Dispose();
        _cts = null;
    }

    public void Dispose() => Stop();
}
