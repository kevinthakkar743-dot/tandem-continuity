using System.Diagnostics;
using System.IO;
using System.Windows.Media.Imaging;
using QRCoder;

namespace Tandem.App.Services;

/// <summary>
/// Launches scrcpy.exe (bundled alongside Tandem.exe or on PATH) for wireless Android mirroring.
/// </summary>
public static class ScrcpyLauncher
{
    public static bool Launch(string? host, out string status)
    {
        var scrcpy = FindExecutable("scrcpy.exe");
        if (scrcpy is null)
        {
            status = "Install scrcpy (winget install Genymobile.scrcpy) to enable screen mirroring.";
            return false;
        }

        try
        {
            var args = "--window-title \"Tandem Mirror\" --stay-awake --turn-screen-off";
            if (!string.IsNullOrWhiteSpace(host))
                args = $"--tcpip={host} " + args;

            Process.Start(new ProcessStartInfo
            {
                FileName = scrcpy,
                Arguments = args,
                UseShellExecute = false,
                CreateNoWindow = true,
            });
            status = "Mirroring started";
            return true;
        }
        catch (Exception ex)
        {
            status = $"Could not launch scrcpy: {ex.Message}";
            return false;
        }
    }

    private static string? FindExecutable(string exeName)
    {
        var local = Path.Combine(AppContext.BaseDirectory, exeName);
        if (File.Exists(local)) return local;

        var pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
        foreach (var dir in pathEnv.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
        {
            var candidate = Path.Combine(dir.Trim(), exeName);
            if (File.Exists(candidate)) return candidate;
        }
        return null;
    }
}

public static class QrHelper
{
    public static BitmapImage GenerateQrImage(string payload)
    {
        using var gen = new QRCodeGenerator();
        using var data = gen.CreateQrCode(payload, QRCodeGenerator.ECCLevel.M);
        using var png = new PngByteQRCode(data);
        var bytes = png.GetGraphic(10);

        using var ms = new MemoryStream(bytes);
        var bmp = new BitmapImage();
        bmp.BeginInit();
        bmp.CacheOption = BitmapCacheOption.OnLoad;
        bmp.StreamSource = ms;
        bmp.EndInit();
        bmp.Freeze();
        return bmp;
    }
}
