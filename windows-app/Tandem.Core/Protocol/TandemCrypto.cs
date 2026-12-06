using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using Org.BouncyCastle.Crypto.Modes;
using Org.BouncyCastle.Crypto.Parameters;

namespace Tandem.Core.Protocol;

/// <summary>
/// Wire-compatible implementation of Tandem Link v1 cryptography:
/// 20-byte TDM1 hello ("TDM1" + 16-byte nonce), HKDF-SHA256 key derivation
/// ("tandem p2m" and "tandem m2p"), and RFC 8439 ChaCha20-Poly1305 AEAD
/// with 12-byte big-endian counter nonces ([0,0,0,0 || counter_be64]).
/// </summary>
public static class TandemCrypto
{
    public static readonly byte[] Magic = Encoding.ASCII.GetBytes("TDM1");
    private static readonly byte[] InfoP2M = Encoding.UTF8.GetBytes("tandem p2m");
    private static readonly byte[] InfoM2P = Encoding.UTF8.GetBytes("tandem m2p");

    public static byte[] RandomBytes(int length)
    {
        var buf = new byte[length];
        RandomNumberGenerator.Fill(buf);
        return buf;
    }

    public static (byte[] RecvKey, byte[] SendKey) DeriveHostKeys(ReadOnlySpan<byte> psk, ReadOnlySpan<byte> noncePhone, ReadOnlySpan<byte> nonceHost)
    {
        Span<byte> salt = stackalloc byte[32];
        noncePhone.CopyTo(salt[..16]);
        nonceHost.CopyTo(salt[16..]);

        var recvKey = HKDF.DeriveKey(HashAlgorithmName.SHA256, psk.ToArray(), 32, salt.ToArray(), InfoP2M);
        var sendKey = HKDF.DeriveKey(HashAlgorithmName.SHA256, psk.ToArray(), 32, salt.ToArray(), InfoM2P);
        return (recvKey, sendKey);
    }

    public static (byte[] SendKey, byte[] RecvKey) DerivePhoneKeys(ReadOnlySpan<byte> psk, ReadOnlySpan<byte> noncePhone, ReadOnlySpan<byte> nonceHost)
    {
        var (p2m, m2p) = DeriveHostKeys(psk, noncePhone, nonceHost);
        return (p2m, m2p);
    }

    public static byte[] MakeNonce(ulong counter)
    {
        var nonce = new byte[12];
        BinaryPrimitives.WriteUInt64BigEndian(nonce.AsSpan(4, 8), counter);
        return nonce;
    }

    public static byte[] Seal(ReadOnlySpan<byte> plaintext, byte[] key, ulong counter)
    {
        var cipher = new Org.BouncyCastle.Crypto.Modes.ChaCha20Poly1305();
        cipher.Init(true, new AeadParameters(new KeyParameter(key), 128, MakeNonce(counter)));
        var input = plaintext.ToArray();
        var output = new byte[cipher.GetOutputSize(input.Length)];
        var len = cipher.ProcessBytes(input, 0, input.Length, output, 0);
        len += cipher.DoFinal(output, len);
        return len == output.Length ? output : output[..len];
    }

    public static byte[]? Open(ReadOnlySpan<byte> ciphertextAndTag, byte[] key, ulong counter)
    {
        if (ciphertextAndTag.Length < 16) return null;
        try
        {
            var cipher = new Org.BouncyCastle.Crypto.Modes.ChaCha20Poly1305();
            cipher.Init(false, new AeadParameters(new KeyParameter(key), 128, MakeNonce(counter)));
            var input = ciphertextAndTag.ToArray();
            var output = new byte[cipher.GetOutputSize(input.Length)];
            var len = cipher.ProcessBytes(input, 0, input.Length, output, 0);
            len += cipher.DoFinal(output, len);
            return len == output.Length ? output : output[..len];
        }
        catch
        {
            return null;
        }
    }
}
