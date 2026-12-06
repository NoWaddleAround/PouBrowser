using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PouBrowser;

internal sealed record BrowserBookmark(string Address, string Title, string[]? FolderPath = null);

internal sealed class BrowserBookmarks(string directory)
{
    private const int MaxAddressLength = 8192;
    private const int MaxRecordBytes = 128 * 1024;
    private const int MaxImportBytes = 8 * 1024 * 1024;
    private const int MaxImportEntries = 50_000;
    private const int MaxFolderDepth = 32;
    private const int MaxFolderName = 256;
    private static readonly object WriteGate = new();
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);
    private static readonly Regex HtmlRows = new(
        """
        <!--.*?(?:-->|\z)
        | <script\b[^>]*>.*?(?:</script\s*>|\z)
        | <style\b[^>]*>.*?(?:</style\s*>|\z)
        | <textarea\b[^>]*>.*?(?:</textarea\s*>|\z)
        | <title\b[^>]*>.*?(?:</title\s*>|\z)
        | <DT>\s*<A\s+HREF\s*=\s*(?:"(?<double>[^"]*)"|'(?<single>[^']*)')(?:[^"'>]|"[^"]*"|'[^']*')*>(?<title>[^<]*)</A\s*>
        | <DT>\s*<H3(?:\s+(?:[^"'>]|"[^"]*"|'[^']*')*)?>(?<folder>[^<]*)</H3\s*>
        | (?<listStart><DL(?:\s+(?:[^"'>]|"[^"]*"|'[^']*')*)?\s*>)
        | (?<listEnd></DL\s*>)
        | </?[a-z](?:[^"'>]|"[^"]*"|'[^']*')*>
        """,
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.NonBacktracking |
        RegexOptions.Singleline | RegexOptions.IgnorePatternWhitespace,
        TimeSpan.FromSeconds(2));

    internal IReadOnlyList<BrowserBookmark> List()
    {
        var bookmarks = new List<BrowserBookmark>();
        if (!Directory.Exists(directory)) return bookmarks;

        foreach (var file in Directory.EnumerateFiles(directory, "*.bookmark"))
        {
            if (Read(file) is { } bookmark) bookmarks.Add(bookmark);
        }

        return bookmarks.OrderBy(bookmark => bookmark.Title, StringComparer.CurrentCultureIgnoreCase)
            .ThenBy(bookmark => bookmark.Address, StringComparer.Ordinal).ToArray();
    }

    internal void ExportHtml(string path)
    {
        if (!Path.IsPathFullyQualified(path) ||
            !Path.GetExtension(path).Equals(".html", StringComparison.OrdinalIgnoreCase))
        {
            throw new ArgumentException("Choose a destination with the .html extension.", nameof(path));
        }

        var bookmarks = List();
        var temporary = Path.Combine(Path.GetDirectoryName(path)!, Guid.NewGuid().ToString("N") + ".tmp");
        var ownsTemporary = false;
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                ownsTemporary = true;
                using var output = new StreamWriter(stream, new UTF8Encoding(false));
                output.WriteLine("""
                    <!DOCTYPE NETSCAPE-Bookmark-file-1>
                    <META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">
                    <TITLE>Bookmarks</TITLE>
                    <H1>Bookmarks</H1>
                    <DL><p>
                    """);
                WriteHtmlFolder(output, bookmarks, depth: 0);
                output.WriteLine("</DL><p>");
            }
            File.Move(temporary, path, overwrite: true);
            ownsTemporary = false;
        }
        finally
        {
            if (ownsTemporary) File.Delete(temporary);
        }
    }

    private static void WriteHtmlFolder(TextWriter output, IEnumerable<BrowserBookmark> bookmarks, int depth)
    {
        var nested = new Dictionary<string, List<BrowserBookmark>>(StringComparer.Ordinal);
        foreach (var bookmark in bookmarks)
        {
            if (bookmark.FolderPath is { } path && path.Length > depth)
            {
                if (!nested.TryGetValue(path[depth], out var entries)) nested.Add(path[depth], entries = new());
                entries.Add(bookmark);
                continue;
            }
            var address = WebUtility.HtmlEncode(bookmark.Address);
            var title = WebUtility.HtmlEncode(bookmark.Title);
            output.WriteLine($"    <DT><A HREF=\"{address}\">{title}</A>");
        }
        foreach (var (name, entries) in nested)
        {
            output.WriteLine($"    <DT><H3>{WebUtility.HtmlEncode(name)}</H3>");
            output.WriteLine("    <DL><p>");
            WriteHtmlFolder(output, entries, depth + 1);
            output.WriteLine("    </DL><p>");
        }
    }

    internal static IReadOnlyList<BrowserBookmark> ReadImport(string path)
    {
        using var stream = File.OpenRead(path);
        var length = stream.Length;
        if (length is < 1 or > MaxImportBytes)
            throw new InvalidDataException("Choose a bookmark file no larger than 8 MiB.");

        var bytes = new byte[(int)length];
        stream.ReadExactly(bytes);
        if (stream.ReadByte() != -1) throw new InvalidDataException("The bookmark file changed while it was being read.");
        var text = StrictUtf8.GetString(bytes).TrimStart('\uFEFF').TrimStart();
        if (text.StartsWith("<!DOCTYPE NETSCAPE-Bookmark-file-1>", StringComparison.OrdinalIgnoreCase))
            return ParseHtml(text);
        if (text.StartsWith('{')) return ParseChromium(text);
        throw new InvalidDataException("Choose a Netscape HTML export or a Chromium Bookmarks file.");
    }

    private static IReadOnlyList<BrowserBookmark> ParseHtml(string html)
    {
        var bookmarks = new List<BrowserBookmark>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var folders = new List<(int ListDepth, string Name)>();
        string? pendingFolder = null;
        var depth = 0;
        foreach (Match row in HtmlRows.Matches(html))
        {
            if (row.Groups["folder"].Success)
                pendingFolder = FolderName(WebUtility.HtmlDecode(row.Groups["folder"].Value));
            else if (row.Groups["listStart"].Success)
            {
                depth++;
                if (pendingFolder is { Length: > 0 } name)
                {
                    if (folders.Count == MaxFolderDepth) throw FolderLimit();
                    folders.Add((depth, name));
                }
                pendingFolder = null;
            }
            else if (row.Groups["listEnd"].Success)
            {
                if (folders.Count > 0 && folders[^1].ListDepth == depth) folders.RemoveAt(folders.Count - 1);
                if (depth > 0) depth--;
                pendingFolder = null;
            }
            else if (row.Groups["title"].Success)
            {
                var raw = row.Groups["double"].Success ? row.Groups["double"].Value : row.Groups["single"].Value;
                AddImportRow(WebUtility.HtmlDecode(raw), WebUtility.HtmlDecode(row.Groups["title"].Value),
                    folders.Select(folder => folder.Name), bookmarks, seen);
                pendingFolder = null;
            }
        }
        return bookmarks;
    }

    private static IReadOnlyList<BrowserBookmark> ParseChromium(string text)
    {
        try
        {
            using var json = JsonDocument.Parse(text, new JsonDocumentOptions { MaxDepth = 128 });
            if (json.RootElement.ValueKind != JsonValueKind.Object ||
                !json.RootElement.TryGetProperty("roots", out var roots) || roots.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException("The Chromium file does not contain bookmark roots.");

            var bookmarks = new List<BrowserBookmark>();
            var seen = new HashSet<string>(StringComparer.Ordinal);
            var foundRoot = false;
            foreach (var root in roots.EnumerateObject())
            {
                if (!TryReadFolder(root.Value, out var children)) continue;
                foundRoot = true;
                ReadChildren(children, FolderPathFor(null, ReadString(root.Value, "name")));
            }
            if (!foundRoot) throw new InvalidDataException("The Chromium file does not contain a bookmark folder.");
            return bookmarks;

            void ReadChildren(JsonElement children, string[]? path)
            {
                foreach (var child in children.EnumerateArray())
                {
                    if (child.ValueKind != JsonValueKind.Object) continue;
                    if (TryReadFolder(child, out var nested))
                        ReadChildren(nested, FolderPathFor(path, ReadString(child, "name")));
                    else if (ReadString(child, "type") == "url" && ReadString(child, "url") is { } address)
                        AddImportRow(address, ReadString(child, "name"), path, bookmarks, seen);
                }
            }
        }
        catch (JsonException error)
        {
            throw new InvalidDataException("The Chromium bookmark file is invalid.", error);
        }
    }

    private static bool TryReadFolder(JsonElement node, out JsonElement children)
    {
        children = default;
        return node.ValueKind == JsonValueKind.Object && ReadString(node, "type") == "folder" &&
            node.TryGetProperty("children", out children) && children.ValueKind == JsonValueKind.Array;
    }

    private static string? ReadString(JsonElement node, string key) =>
        node.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static void AddImportRow(string address, string? title, IEnumerable<string>? path,
        List<BrowserBookmark> bookmarks, HashSet<string> seen)
    {
        if (address.Any(char.IsControl) || BookmarkUrl(address.Trim()) is not { } url || !seen.Add(FileName(url)))
            return;
        if (bookmarks.Count == MaxImportEntries)
            throw new InvalidDataException("Choose a bookmark file with at most 50,000 distinct links.");
        bookmarks.Add(new BrowserBookmark(url.AbsoluteUri, DisplayTitle(title, url), CleanFolderPath(path)));
    }

    internal (int Added, int UnreadableConflicts, bool Complete) Import(IReadOnlyList<BrowserBookmark> bookmarks)
    {
        var added = 0;
        var unreadableConflicts = 0;
        foreach (var bookmark in bookmarks)
        {
            try
            {
                if (Add(bookmark.Address, bookmark.Title, bookmark.FolderPath)) added++;
            }
            catch (InvalidDataException)
            {
                unreadableConflicts++;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                return (added, unreadableConflicts, false);
            }
        }
        return (added, unreadableConflicts, true);
    }

    internal bool Add(string address, string? title, string[]? folderPath = null)
    {
        if (BookmarkUrl(address) is not { } url) throw new ArgumentException("Only HTTP and HTTPS pages can be bookmarked.");
        lock (WriteGate) return Publish(url, title, folderPath);
    }

    private bool Publish(Uri url, string? title, string[]? folderPath)
    {
        Directory.CreateDirectory(directory);
        var destination = Path.Combine(directory, FileName(url));
        if (File.Exists(destination)) return AlreadySaved(destination);

        var record = new BrowserBookmark(url.AbsoluteUri, DisplayTitle(title, url), CleanFolderPath(folderPath));
        try
        {
            WriteRecord(destination, record, overwrite: false);
            return true;
        }
        catch (IOException) when (File.Exists(destination))
        {
            return AlreadySaved(destination);
        }
    }

    internal bool Edit(BrowserBookmark expected, string title, string[] folderPath)
    {
        if (BookmarkUrl(expected.Address) is not { } address) return false;
        lock (WriteGate)
        {
            var file = Path.Combine(directory, FileName(address));
            if (Read(file) is not { } current || current.Address != expected.Address || current.Title != expected.Title ||
                !(current.FolderPath ?? Array.Empty<string>()).SequenceEqual(expected.FolderPath ?? Array.Empty<string>(),
                    StringComparer.Ordinal))
                return false;

            var updated = current with { Title = DisplayTitle(title, address), FolderPath = CleanFolderPath(folderPath) };
            WriteRecord(file, updated, overwrite: true);
            return true;
        }
    }

    private static void WriteRecord(string destination, BrowserBookmark record, bool overwrite)
    {
        var temporary = Path.Combine(Path.GetDirectoryName(destination)!, Guid.NewGuid().ToString("N") + ".tmp");
        var ownsTemporary = false;
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                ownsTemporary = true;
                stream.Write(JsonSerializer.SerializeToUtf8Bytes(record));
            }
            File.Move(temporary, destination, overwrite);
            ownsTemporary = false;
        }
        finally
        {
            if (ownsTemporary) File.Delete(temporary);
        }
    }

    internal bool Remove(string address)
    {
        if (BookmarkUrl(address) is not { } url) throw new ArgumentException("This bookmark address is invalid.");
        lock (WriteGate)
        {
            var file = Path.Combine(directory, FileName(url));
            try
            {
                File.GetAttributes(file);
                File.Delete(file);
                return true;
            }
            catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException)
            {
                return false;
            }
        }
    }

    private static bool AlreadySaved(string file)
    {
        if (Read(file) is null) throw new InvalidDataException("The saved bookmark is unreadable.");
        return false;
    }

    private static BrowserBookmark? Read(string file)
    {
        try
        {
            if ((File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0) return null;
            using var input = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            var length = input.Length;
            if (length is < 1 or > MaxRecordBytes) return null;

            var data = new byte[(int)length];
            input.ReadExactly(data);
            var saved = JsonSerializer.Deserialize<BrowserBookmark>(data);
            if (saved?.Address is null || BookmarkUrl(saved.Address) is not { } address ||
                Path.GetFileName(file) != FileName(address)) return null;
            return new BrowserBookmark(address.AbsoluteUri, DisplayTitle(saved.Title, address), CleanFolderPath(saved.FolderPath));
        }
        catch (Exception error) when (error is JsonException or IOException or InvalidDataException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    private static Uri? BookmarkUrl(string address)
    {
        if (address.Length > MaxAddressLength) return null;
        var url = BrowserAddress.WebUrl(address);
        return url is not null && url.AbsoluteUri.Length <= MaxAddressLength ? url : null;
    }

    private static string FileName(Uri url)
    {
        var key = url.GetComponents(UriComponents.HttpRequestUrl, UriFormat.UriEscaped);
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(key))) + ".bookmark";
    }

    private static string[]? FolderPathFor(string[]? path, string? title)
    {
        var name = FolderName(title);
        if (name.Length == 0) return path;
        if (path?.Length == MaxFolderDepth) throw FolderLimit();
        return [.. (path ?? Array.Empty<string>()), name];
    }

    private static string[]? CleanFolderPath(IEnumerable<string>? path)
    {
        var names = path?.Select(FolderName).Where(name => name.Length > 0).Take(MaxFolderDepth + 1).ToArray();
        if (names?.Length > MaxFolderDepth) throw FolderLimit();
        return names is { Length: > 0 } ? names : null;
    }

    private static InvalidDataException FolderLimit() =>
        new($"Bookmark paths can contain up to {MaxFolderDepth} named folders of {MaxFolderName} characters each.");

    private static string FolderName(string? name)
    {
        if (name?.Trim().Length > MaxFolderName) throw FolderLimit();
        return PlainText(name, MaxFolderName);
    }

    private static string DisplayTitle(string? title, Uri address)
    {
        var plain = PlainText(title, 250);
        return plain.Length == 0 ? address.Host : plain;
    }

    private static string PlainText(string? value, int limit)
    {
        if (string.IsNullOrWhiteSpace(value)) return "";
        var result = new StringBuilder();
        foreach (var rune in value.EnumerateRunes())
        {
            if (Rune.GetUnicodeCategory(rune) is UnicodeCategory.Control or UnicodeCategory.Format) continue;
            if (result.Length + rune.Utf16SequenceLength > limit) break;
            result.Append(rune.ToString());
        }
        return result.ToString().Trim();
    }
}
