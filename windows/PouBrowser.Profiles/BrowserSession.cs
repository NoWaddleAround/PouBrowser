using System;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace PouBrowser;

internal sealed record BrowserSessionSnapshot(string?[] Tabs, int Selected);

internal sealed class BrowserSession(string file)
{
    private const int MaxTabs = 1024;
    private const int MaxFileBytes = 32 * 1024 * 1024;

    internal BrowserSessionSnapshot? Load()
    {
        try
        {
            using var input = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            if (input.Length > MaxFileBytes) return null;
            var saved = JsonSerializer.Deserialize<BrowserSessionSnapshot>(input);
            return saved?.Tabs is { Length: > 0 and <= MaxTabs } ? Normalize(saved) : null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            return null;
        }
    }

    internal void Save(BrowserSessionSnapshot snapshot)
    {
        if (snapshot.Tabs.Length > MaxTabs) throw new InvalidDataException("Too many tabs to save this session.");
        var saved = Normalize(snapshot);
        var directory = Path.GetDirectoryName(Path.GetFullPath(file))!;
        Directory.CreateDirectory(directory);
        var temporary = Path.Combine(directory, Guid.NewGuid().ToString("N") + ".tmp");
        var ownsTemporary = false;
        try
        {
            using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                ownsTemporary = true;
                JsonSerializer.Serialize(output, saved);
                if (output.Length > MaxFileBytes) throw new InvalidDataException("The tab session is too large.");
                output.Flush(flushToDisk: true);
            }
            File.Move(temporary, file, overwrite: true);
            ownsTemporary = false;
        }
        finally
        {
            if (ownsTemporary) File.Delete(temporary);
        }
    }

    private static BrowserSessionSnapshot Normalize(BrowserSessionSnapshot snapshot)
    {
        if (snapshot.Tabs.Length == 0) return new(new string?[] { null }, 0);
        var selected = Math.Clamp(snapshot.Selected, 0, snapshot.Tabs.Length - 1);
        var addresses = snapshot.Tabs.Select(BrowserAddress.SessionAddress).ToArray();
        return new(addresses, selected);
    }
}
