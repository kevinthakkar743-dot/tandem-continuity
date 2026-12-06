using System.Drawing;
using System.Windows;
using Microsoft.Win32;
using Tandem.App.Services;
using Tandem.App.UI;
using Tandem.Core.State;

namespace Tandem.App;

public partial class App : System.Windows.Application
{
    private const string RunRegistryKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string AppName = "Tandem";

    private Mutex? _singleInstance;
    private PhoneSession? _session;
    private AgentApprovalServer? _approvalServer;
    private WakeReconnectService? _wakeService;
    private ClipboardBridge? _clipboardBridge;
    private DynamicIslandWindow? _island;
    private DashboardWindow? _dashboard;
    private System.Windows.Forms.NotifyIcon? _tray;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        _singleInstance = new Mutex(true, "Local\\TandemContinuityWindowsApp", out var createdNew);
        if (!createdNew)
        {
            Shutdown();
            return;
        }

        _session = new PhoneSession();
        _approvalServer = new AgentApprovalServer(_session);
        _wakeService = new WakeReconnectService(_session);
        _clipboardBridge = new ClipboardBridge(_session);

        _dashboard = new DashboardWindow(_session);
        _island = new DynamicIslandWindow(_session, ShowDashboard);
        _island.Show();
        _clipboardBridge.Attach(_island);

        SetupTrayIcon();

        _session.Start();
        _approvalServer.Start();

        // First launch before pairing: open the QR pairing dashboard automatically.
        if (!_session.Pairing.IsPaired)
            ShowDashboard();
    }

    private void SetupTrayIcon()
    {
        _tray = new System.Windows.Forms.NotifyIcon
        {
            Text = "Tandem — Android Continuity",
            Icon = SystemIcons.Application,
            Visible = true,
        };

        var menu = new System.Windows.Forms.ContextMenuStrip();
        menu.Items.Add("Open Tandem", null, (_, _) => ShowDashboard());
        menu.Items.Add("Toggle Dynamic Island", null, (_, _) =>
        {
            if (_island is null) return;
            if (_island.IsVisible) _island.Hide(); else _island.Show();
        });

        var startupItem = new System.Windows.Forms.ToolStripMenuItem("Start with Windows")
        {
            Checked = IsAutoStartEnabled(),
            CheckOnClick = true,
        };
        startupItem.Click += (_, _) => SetAutoStart(startupItem.Checked);
        menu.Items.Add(startupItem);

        menu.Items.Add(new System.Windows.Forms.ToolStripSeparator());
        menu.Items.Add("Reconnect Now", null, (_, _) => _session?.OnSystemWakeOrNetworkChange());
        menu.Items.Add("Quit Tandem", null, (_, _) => QuitApp());

        _tray.ContextMenuStrip = menu;
        _tray.DoubleClick += (_, _) => ShowDashboard();
    }

    private void ShowDashboard()
    {
        if (_dashboard is null) return;
        _dashboard.Refresh();
        _dashboard.Show();
        _dashboard.WindowState = WindowState.Normal;
        _dashboard.Activate();
    }

    private static bool IsAutoStartEnabled()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunRegistryKey, false);
        return key?.GetValue(AppName) is string;
    }

    private static void SetAutoStart(bool enable)
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunRegistryKey, true);
        if (key is null) return;
        if (enable && Environment.ProcessPath is { Length: > 0 } exe)
            key.SetValue(AppName, $"\"{exe}\"");
        else
            key.DeleteValue(AppName, throwOnMissingValue: false);
    }

    private void QuitApp()
    {
        _tray?.Dispose();
        _clipboardBridge?.Dispose();
        _wakeService?.Dispose();
        _approvalServer?.Dispose();
        _session?.Dispose();
        _singleInstance?.Dispose();
        Shutdown();
    }
}
