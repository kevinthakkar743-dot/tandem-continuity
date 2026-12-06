using System.Net.NetworkInformation;
using Microsoft.Win32;
using Tandem.Core.State;

namespace Tandem.App.Services;

/// <summary>
/// Hooks Windows power-resume (`PowerModes.Resume`) and network-interface change events
/// so Tandem drops stale sleep sockets and re-announces `_tandem._tcp` immediately on wake.
/// </summary>
public sealed class WakeReconnectService : IDisposable
{
    private readonly PhoneSession _session;
    private long _lastTriggerTicks;

    public WakeReconnectService(PhoneSession session)
    {
        _session = session;
        SystemEvents.PowerModeChanged += OnPowerModeChanged;
        NetworkChange.NetworkAddressChanged += OnNetworkChanged;
        NetworkChange.NetworkAvailabilityChanged += OnNetworkAvailabilityChanged;
    }

    private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
    {
        if (e.Mode == PowerModes.Resume)
            TriggerWake();
    }

    private void OnNetworkChanged(object? sender, EventArgs e) => TriggerWake();

    private void OnNetworkAvailabilityChanged(object? sender, NetworkAvailabilityEventArgs e)
    {
        if (e.IsAvailable) TriggerWake();
    }

    private void TriggerWake()
    {
        var now = DateTime.UtcNow.Ticks;
        var prev = Interlocked.Read(ref _lastTriggerTicks);
        if (now - prev < TimeSpan.FromMilliseconds(500).Ticks) return;
        Interlocked.Exchange(ref _lastTriggerTicks, now);

        _session.OnSystemWakeOrNetworkChange();
    }

    public void Dispose()
    {
        SystemEvents.PowerModeChanged -= OnPowerModeChanged;
        NetworkChange.NetworkAddressChanged -= OnNetworkChanged;
        NetworkChange.NetworkAvailabilityChanged -= OnNetworkAvailabilityChanged;
    }
}
