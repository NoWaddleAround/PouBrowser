using System.Text;
using System.Text.RegularExpressions;

namespace PouBrowser;

/// <summary>Chrome Web Store packages: which page offers one, where to get it, and the zip inside.</summary>
static class Crx
{
    static readonly Regex detail = new(@"^https://chromewebstore\.google\.com/detail/(?:[^/?#]+/)?([a-p]{32})(?:[/?#]|$)");

    /// <summary>The extension ID a Web Store detail page is about, or null.</summary>
    public static string? StoreId(Uri? page) => page == null ? null : detail.Match(page.AbsoluteUri) is { Success: true } m ? m.Groups[1].Value : null;

    /// <summary>Google's update service hands out the package Chrome itself would install.</summary>
    public static string Download(string id, string browserVersion) =>
        "https://clients2.google.com/service/update2/crx?response=redirect&acceptformat=crx2,crx3&prodversion=" +
        Uri.EscapeDataString(browserVersion.Split(' ')[0]) + "&x=id%3D" + id + "%26uc";

    /// <summary>Chrome's extension ID for a public key: the first 16 bytes of its SHA-256, as letters a to p.</summary>
    public static string IdOf(byte[] publicKey) =>
        string.Concat(System.Security.Cryptography.SHA256.HashData(publicKey)[..16].Select(b => $"{(char)('a' + (b >> 4))}{(char)('a' + (b & 15))}"));

    /// <summary>
    /// The package's public key whose ID is <paramref name="id"/>, for the manifest's <c>key</c>: unpacked without it,
    /// the extension gets an ID from its folder, and its own app or site no longer knows it.
    /// </summary>
    public static byte[]? PublicKey(byte[] crx, string id)
    {
        if (crx.Length < 16 || Encoding.ASCII.GetString(crx, 0, 4) != "Cr24") return null;
        var version = BitConverter.ToUInt32(crx, 4);
        if (version == 2)
        {
            var length = (int)BitConverter.ToUInt32(crx, 8);
            return 16L + length <= crx.Length && crx[16..(16 + length)] is var key && IdOf(key) == id ? key : null;
        }
        if (version != 3) return null;
        var end = 12 + (int)BitConverter.ToUInt32(crx, 8);
        if (end > crx.Length) return null;
        // CrxFileHeader: fields 2 and 3 are AsymmetricKeyProof messages whose field 1 is the public key.
        foreach (var (field, proof) in Fields(crx, 12, end))
            if (field is 2 or 3)
                foreach (var (inner, key) in Fields(proof, 0, proof.Length))
                    if (inner == 1 && IdOf(key) == id) return key;
        return null;
    }

    /// <summary>The length-delimited fields of a protobuf message; other wire types are skipped.</summary>
    static IEnumerable<(long field, byte[] value)> Fields(byte[] data, int at, int end)
    {
        while (at < end)
        {
            var tag = Varint(data, ref at, end);
            switch (tag & 7)
            {
                case 0: Varint(data, ref at, end); break;
                case 1: at += 8; break;
                case 5: at += 4; break;
                case 2:
                    var length = Varint(data, ref at, end);
                    if (length < 0 || at + length > end) yield break;
                    yield return (tag >> 3, data[at..(at + (int)length)]);
                    at += (int)length;
                    break;
                default: yield break;
            }
        }
    }

    static long Varint(byte[] data, ref int at, int end)
    {
        long value = 0;
        for (var shift = 0; at < end && shift < 64; shift += 7)
        {
            var b = data[at++];
            value |= (long)(b & 0x7F) << shift;
            if (b < 0x80) return value;
        }
        return -1;
    }

    /// <summary>The zip archive inside a CRX2 or CRX3 file (a plain zip passes through).</summary>
    public static byte[] Zip(byte[] crx)
    {
        if (crx.Length >= 4 && crx[0] == 'P' && crx[1] == 'K') return crx;
        if (crx.Length < 16 || Encoding.ASCII.GetString(crx, 0, 4) != "Cr24") throw new InvalidDataException("Not a Chrome extension package");
        var start = BitConverter.ToUInt32(crx, 4) switch
        {
            3 => 12L + BitConverter.ToUInt32(crx, 8),
            2 => 16L + BitConverter.ToUInt32(crx, 8) + BitConverter.ToUInt32(crx, 12),
            _ => throw new InvalidDataException("Unknown package version"),
        };
        if (start + 4 > crx.Length) throw new InvalidDataException("Damaged package");
        return crx[(int)start..];
    }
}
