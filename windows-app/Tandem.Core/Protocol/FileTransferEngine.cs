using Microsoft.Win32.SafeHandles;
using System.Collections.Concurrent;

namespace Tandem.Core.Protocol;

public sealed record TransferProgress(
    uint Id,
    string Name,
    long DoneBytes,
    long TotalBytes,
    bool ToPhone,
    bool Finished,
    bool Failed,
    bool Cancelled,
    string? SavedPath = null
);

/// <summary>
/// High-throughput 4-lane parallel file transfer engine.
/// Uses 256 KB chunks spread round-robin across all active TCP lanes (0x02 positioned chunks)
/// and lock-free RandomAccess disk I/O for maximum Wi-Fi saturation.
/// </summary>
public sealed class FileTransferEngine
{
    public const int ChunkSize = 256 * 1024;
    private const int MaxInFlightPerLane = 8;

    private readonly ConcurrentDictionary<uint, IncomingFile> _incoming = new();
    private CancellationTokenSource _sendCts = new();
    private uint _nextId = 1;

    public event Action<TransferProgress>? ProgressChanged;

    public string DownloadsDirectory { get; set; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");

    private sealed class IncomingFile : IDisposable
    {
        public uint Id { get; init; }
        public string Name { get; init; } = "";
        public string FinalPath { get; init; } = "";
        public string TempPath { get; init; } = "";
        public long Total { get; init; }
        public SafeFileHandle Handle { get; init; } = null!;
        public long Done;
        public long SeqOffset;

        public void Dispose() => Handle.Dispose();
    }

    public void HandleFileStart(uint id, string name, long size)
    {
        Directory.CreateDirectory(DownloadsDirectory);
        var safeName = Path.GetFileName(name);
        if (string.IsNullOrWhiteSpace(safeName)) safeName = $"tandem-{id}.bin";

        var finalPath = UniquePath(Path.Combine(DownloadsDirectory, safeName));
        var tempPath = finalPath + ".tandempart";
        var handle = File.OpenHandle(tempPath, FileMode.Create, FileAccess.ReadWrite, FileShare.Read, FileOptions.Asynchronous, size > 0 ? size : 0);

        var state = new IncomingFile
        {
            Id = id,
            Name = safeName,
            FinalPath = finalPath,
            TempPath = tempPath,
            Total = size,
            Handle = handle,
        };
        _incoming[id] = state;
        ProgressChanged?.Invoke(new TransferProgress(id, safeName, 0, size, false, false, false, false));
    }

    public void HandleChunk(uint id, byte[] data)
    {
        if (!_incoming.TryGetValue(id, out var f)) return;
        var offset = Interlocked.Add(ref f.SeqOffset, data.Length) - data.Length;
        RandomAccess.Write(f.Handle, data, offset);
        var done = Interlocked.Add(ref f.Done, data.Length);
        ProgressChanged?.Invoke(new TransferProgress(id, f.Name, done, f.Total, false, false, false, false));
    }

    public void HandleChunkAt(uint id, ulong offset, byte[] data)
    {
        if (!_incoming.TryGetValue(id, out var f)) return;
        RandomAccess.Write(f.Handle, data, (long)offset);
        var done = Interlocked.Add(ref f.Done, data.Length);
        ProgressChanged?.Invoke(new TransferProgress(id, f.Name, done, f.Total, false, false, false, false));
    }

    public void HandleFileEnd(uint id)
    {
        if (!_incoming.TryRemove(id, out var f)) return;
        f.Dispose();
        try
        {
            File.Move(f.TempPath, f.FinalPath, overwrite: true);
            ProgressChanged?.Invoke(new TransferProgress(id, f.Name, f.Total, f.Total, false, true, false, false, f.FinalPath));
        }
        catch
        {
            ProgressChanged?.Invoke(new TransferProgress(id, f.Name, f.Done, f.Total, false, true, true, false));
        }
    }

    public void CancelAll()
    {
        try { _sendCts.Cancel(); } catch { }
        _sendCts = new CancellationTokenSource();
        foreach (var kv in _incoming)
        {
            if (_incoming.TryRemove(kv.Key, out var f))
            {
                f.Dispose();
                try { File.Delete(f.TempPath); } catch { }
                ProgressChanged?.Invoke(new TransferProgress(f.Id, f.Name, f.Done, f.Total, false, true, true, true));
            }
        }
    }

    public async Task SendFilesAsync(
        IReadOnlyList<string> filePaths,
        LinkConnection primary,
        IReadOnlyList<LinkConnection> lanes)
    {
        var ct = _sendCts.Token;
        var paths = lanes.Count > 0 ? lanes : [primary];
        var maxInFlight = Math.Max(4, paths.Count * MaxInFlightPerLane);

        foreach (var path in filePaths)
        {
            if (ct.IsCancellationRequested || !File.Exists(path)) continue;
            var info = new FileInfo(path);
            var id = Interlocked.Increment(ref _nextId);
            var name = info.Name;
            var total = info.Length;

            await primary.SendJsonAsync(new { t = "file_start", id, name, size = total }, ct).ConfigureAwait(false);
            ProgressChanged?.Invoke(new TransferProgress(id, name, 0, total, true, false, false, false));

            try
            {
                using var handle = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.Read, FileOptions.Asynchronous | FileOptions.SequentialScan);
                var inFlight = new SemaphoreSlim(maxInFlight, maxInFlight);
                var tasks = new List<Task>();
                long offset = 0;
                long sent = 0;
                var turn = 0;

                while (offset < total && !ct.IsCancellationRequested)
                {
                    await inFlight.WaitAsync(ct).ConfigureAwait(false);
                    var toRead = (int)Math.Min(ChunkSize, total - offset);
                    var buf = new byte[toRead];
                    var read = await RandomAccess.ReadAsync(handle, buf, offset, ct).ConfigureAwait(false);
                    if (read <= 0)
                    {
                        inFlight.Release();
                        break;
                    }

                    var chunkOffset = (ulong)offset;
                    offset += read;
                    var lane = paths[turn++ % paths.Count];
                    var payload = read == buf.Length ? buf : buf[..read];

                    tasks.Add(Task.Run(async () =>
                    {
                        try
                        {
                            if (paths.Count == 1)
                                await lane.SendChunkAsync(id, payload, ct).ConfigureAwait(false);
                            else
                                await lane.SendChunkAtAsync(id, chunkOffset, payload, ct).ConfigureAwait(false);

                            var nowSent = Interlocked.Add(ref sent, payload.Length);
                            ProgressChanged?.Invoke(new TransferProgress(id, name, nowSent, total, true, false, false, false));
                        }
                        finally
                        {
                            inFlight.Release();
                        }
                    }, ct));
                }

                await Task.WhenAll(tasks).ConfigureAwait(false);
                await primary.SendJsonAsync(new { t = "file_end", id }, ct).ConfigureAwait(false);
                ProgressChanged?.Invoke(new TransferProgress(id, name, total, total, true, true, false, false));
            }
            catch (OperationCanceledException)
            {
                ProgressChanged?.Invoke(new TransferProgress(id, name, 0, total, true, true, true, true));
                break;
            }
            catch
            {
                ProgressChanged?.Invoke(new TransferProgress(id, name, 0, total, true, true, true, false));
            }
        }
    }

    private static string UniquePath(string path)
    {
        if (!File.Exists(path)) return path;
        var dir = Path.GetDirectoryName(path)!;
        var stem = Path.GetFileNameWithoutExtension(path);
        var ext = Path.GetExtension(path);
        for (var i = 2; i < 1000; i++)
        {
            var candidate = Path.Combine(dir, $"{stem} ({i}){ext}");
            if (!File.Exists(candidate)) return candidate;
        }
        return path;
    }
}
