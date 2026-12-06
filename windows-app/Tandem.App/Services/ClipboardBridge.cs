using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Imaging;
using Tandem.Core.State;

namespace Tandem.App.Services;

/// <summary>
/// Event-driven Windows clipboard bridge using WM_CLIPBOARDUPDATE (zero polling).
/// Syncs both text and PNG images bidirectionally with a SHA-256 loop guard.
/// </summary>
public sealed class ClipboardBridge : IDisposable
{
    private const int MaxImageBytes = 4 * 1024 * 1024;

    private readonly PhoneSession _session;
    private HwndSource? _source;
    private string? _lastHash;

    public ClipboardBridge(PhoneSession session)
    {
        _session = session;
        _session.ClipboardTextFromPhone += OnRemoteText;
        _session.ClipboardImageFromPhone += OnRemoteImage;
    }

    public void Attach(Window owner)
    {
        var helper = new WindowInteropHelper(owner);
        var hwnd = helper.EnsureHandle();
        _source = HwndSource.FromHwnd(hwnd);
        _source?.AddHook(WndProc);
        Win32Interop.AddClipboardFormatListener(hwnd);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == Win32Interop.WM_CLIPBOARDUPDATE)
            ReadLocalClipboard();
        return IntPtr.Zero;
    }

    private void ReadLocalClipboard()
    {
        if (!_session.IsConnected) return;
        try
        {
            if (System.Windows.Clipboard.ContainsImage())
            {
                var img = System.Windows.Clipboard.GetImage();
                if (img is not null)
                {
                    using var ms = new MemoryStream();
                    var enc = new PngBitmapEncoder();
                    enc.Frames.Add(BitmapFrame.Create(img));
                    enc.Save(ms);
                    var bytes = ms.ToArray();
                    if (bytes.Length is > 0 and <= MaxImageBytes)
                    {
                        var hash = Sha256(bytes);
                        if (hash == _lastHash) return;
                        _lastHash = hash;
                        _ = _session.SendClipboardImageAsync(bytes, "image/png");
                        return;
                    }
                }
            }

            if (System.Windows.Clipboard.ContainsText())
            {
                var text = System.Windows.Clipboard.GetText();
                if (string.IsNullOrEmpty(text)) return;
                var hash = Sha256(Encoding.UTF8.GetBytes(text));
                if (hash == _lastHash) return;
                _lastHash = hash;
                _ = _session.SendClipboardTextAsync(text);
            }
        }
        catch
        {
            // Clipboard can briefly be locked by another Windows process; safe to ignore.
        }
    }

    private void OnRemoteText(string text)
    {
        _lastHash = Sha256(Encoding.UTF8.GetBytes(text));
        System.Windows.Application.Current.Dispatcher.BeginInvoke(() =>
        {
            try { System.Windows.Clipboard.SetText(text); } catch { }
        });
    }

    private void OnRemoteImage(byte[] bytes, string mime)
    {
        _lastHash = Sha256(bytes);
        System.Windows.Application.Current.Dispatcher.BeginInvoke(() =>
        {
            try
            {
                using var ms = new MemoryStream(bytes);
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.StreamSource = ms;
                bmp.EndInit();
                bmp.Freeze();
                System.Windows.Clipboard.SetImage(bmp);
            }
            catch { }
        });
    }

    private static string Sha256(byte[] data) =>
        Convert.ToHexString(SHA256.HashData(data));

    public void Dispose()
    {
        _session.ClipboardTextFromPhone -= OnRemoteText;
        _session.ClipboardImageFromPhone -= OnRemoteImage;
        if (_source is not null)
        {
            Win32Interop.RemoveClipboardFormatListener(_source.Handle);
            _source.RemoveHook(WndProc);
        }
    }
}
