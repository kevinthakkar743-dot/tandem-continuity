using System.ComponentModel;
using System.IO;
using System.Windows;
using Tandem.App.Services;
using Tandem.Core.Protocol;
using Tandem.Core.State;

namespace Tandem.App.UI;

public partial class DashboardWindow : Window
{
    private readonly PhoneSession _session;

    public sealed record ClipRow(string SourceLabel, string Preview, string? RawText);

    public DashboardWindow(PhoneSession session)
    {
        InitializeComponent();
        _session = session;
        _session.StateChanged += () => Dispatcher.BeginInvoke(Refresh);
        _session.CameraResultArrived += OnCameraResult;
        Loaded += (_, _) => Refresh();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        // Hide to system tray instead of exiting so instant wake & Dynamic Island keep running.
        e.Cancel = true;
        Hide();
    }

    public void Refresh()
    {
        DeviceTitle.Text = _session.IsConnected ? _session.PhoneName : "Tandem for Windows";
        DeviceSubtitle.Text = _session.IsConnected
            ? $"Connected · {(_session.Battery is { } b ? $"{b}% · " : "")}{_session.WifiName ?? _session.RemoteHost ?? "Encrypted Wi-Fi"}"
            : "Waiting for paired Android phone on Wi-Fi…";

        NotifList.ItemsSource = _session.Notifications;
        ClipList.ItemsSource = _session.Clips.Select(c => new ClipRow(
            c.FromPhone ? $"From {_session.PhoneName} · {c.Time:t}" : $"From Windows · {c.Time:t}",
            c.Text ?? $"[Image · {c.Mime ?? "image/png"}]",
            c.Text
        )).ToList();

        var qrPayload = _session.Pairing.BuildQrText();
        QrImage.Source = QrHelper.GenerateQrImage(qrPayload);
        LanInfoText.Text = $"Local IP: {PairingStore.GetLocalLanIPv4() ?? "Unavailable"} · Port {LinkServer.DefaultPort}";
        PairedList.ItemsSource = _session.Pairing.Devices.Select(d => $"{d.Name} ({d.LastHost ?? d.Id})").ToList();
    }

    private void OnCameraResult(byte[] bytes, string mime)
    {
        var ext = mime.Contains("pdf") ? "pdf" : "jpg";
        var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, $"Tandem-Capture-{DateTime.Now:yyyyMMdd-HHmmss}.{ext}");
        File.WriteAllBytes(path, bytes);
    }

    private void OnSendFilesClick(object sender, RoutedEventArgs e)
    {
        var dlg = new Microsoft.Win32.OpenFileDialog { Multiselect = true, Title = "Send files to Android" };
        if (dlg.ShowDialog() == true && dlg.FileNames.Length > 0)
            _ = _session.SendFilesAsync(dlg.FileNames);
    }

    private void OnWindowDrop(object sender, System.Windows.DragEventArgs e)
    {
        if (e.Data.GetData(System.Windows.DataFormats.FileDrop) is string[] files && files.Length > 0)
            _ = _session.SendFilesAsync(files);
    }

    private void OnMirrorClick(object sender, RoutedEventArgs e)
    {
        if (!ScrcpyLauncher.Launch(_session.RemoteHost, out var msg))
            System.Windows.MessageBox.Show(msg, "Tandem Mirror", MessageBoxButton.OK, MessageBoxImage.Information);
    }

    private void OnPhotoClick(object sender, RoutedEventArgs e) => _ = _session.RequestCameraAsync("photo");
    private void OnScanClick(object sender, RoutedEventArgs e) => _ = _session.RequestCameraAsync("document");

    private void OnClipDoubleClick(object sender, System.Windows.Input.MouseButtonEventArgs e)
    {
        if (ClipList.SelectedItem is ClipRow { RawText: { Length: > 0 } txt })
        {
            try { System.Windows.Clipboard.SetText(txt); } catch { }
        }
    }
}
