using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;

namespace Tandem.Core.Protocol;

/// <summary>
/// One authenticated Tandem Link v1 TCP connection (primary control link or high-speed file lane).
/// Tuned for low latency and high throughput: TCP_NODELAY, 1 MB socket buffers, aggressive keepalive.
/// </summary>
public sealed class LinkConnection : IDisposable
{
    private readonly TcpClient _client;
    private readonly NetworkStream _stream;
    private readonly SemaphoreSlim _sendLock = new(1, 1);
    private readonly CancellationTokenSource _cts = new();

    private byte[]? _recvKey;
    private byte[]? _sendKey;
    private ulong _recvCounter;
    private ulong _sendCounter;
    private int _closed;

    public string? DeviceId { get; private set; }
    public string? RemoteHost { get; }
    public bool IsAuthenticated => _recvKey is not null;

    public event Action<string?>? Authenticated;
    public event Action<JsonElement>? MessageReceived;
    public event Action<uint, byte[]>? ChunkReceived;
    public event Action<uint, ulong, byte[]>? PositionedChunkReceived;
    public event Action? AuthFailed;
    public event Action? Closed;

    public LinkConnection(TcpClient client)
    {
        _client = client;
        ConfigureSocket(client.Client);
        _stream = client.GetStream();
        if (client.Client.RemoteEndPoint is IPEndPoint ep)
        {
            var addr = ep.Address.IsIPv4MappedToIPv6 ? ep.Address.MapToIPv4() : ep.Address;
            RemoteHost = addr.ToString();
        }
    }

    private static void ConfigureSocket(Socket s)
    {
        try
        {
            s.NoDelay = true;
            s.SendBufferSize = 1024 * 1024;
            s.ReceiveBufferSize = 1024 * 1024;
            s.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.KeepAlive, true);
            // Aggressive keepalive (2s idle, 1s interval, 3 probes) so half-open connections
            // after laptop sleep drop immediately and let the phone reconnect cleanly.
            s.SetSocketOption(SocketOptionLevel.Tcp, SocketOptionName.TcpKeepAliveTime, 2);
            s.SetSocketOption(SocketOptionLevel.Tcp, SocketOptionName.TcpKeepAliveInterval, 1);
            s.SetSocketOption(SocketOptionLevel.Tcp, SocketOptionName.TcpKeepAliveRetryCount, 3);
        }
        catch
        {
            // Some OS/socket stacks may ignore keepalive fine-tuning; safe to continue.
        }
    }

    public void StartServerHandshake(IReadOnlyList<(string? Id, byte[] Key)> candidates)
    {
        _ = Task.Run(() => RunServerLoopAsync(candidates, _cts.Token));
    }

    private async Task RunServerLoopAsync(IReadOnlyList<(string? Id, byte[] Key)> candidates, CancellationToken ct)
    {
        try
        {
            var hello = await ReadExactAsync(20, ct).ConfigureAwait(false);
            if (hello is null || !hello.AsSpan(0, 4).SequenceEqual(TandemCrypto.Magic))
            {
                Close();
                return;
            }

            var noncePhone = hello.AsSpan(4, 16).ToArray();
            var nonceHost = TandemCrypto.RandomBytes(16);

            var keyPairs = candidates
                .Select(c =>
                {
                    var (recv, send) = TandemCrypto.DeriveHostKeys(c.Key, noncePhone, nonceHost);
                    return (c.Id, Recv: recv, Send: send);
                })
                .ToList();

            var reply = new byte[20];
            TandemCrypto.Magic.CopyTo(reply, 0);
            nonceHost.CopyTo(reply, 4);
            await _stream.WriteAsync(reply, ct).ConfigureAwait(false);
            await _stream.FlushAsync(ct).ConfigureAwait(false);

            await ReadFramesLoopAsync(keyPairs, ct).ConfigureAwait(false);
        }
        catch
        {
            Close();
        }
    }

    private async Task ReadFramesLoopAsync(List<(string? Id, byte[] Recv, byte[] Send)> candidates, CancellationToken ct)
    {
        var lenBuf = new byte[4];
        while (!ct.IsCancellationRequested)
        {
            if (!await ReadExactIntoAsync(lenBuf, ct).ConfigureAwait(false))
                break;

            var frameLen = BinaryPrimitives.ReadUInt32BigEndian(lenBuf);
            if (frameLen < 16 || frameLen > 4 * 1024 * 1024)
                break;

            var frame = await ReadExactAsync((int)frameLen, ct).ConfigureAwait(false);
            if (frame is null)
                break;

            byte[]? plain = null;
            if (_recvKey is not null)
            {
                plain = TandemCrypto.Open(frame, _recvKey, _recvCounter);
            }
            else
            {
                foreach (var c in candidates)
                {
                    var opened = TandemCrypto.Open(frame, c.Recv, _recvCounter);
                    if (opened is not null)
                    {
                        plain = opened;
                        _recvKey = c.Recv;
                        _sendKey = c.Send;
                        DeviceId = c.Id;
                        candidates.Clear();
                        Authenticated?.Invoke(c.Id);
                        break;
                    }
                }
            }

            if (plain is null)
            {
                if (_recvCounter == 0) AuthFailed?.Invoke();
                break;
            }

            _recvCounter++;
            DispatchPlain(plain);
        }

        Close();
    }

    private void DispatchPlain(byte[] plain)
    {
        if (plain.Length >= 13 && plain[0] == 0x02)
        {
            var id = BinaryPrimitives.ReadUInt32BigEndian(plain.AsSpan(1, 4));
            var offset = BinaryPrimitives.ReadUInt64BigEndian(plain.AsSpan(5, 8));
            PositionedChunkReceived?.Invoke(id, offset, plain[13..]);
        }
        else if (plain.Length >= 5 && plain[0] == 0x01)
        {
            var id = BinaryPrimitives.ReadUInt32BigEndian(plain.AsSpan(1, 4));
            ChunkReceived?.Invoke(id, plain[5..]);
        }
        else
        {
            try
            {
                using var doc = JsonDocument.Parse(plain);
                MessageReceived?.Invoke(doc.RootElement.Clone());
            }
            catch
            {
                // Ignore malformed JSON frames.
            }
        }
    }

    public Task SendJsonAsync(object message, CancellationToken ct = default)
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(message);
        return SendPlainAsync(bytes, ct);
    }

    public Task SendChunkAsync(uint id, ReadOnlyMemory<byte> payload, CancellationToken ct = default)
    {
        var plain = new byte[5 + payload.Length];
        plain[0] = 0x01;
        BinaryPrimitives.WriteUInt32BigEndian(plain.AsSpan(1, 4), id);
        payload.Span.CopyTo(plain.AsSpan(5));
        return SendPlainAsync(plain, ct);
    }

    public Task SendChunkAtAsync(uint id, ulong offset, ReadOnlyMemory<byte> payload, CancellationToken ct = default)
    {
        var plain = new byte[13 + payload.Length];
        plain[0] = 0x02;
        BinaryPrimitives.WriteUInt32BigEndian(plain.AsSpan(1, 4), id);
        BinaryPrimitives.WriteUInt64BigEndian(plain.AsSpan(5, 8), offset);
        payload.Span.CopyTo(plain.AsSpan(13));
        return SendPlainAsync(plain, ct);
    }

    private async Task SendPlainAsync(byte[] plain, CancellationToken ct)
    {
        if (Volatile.Read(ref _closed) != 0) return;
        await _sendLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (_sendKey is null || Volatile.Read(ref _closed) != 0) return;
            var sealedBody = TandemCrypto.Seal(plain, _sendKey, _sendCounter++);
            var wire = new byte[4 + sealedBody.Length];
            BinaryPrimitives.WriteUInt32BigEndian(wire.AsSpan(0, 4), (uint)sealedBody.Length);
            sealedBody.CopyTo(wire, 4);
            await _stream.WriteAsync(wire, ct).ConfigureAwait(false);
        }
        catch
        {
            Close();
        }
        finally
        {
            _sendLock.Release();
        }
    }

    private async Task<byte[]?> ReadExactAsync(int count, CancellationToken ct)
    {
        var buf = new byte[count];
        return await ReadExactIntoAsync(buf, ct).ConfigureAwait(false) ? buf : null;
    }

    private async Task<bool> ReadExactIntoAsync(byte[] buf, CancellationToken ct)
    {
        var read = 0;
        while (read < buf.Length)
        {
            var n = await _stream.ReadAsync(buf.AsMemory(read, buf.Length - read), ct).ConfigureAwait(false);
            if (n <= 0) return false;
            read += n;
        }
        return true;
    }

    public void Close()
    {
        if (Interlocked.Exchange(ref _closed, 1) != 0) return;
        try { _cts.Cancel(); } catch { }
        try { _stream.Dispose(); } catch { }
        try { _client.Dispose(); } catch { }
        Closed?.Invoke();
    }

    public void Dispose() => Close();
}
