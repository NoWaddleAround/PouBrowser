using System;
using System.Buffers.Binary;
using System.IO;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PouBrowser;

internal readonly record struct BrowserLaunchMessage(Uri? Address)
{
    private const int MaxAddressBytes = 128 * 1024;
    private static readonly UTF8Encoding Utf8 = new(false, true);

    internal async Task WriteAsync(Stream stream, CancellationToken cancellation)
    {
        var text = Address?.OriginalString ?? "";
        var count = Utf8.GetByteCount(text);
        if (count > MaxAddressBytes) throw new InvalidDataException("The startup address is too large.");
        var frame = new byte[sizeof(int) + count];
        BinaryPrimitives.WriteInt32LittleEndian(frame, count);
        Utf8.GetBytes(text.AsSpan(), frame.AsSpan(sizeof(int)));
        await stream.WriteAsync(frame.AsMemory(), cancellation).ConfigureAwait(false);
    }

    internal static async Task<BrowserLaunchMessage?> ReadAsync(Stream stream, CancellationToken cancellation)
    {
        var header = new byte[sizeof(int)];
        await stream.ReadExactlyAsync(header.AsMemory(), cancellation).ConfigureAwait(false);
        var count = BinaryPrimitives.ReadInt32LittleEndian(header);
        if (count is < 0 or > MaxAddressBytes) return null;
        if (count == 0) return new BrowserLaunchMessage(null);

        var data = new byte[count];
        await stream.ReadExactlyAsync(data.AsMemory(), cancellation).ConfigureAwait(false);
        try
        {
            return BrowserAddress.ExternalWebUrl(Utf8.GetString(data)) is { } address
                ? new BrowserLaunchMessage(address) : null;
        }
        catch (DecoderFallbackException)
        {
            return null;
        }
    }
}
