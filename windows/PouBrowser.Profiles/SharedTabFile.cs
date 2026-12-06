using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PouBrowser;

internal static class SharedTabFile
{
    private const int MaxBytes = 512 * 1024;
    private const int MaxLinks = 100;
    private const int MaxAddressBytes = 2048;
    // The UTF-8 output is a standalone JSON file, never embedded in HTML.
    private static readonly JsonSerializerOptions FileJson = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    private static Uri? SanitizeAddress(string? input)
    {
        if (input is null || Encoding.UTF8.GetByteCount(input) > MaxAddressBytes ||
            input.Any(c => char.IsWhiteSpace(c) || char.IsControl(c) || c == '\\' ||
                char.GetUnicodeCategory(c) == UnicodeCategory.Format)) return null;

        var end = input.AsSpan().IndexOfAny('?', '#');
        var sanitized = end < 0 ? input : input[..end];
        var schemeEnd = sanitized.IndexOf("://", StringComparison.Ordinal);
        if (schemeEnd < 0) return null;
        var path = sanitized.IndexOf('/', schemeEnd + 3);
        // Android shares may contain a literal percent sign in a path.
        sanitized = path < 0 ? sanitized + "/" :
            sanitized[..path] + Regex.Replace(sanitized[path..], "%(?![0-9a-fA-F]{2})", "%25");
        if (Encoding.UTF8.GetByteCount(sanitized) > MaxAddressBytes) return null;
        // Keep the literal host name instead of aliases canonicalized by System.Uri.
        return BrowserAddress.ExternalWebUrl(sanitized) is { Port: > 0 } address ? address : null;
    }

    private static (Uri Address, bool LiteralLoopback) LinkKey(Uri address)
    {
        var link = address.OriginalString.AsSpan();
        var authority = link[(link.IndexOf("://", StringComparison.Ordinal) + 3)..];
        authority = authority[..authority.IndexOf('/')];
        // System.Uri treats "loopback" as an alias for "localhost".
        return (address, authority.Equals("loopback", StringComparison.OrdinalIgnoreCase) ||
            authority.StartsWith("loopback:", StringComparison.OrdinalIgnoreCase));
    }

    internal static IReadOnlyList<Uri> Read(string path)
    {
        using var stream = File.OpenRead(path);
        var length = stream.Length;
        if (length is < 1 or > MaxBytes) throw new InvalidDataException("Choose a tab share of at most 512 KiB.");
        var bytes = new byte[(int)length];
        stream.ReadExactly(bytes);
        if (stream.ReadByte() != -1) throw new InvalidDataException("The tab share changed while it was being read.");

        using var json = JsonDocument.Parse(bytes, new JsonDocumentOptions { MaxDepth = 8, AllowDuplicateProperties = false });
        var root = json.RootElement;
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("format", out var version) ||
            version.ValueKind != JsonValueKind.Number || !version.TryGetInt32(out var number) || number != 1 ||
            !root.TryGetProperty("tabs", out var tabs) || tabs.ValueKind != JsonValueKind.Array ||
            tabs.GetArrayLength() > MaxLinks)
            throw new InvalidDataException("Expected a PouBrowser tab share with up to 100 links.");

        var links = new List<Uri>();
        var seen = new HashSet<(Uri Address, bool LiteralLoopback)>();
        foreach (var tab in tabs.EnumerateArray())
        {
            if (tab.ValueKind != JsonValueKind.String || SanitizeAddress(tab.GetString()) is not { } address)
                throw new InvalidDataException("The tab share contains an unsupported address.");
            if (seen.Add(LinkKey(address))) links.Add(address);
        }
        return links;
    }

    internal static int Write(string path, IEnumerable<string?> input)
    {
        var links = input.Select(SanitizeAddress).OfType<Uri>().DistinctBy(LinkKey).Take(MaxLinks)
            .Select(address => address.OriginalString).ToArray();
        if (links.Length == 0) return 0;
        if (!Path.IsPathFullyQualified(path) || !Path.GetExtension(path).Equals(".json", StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("Choose a destination with the .json extension.", nameof(path));
        var data = JsonSerializer.SerializeToUtf8Bytes(new { format = 1, tabs = links }, FileJson);
        if (data.Length > MaxBytes) throw new InvalidDataException("The tab share exceeds 512 KiB.");

        var temporary = Path.Combine(Path.GetDirectoryName(path)!, Guid.NewGuid().ToString("N") + ".tmp");
        var ownsTemporary = false;
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                ownsTemporary = true;
                stream.Write(data);
            }
            File.Move(temporary, path, overwrite: true);
            ownsTemporary = false;
        }
        finally
        {
            if (ownsTemporary) File.Delete(temporary);
        }
        return links.Length;
    }
}
