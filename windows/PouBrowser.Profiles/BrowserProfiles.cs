using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace PouBrowser;

internal sealed record BrowserProfile(Guid Id, string Name)
{
    internal static readonly BrowserProfile Default = new(Guid.Empty, "Default");

    internal string? WebViewProfileName(bool isPrivate) => Id == Guid.Empty
        ? (isPrivate ? "PouBrowserPrivate" : null)
        : (isPrivate ? "Private-" : "Profile-") + Id.ToString("N");
}

internal sealed class BrowserProfiles(string directory)
{
    private static readonly UTF8Encoding Utf8 = new(false, true);
    private static readonly object WriteGate = new();

    internal IReadOnlyList<BrowserProfile> List()
    {
        var profiles = new List<BrowserProfile> { BrowserProfile.Default };
        var knownIds = new HashSet<Guid> { Guid.Empty };
        if (!Directory.Exists(directory)) return profiles;

        foreach (var file in Directory.EnumerateFiles(directory, "*.profile"))
        {
            if (!Guid.TryParseExact(Path.GetFileNameWithoutExtension(file), "N", out var key))
                continue;

            try
            {
                if ((File.GetAttributes(file) & FileAttributes.ReparsePoint) != 0) continue;
                using var input = File.OpenRead(file);
                var length = input.Length;
                if (length is < 17 or > 208) continue;
                var data = new byte[(int)length];
                input.ReadExactly(data);
                var name = ValidName(Utf8.GetString(data.AsSpan(16)));
                var id = new Guid(data.AsSpan(0, 16));
                if (key == KeyFor(name) && knownIds.Add(id)) profiles.Add(new BrowserProfile(id, name));
            }
            catch (Exception error) when (error is IOException or ArgumentException or UnauthorizedAccessException)
            {
                // Skip an unreadable or malformed record without changing other profiles.
            }
        }

        return profiles.OrderBy(profile => profile.Id != Guid.Empty)
            .ThenBy(profile => profile.Name, StringComparer.CurrentCultureIgnoreCase).ToArray();
    }

    internal BrowserProfile Create(string input)
    {
        var name = ValidName(input);
        lock (WriteGate) return Publish(name);
    }

    private BrowserProfile Publish(string name)
    {
        // A missing catalog record must not reconnect a newly created profile to old website data.
        var id = Guid.NewGuid();
        Directory.CreateDirectory(directory);
        var destination = Path.Combine(directory, KeyFor(name).ToString("N") + ".profile");
        if (File.Exists(destination)) throw new InvalidOperationException("That profile name is already in use.");

        var temporary = Path.Combine(directory, Guid.NewGuid().ToString("N") + ".tmp");
        var ownsTemporary = false;
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                ownsTemporary = true;
                stream.Write(id.ToByteArray());
                stream.Write(Utf8.GetBytes(name));
            }
            File.Move(temporary, destination);
            ownsTemporary = false;
        }
        catch (IOException) when (File.Exists(destination))
        {
            throw new InvalidOperationException("That profile name is already in use.");
        }
        finally
        {
            if (ownsTemporary) File.Delete(temporary);
        }

        return new BrowserProfile(id, name);
    }

    private static Guid KeyFor(string name) => new(SHA256.HashData(Utf8.GetBytes(name.ToUpperInvariant())).AsSpan(0, 16));

    private static string ValidName(string input)
    {
        var name = input.Trim().Normalize();
        if (name.Length is < 1 or > 64 || name.Equals("Default", StringComparison.OrdinalIgnoreCase) ||
            name.Any(character => char.IsControl(character) || char.GetUnicodeCategory(character) == UnicodeCategory.Format))
        {
            throw new ArgumentException("Enter a profile name with 1 to 64 characters. Default is reserved.");
        }

        return name;
    }
}
