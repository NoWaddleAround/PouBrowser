using System.Globalization;
using System.Net;

namespace PouBrowser;

/// <summary>
/// Registrable domains ("bbc.co.uk") from the Public Suffix List, the list OkHttp uses on Android for
/// <c>topPrivateDomain()</c>. The list ships with the app in Resources.
/// </summary>
static class PublicSuffix
{
    static readonly Lazy<(HashSet<string> exact, HashSet<string> wild, HashSet<string> except)> rules = new(Load);

    static (HashSet<string>, HashSet<string>, HashSet<string>) Load()
    {
        var exact = new HashSet<string>();
        var wild = new HashSet<string>();
        var except = new HashSet<string>();
        var idn = new IdnMapping();
        var path = Path.Combine(AppContext.BaseDirectory, "Resources", "public_suffix_list.dat");
        foreach (var raw in File.ReadLines(path))
        {
            var line = raw.Trim();
            if (line.Length == 0 || line.StartsWith("//", StringComparison.Ordinal)) continue;
            var set = exact;
            if (line.StartsWith('!')) { set = except; line = line[1..]; }
            else if (line.StartsWith("*.", StringComparison.Ordinal)) { set = wild; line = line[2..]; }
            try { set.Add(idn.GetAscii(line).ToLowerInvariant()); } catch (ArgumentException) { }
        }
        return (exact, wild, except);
    }

    /// <summary>The registrable domain of <paramref name="host"/>, or null for IP addresses and public suffixes themselves.</summary>
    public static string? Registrable(string host)
    {
        if (known.TryGetValue(host, out var site)) return site;
        if (known.Count >= 4096) known.Clear();   // ponytail: drops the whole cache instead of the oldest entries
        return known[host] = Lookup(host);
    }

    /// <summary>Asked for every request the ad blocker sees, so the answers are kept.</summary>
    static readonly System.Collections.Concurrent.ConcurrentDictionary<string, string?> known = new();

    static string? Lookup(string host)
    {
        host = host.TrimEnd('.').ToLowerInvariant();
        if (host.Length == 0 || IPAddress.TryParse(host.Trim('[', ']'), out _)) return null;
        var (exact, wild, except) = rules.Value;
        var labels = host.Split('.');
        var n = labels.Length;
        var suffix = 1;   // the default rule "*"
        for (var i = 0; i < n; i++)
        {
            var candidate = string.Join('.', labels, i, n - i);
            if (except.Contains(candidate)) { suffix = n - i - 1; break; }
            if (exact.Contains(candidate) || (i + 1 < n && wild.Contains(string.Join('.', labels, i + 1, n - i - 1)))) { suffix = n - i; break; }
        }
        return n > suffix ? string.Join('.', labels, n - suffix - 1, suffix + 1) : null;
    }
}
