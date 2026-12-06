using System.Diagnostics;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Microsoft.Win32;
using Tandem.App.Services;
using Tandem.Core.Protocol;
using Tandem.Core.State;

namespace Tandem.App.UI;

public partial class DynamicIslandWindow : Window
{
    private enum IslandMode { Closed, Open, Code, Call, Transfer, Handoff, Drop }

    private readonly PhoneSession _session;
    private readonly Action _openDashboard;
    private readonly DispatcherTimer _tickTimer;
    private readonly DispatcherTimer _bannerCollapseTimer;

    private IslandMode _mode = IslandMode.Closed;
    private bool _hovering;
    private bool _dragging;
    private bool _codeBannerActive;
    private bool _callBannerActive;
    private string? _lastCallKey;
    private Action? _primaryAction;
    private Action? _secondaryAction;

    public DynamicIslandWindow(PhoneSession session, Action openDashboard)
    {
        InitializeComponent();
        _session = session;
        _openDashboard = openDashboard;

        Loaded += (_, _) =>
        {
            PositionTopCenter();
            UpdateWindowChrome(clickThrough: false);
        };

        _tickTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        _tickTimer.Tick += (_, _) => UpdateLiveClockText();
        _tickTimer.Start();

        _bannerCollapseTimer = new DispatcherTimer();
        _bannerCollapseTimer.Tick += (_, _) =>
        {
            _bannerCollapseTimer.Stop();
            _codeBannerActive = false;
            _callBannerActive = false;
            RefreshMode();
        };

        _session.StateChanged += () => Dispatcher.BeginInvoke(RefreshUi);
        _session.SecurityCodeArrived += OnSecurityCode;
        _session.CallChanged += OnCallChanged;
        _session.TransferUpdated += OnTransferUpdated;
        _session.HandoffChanged += _ => Dispatcher.BeginInvoke(RefreshMode);
    }

    private void PositionTopCenter()
    {
        var screenW = SystemParameters.PrimaryScreenWidth;
        Left = (screenW - Width) / 2.0;
        Top = 0;
    }

    private void UpdateWindowChrome(bool clickThrough)
    {
        var hwnd = new WindowInteropHelper(this).Handle;
        if (hwnd != IntPtr.Zero)
            Win32Interop.ConfigureFloatingOverlay(hwnd, clickThrough);
    }

    private void OnSecurityCode(SecurityCodeItem item)
    {
        Dispatcher.BeginInvoke(() =>
        {
            try { System.Windows.Clipboard.SetText(item.Code); } catch { }
            _codeBannerActive = true;
            _bannerCollapseTimer.Stop();
            _bannerCollapseTimer.Interval = TimeSpan.FromSeconds(7);
            _bannerCollapseTimer.Start();
            RefreshMode();
        });
    }

    private void OnCallChanged(CallInfo? call)
    {
        Dispatcher.BeginInvoke(() =>
        {
            if (call is null || call.State == "idle")
            {
                _callBannerActive = false;
                _lastCallKey = null;
                RefreshMode();
                return;
            }
            if (call.State == "ringing")
            {
                _bannerCollapseTimer.Stop();
                _lastCallKey = $"ringing|{call.Title}";
                _callBannerActive = true;
                RefreshMode();
                return;
            }
            var key = $"{call.State}|{call.Title}";
            if (key != _lastCallKey)
            {
                _lastCallKey = key;
                _callBannerActive = true;
                _bannerCollapseTimer.Stop();
                _bannerCollapseTimer.Interval = TimeSpan.FromSeconds(5);
                _bannerCollapseTimer.Start();
            }
            RefreshMode();
        });
    }

    private void OnTransferUpdated(TransferProgress tp)
    {
        Dispatcher.BeginInvoke(() =>
        {
            RefreshMode();
            if (tp.Finished)
            {
                var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(3.5) };
                t.Tick += (_, _) => { t.Stop(); RefreshMode(); };
                t.Start();
            }
        });
    }

    private void RefreshMode()
    {
        var next = IslandMode.Closed;
        if (_dragging) next = IslandMode.Drop;
        else if (_hovering) next = IslandMode.Open;
        else if (_codeBannerActive && _session.CurrentCode is not null) next = IslandMode.Code;
        else if (_callBannerActive && _session.ActiveCall is { State: not "idle" }) next = IslandMode.Call;
        else if (_session.ActiveTransfer is { Finished: false }) next = IslandMode.Transfer;
        else if (_session.HandoffFromPhone is not null) next = IslandMode.Handoff;

        _mode = next;
        AnimateToMode(next);
        RefreshUi();
    }

    private void AnimateToMode(IslandMode mode)
    {
        var (w, h, r) = mode switch
        {
            IslandMode.Closed => (236.0, 34.0, 17.0),
            IslandMode.Open => (620.0, 184.0, 26.0),
            IslandMode.Drop => (460.0, 118.0, 24.0),
            _ => (430.0, 96.0, 24.0),
        };

        var ease = new BackEase { EasingMode = EasingMode.EaseOut, Amplitude = mode == IslandMode.Closed ? 0.15 : 0.35 };
        var dur = TimeSpan.FromMilliseconds(320);

        IslandShell.BeginAnimation(WidthProperty, new DoubleAnimation(w, dur) { EasingFunction = ease });
        IslandShell.BeginAnimation(HeightProperty, new DoubleAnimation(h, dur) { EasingFunction = ease });
        IslandShell.CornerRadius = new CornerRadius(r);

        ClosedView.Visibility = mode == IslandMode.Closed ? Visibility.Visible : Visibility.Collapsed;
        OpenView.Visibility = mode == IslandMode.Open ? Visibility.Visible : Visibility.Collapsed;
        BannerView.Visibility = mode is not (IslandMode.Closed or IslandMode.Open) ? Visibility.Visible : Visibility.Collapsed;
    }

    private void RefreshUi()
    {
        var connected = _session.IsConnected;
        var accent = connected ? new SolidColorBrush(System.Windows.Media.Color.FromRgb(138, 180, 248)) : new SolidColorBrush(System.Windows.Media.Color.FromRgb(154, 160, 166));
        StatusDot.Fill = accent;
        OpenDot.Fill = accent;

        OpenDeviceName.Text = connected ? _session.PhoneName : "Waiting for Android…";
        OpenBatteryText.Text = _session.Battery is { } b ? $"{b}%{(_session.Charging ? " ⚡" : "")}" : "";

        UpdateLiveClockText();

        if (_session.CurrentCode is { } code)
        {
            GlanceTitle.Text = $"{code.App} · {FormatCode(code.Code)}";
            GlanceSubtitle.Text = "Copied to clipboard · Ready to paste";
        }
        else if (_session.ActiveCall is { State: not "idle" } call)
        {
            GlanceTitle.Text = call.Title;
            GlanceSubtitle.Text = call.State == "active" ? FormatElapsed(call.Since) : "Incoming call";
        }
        else if (_session.Notifications.FirstOrDefault() is { } notif)
        {
            GlanceTitle.Text = string.IsNullOrWhiteSpace(notif.Title) ? notif.App : notif.Title;
            GlanceSubtitle.Text = notif.Text;
        }
        else
        {
            GlanceTitle.Text = connected ? "All caught up" : "Scan QR in Tandem to pair";
            GlanceSubtitle.Text = "Drop files here to send over 4-lane Wi-Fi";
        }

        BannerProgress.Visibility = Visibility.Collapsed;
        BannerSecondaryBtn.Visibility = Visibility.Collapsed;
        _primaryAction = null;
        _secondaryAction = null;

        switch (_mode)
        {
            case IslandMode.Code when _session.CurrentCode is { } c:
                BannerLabel.Text = $"{c.App} · Security code";
                BannerTitle.Text = FormatCode(c.Code);
                BannerPrimaryBtn.Content = "Copy";
                BannerPrimaryBtn.Visibility = Visibility.Visible;
                _primaryAction = () => { try { System.Windows.Clipboard.SetText(c.Code); } catch { } };
                break;

            case IslandMode.Call when _session.ActiveCall is { } ac:
                BannerLabel.Text = ac.State == "ringing" ? "Incoming call" : (ac.State == "dialing" ? "Calling…" : FormatElapsed(ac.Since));
                BannerTitle.Text = ac.Title;
                if (ac.State == "ringing")
                {
                    BannerPrimaryBtn.Content = "Answer";
                    BannerPrimaryBtn.Visibility = Visibility.Visible;
                    BannerSecondaryBtn.Content = "Decline";
                    BannerSecondaryBtn.Visibility = Visibility.Visible;
                    _primaryAction = () => _ = _session.AnswerCallAsync();
                    _secondaryAction = () => _ = _session.EndCallAsync();
                }
                else
                {
                    BannerPrimaryBtn.Visibility = Visibility.Collapsed;
                    BannerSecondaryBtn.Content = "End";
                    BannerSecondaryBtn.Visibility = Visibility.Visible;
                    _secondaryAction = () => _ = _session.EndCallAsync();
                }
                break;

            case IslandMode.Transfer when _session.ActiveTransfer is { } tr:
                BannerLabel.Text = tr.ToPhone ? $"Sending to {_session.PhoneName}" : "Receiving from phone";
                BannerTitle.Text = tr.Name;
                BannerProgress.Visibility = Visibility.Visible;
                BannerProgress.Maximum = Math.Max(1, tr.TotalBytes);
                BannerProgress.Value = Math.Min(tr.TotalBytes, tr.DoneBytes);
                BannerPrimaryBtn.Visibility = Visibility.Collapsed;
                BannerSecondaryBtn.Content = "Cancel";
                BannerSecondaryBtn.Visibility = Visibility.Visible;
                _secondaryAction = () => _session.Transfers.CancelAll();
                break;

            case IslandMode.Handoff when _session.HandoffFromPhone is { } ho:
                BannerLabel.Text = $"Continue from {_session.PhoneName}";
                BannerTitle.Text = ho.IsPrivate ? "Private tab" : ho.Title;
                BannerPrimaryBtn.Content = "Open";
                BannerPrimaryBtn.Visibility = string.IsNullOrWhiteSpace(ho.Url) ? Visibility.Collapsed : Visibility.Visible;
                _primaryAction = () =>
                {
                    if (!string.IsNullOrWhiteSpace(ho.Url))
                        Process.Start(new ProcessStartInfo(ho.Url) { UseShellExecute = true });
                };
                break;

            case IslandMode.Drop:
                BannerLabel.Text = "Encrypted 4-lane Wi-Fi transfer";
                BannerTitle.Text = $"Drop to send to {_session.PhoneName}";
                BannerPrimaryBtn.Visibility = Visibility.Collapsed;
                break;
        }
    }

    private void UpdateLiveClockText()
    {
        if (_session.CurrentCode is { } c)
        {
            ClosedLeftText.Text = c.App;
            ClosedRightText.Text = FormatCode(c.Code);
            ClosedRightText.Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(138, 180, 248));
        }
        else if (_session.ActiveCall is { State: not "idle" } call)
        {
            ClosedLeftText.Text = call.Title;
            ClosedRightText.Text = call.State == "active" ? FormatElapsed(call.Since) : "Call";
            ClosedRightText.Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(74, 222, 128));
            if (_mode == IslandMode.Call && call.State == "active")
                BannerLabel.Text = FormatElapsed(call.Since);
        }
        else if (_session.IsConnected)
        {
            ClosedLeftText.Text = _session.PhoneName;
            ClosedRightText.Text = _session.Battery is { } b ? $"{b}%" : "Online";
            ClosedRightText.Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(203, 213, 225));
        }
        else
        {
            ClosedLeftText.Text = "Tandem";
            ClosedRightText.Text = "Offline";
            ClosedRightText.Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(148, 163, 184));
        }
    }

    private static string FormatElapsed(DateTimeOffset since)
    {
        var elapsed = DateTimeOffset.Now - since;
        if (elapsed < TimeSpan.Zero) elapsed = TimeSpan.Zero;
        return elapsed.TotalHours >= 1
            ? $"{(int)elapsed.TotalHours}:{elapsed.Minutes:D2}:{elapsed.Seconds:D2}"
            : $"{elapsed.Minutes}:{elapsed.Seconds:D2}";
    }

    private static string FormatCode(string code) =>
        code.Length == 6 ? $"{code[..3]} {code[3..]}" : code;

    private void OnIslandMouseEnter(object sender, System.Windows.Input.MouseEventArgs e)
    {
        _hovering = true;
        RefreshMode();
    }

    private void OnIslandMouseLeave(object sender, System.Windows.Input.MouseEventArgs e)
    {
        _hovering = false;
        RefreshMode();
    }

    private void OnIslandClick(object sender, System.Windows.Input.MouseButtonEventArgs e)
    {
        if (_mode == IslandMode.Closed)
        {
            _hovering = true;
            RefreshMode();
        }
    }

    private void OnFileDragEnter(object sender, System.Windows.DragEventArgs e)
    {
        if (e.Data.GetDataPresent(System.Windows.DataFormats.FileDrop))
        {
            _dragging = true;
            RefreshMode();
        }
    }

    private void OnFileDragLeave(object sender, System.Windows.DragEventArgs e)
    {
        _dragging = false;
        RefreshMode();
    }

    private void OnFileDrop(object sender, System.Windows.DragEventArgs e)
    {
        _dragging = false;
        RefreshMode();
        if (e.Data.GetData(System.Windows.DataFormats.FileDrop) is string[] files && files.Length > 0)
            _ = _session.SendFilesAsync(files);
    }

    private void OnOpenDashboardClick(object sender, RoutedEventArgs e) => _openDashboard();
    private void OnMirrorClick(object sender, RoutedEventArgs e) => ScrcpyLauncher.Launch(_session.RemoteHost, out _);
    private void OnPhotoClick(object sender, RoutedEventArgs e) => _ = _session.RequestCameraAsync("photo");
    private void OnScanClick(object sender, RoutedEventArgs e) => _ = _session.RequestCameraAsync("document");

    private void OnSendFilesClick(object sender, RoutedEventArgs e)
    {
        var dlg = new Microsoft.Win32.OpenFileDialog { Multiselect = true, Title = "Send files to Android" };
        if (dlg.ShowDialog() == true && dlg.FileNames.Length > 0)
            _ = _session.SendFilesAsync(dlg.FileNames);
    }

    private void OnBannerPrimaryClick(object sender, RoutedEventArgs e) => _primaryAction?.Invoke();
    private void OnBannerSecondaryClick(object sender, RoutedEventArgs e) => _secondaryAction?.Invoke();
}
