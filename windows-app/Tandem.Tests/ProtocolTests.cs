using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using Tandem.Core.Protocol;
using Tandem.Core.State;
using Xunit;

namespace Tandem.Tests;

public sealed class ProtocolTests
{
    [Fact]
    public void CryptoRoundTripMatchesTandemLinkV1()
    {
        var psk = TandemCrypto.RandomBytes(32);
        var noncePhone = TandemCrypto.RandomBytes(16);
        var nonceHost = TandemCrypto.RandomBytes(16);

        var (hostRecv, hostSend) = TandemCrypto.DeriveHostKeys(psk, noncePhone, nonceHost);
        var (phoneSend, phoneRecv) = TandemCrypto.DerivePhoneKeys(psk, noncePhone, nonceHost);

        Assert.Equal(hostRecv, phoneSend);
        Assert.Equal(hostSend, phoneRecv);

        var plain = Encoding.UTF8.GetBytes("""{"t":"hello","name":"Pixel 9 Pro"}""");
        var sealedFrame = TandemCrypto.Seal(plain, phoneSend, counter: 0);
        var opened = TandemCrypto.Open(sealedFrame, hostRecv, counter: 0);

        Assert.NotNull(opened);
        Assert.Equal(plain, opened);
        Assert.Null(TandemCrypto.Open(sealedFrame, hostRecv, counter: 1));
    }

    [Fact]
    public async Task EndToEndHandshakeAndMultiLaneFileTransfer()
    {
        var tmpDir = Path.Combine(Path.GetTempPath(), "tandem-win-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tmpDir);
        try
        {
            var pairing = new PairingStore(Path.Combine(tmpDir, "pairing.json"));
            var psk = pairing.PendingKey;
            var port = GetFreePort();

            using var session = new PhoneSession(pairing, port);
            session.Transfers.DownloadsDirectory = Path.Combine(tmpDir, "downloads");
            session.Start();

            var codeReceived = new TaskCompletionSource<SecurityCodeItem>();
            session.SecurityCodeArrived += c => codeReceived.TrySetResult(c);

            var fileDone = new TaskCompletionSource<TransferProgress>();
            session.TransferUpdated += tp => { if (tp.Finished) fileDone.TrySetResult(tp); };

            using var phone = new TcpClient();
            await phone.ConnectAsync(IPAddress.Loopback, port);
            var stream = phone.GetStream();

            // Perform TDM1 handshake as Android phone
            var nonceP = TandemCrypto.RandomBytes(16);
            var hello = new byte[20];
            TandemCrypto.Magic.CopyTo(hello, 0);
            nonceP.CopyTo(hello, 4);
            await stream.WriteAsync(hello);

            var reply = new byte[20];
            await ReadExactAsync(stream, reply);
            Assert.True(reply.AsSpan(0, 4).SequenceEqual(TandemCrypto.Magic));
            var nonceH = reply.AsSpan(4, 16).ToArray();

            var (phoneSend, _) = TandemCrypto.DerivePhoneKeys(psk, nonceP, nonceH);
            ulong counter = 0;

            async Task SendEncrypted(byte[] plain)
            {
                var body = TandemCrypto.Seal(plain, phoneSend, counter++);
                var frame = new byte[4 + body.Length];
                BinaryPrimitives.WriteUInt32BigEndian(frame.AsSpan(0, 4), (uint)body.Length);
                body.CopyTo(frame, 4);
                await stream.WriteAsync(frame);
            }

            await SendEncrypted(JsonSerializer.SerializeToUtf8Bytes(new { t = "hello", name = "Pixel Test", kind = "phone" }));
            await SendEncrypted(JsonSerializer.SerializeToUtf8Bytes(new { t = "security_code", code = "847291", pkg = "com.google.android.gm", app = "Gmail", title = "OpenAI", key = "k1" }));

            var code = await codeReceived.Task.WaitAsync(TimeSpan.FromSeconds(5));
            Assert.Equal("847291", code.Code);
            Assert.Equal("Gmail", code.App);

            // Send positioned (multi-lane 0x02) file chunks out-of-order and verify exact reassembly
            var filePayload = TandemCrypto.RandomBytes(300_000);
            await SendEncrypted(JsonSerializer.SerializeToUtf8Bytes(new { t = "file_start", id = 7, name = "test.bin", size = filePayload.Length }));

            var part2 = MakePositionedChunk(7, 150_000, filePayload.AsSpan(150_000));
            var part1 = MakePositionedChunk(7, 0, filePayload.AsSpan(0, 150_000));
            await SendEncrypted(part2);
            await SendEncrypted(part1);
            await SendEncrypted(JsonSerializer.SerializeToUtf8Bytes(new { t = "file_end", id = 7 }));

            var done = await fileDone.Task.WaitAsync(TimeSpan.FromSeconds(5));
            Assert.False(done.Failed);
            Assert.NotNull(done.SavedPath);
            Assert.Equal(filePayload, await File.ReadAllBytesAsync(done.SavedPath!));
        }
        finally
        {
            try { Directory.Delete(tmpDir, recursive: true); } catch { }
        }
    }

    private static byte[] MakePositionedChunk(uint id, ulong offset, ReadOnlySpan<byte> bytes)
    {
        var buf = new byte[13 + bytes.Length];
        buf[0] = 0x02;
        BinaryPrimitives.WriteUInt32BigEndian(buf.AsSpan(1, 4), id);
        BinaryPrimitives.WriteUInt64BigEndian(buf.AsSpan(5, 8), offset);
        bytes.CopyTo(buf.AsSpan(13));
        return buf;
    }

    private static async Task ReadExactAsync(NetworkStream s, byte[] buf)
    {
        var read = 0;
        while (read < buf.Length)
        {
            var n = await s.ReadAsync(buf.AsMemory(read, buf.Length - read));
            Assert.True(n > 0);
            read += n;
        }
    }

    private static int GetFreePort()
    {
        using var l = new TcpListener(IPAddress.Loopback, 0);
        l.Start();
        return ((IPEndPoint)l.LocalEndpoint).Port;
    }
}
