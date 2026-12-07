using System.Globalization;
using System.Text.RegularExpressions;

namespace PouBrowser;

/// <summary>The address bar and navigation rules of the Android app (<c>BrowserPolicy.kt</c>), on <see cref="Uri"/>.</summary>
static class BrowserPolicy
{
    public sealed record SearchEngine(string Name, string Prefix);

    /// <summary>The first is the default. The typed text goes at the end of <c>Prefix</c>.</summary>
    public static readonly SearchEngine[] SearchEngines =
    [
        new("DuckDuckGo", "https://duckduckgo.com/?q="),
        new("Google", "https://www.google.com/search?q="),
        new("Brave Search", "https://search.brave.com/search?q="),
        new("Startpage", "https://www.startpage.com/sp/search?query="),
        new("Ecosia", "https://www.ecosia.org/search?q="),
        new("Bing", "https://www.bing.com/search?q="),
    ];

    static readonly Regex webScheme = new("^https?://", RegexOptions.IgnoreCase);
    static readonly Regex otherScheme = new("^[a-z][a-z0-9+.-]*:", RegexOptions.IgnoreCase);
    static readonly HashSet<string> trackingParams =
    [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid",
        "twclid", "ttclid", "yclid", "mc_eid", "igshid", "_hsenc", "_hsmi", "mkt_tok",
    ];

    public static string L(string de, string en) => CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "de" ? de : en;

    public static Uri? WebUrl(string? raw)
    {
        if (raw == null || !webScheme.IsMatch(raw) || raw.Any(c => c == '\\' || char.IsControl(c))) return null;
        if (!Uri.TryCreate(raw, UriKind.Absolute, out var url) || url.UserInfo.Length > 0 || url.IdnHost.Length == 0) return null;
        // International names as punycode, as OkHttp and the address the filter lists see.
        return url.HostNameType == UriHostNameType.Dns && url.Host != url.IdnHost ? new UriBuilder(url) { Host = url.IdnHost }.Uri : url;
    }

    /// <summary>Lower-case host without brackets, IDN as punycode.</summary>
    public static string Host(Uri url) => url.IdnHost.ToLowerInvariant();

    static IEnumerable<(string name, string value)> Query(Uri url)
    {
        if (url.Query.Length <= 1) yield break;
        foreach (var part in url.Query[1..].Split('&'))
        {
            var cut = part.IndexOf('=');
            yield return (Decode(cut < 0 ? part : part[..cut]), cut < 0 ? "" : Decode(part[(cut + 1)..]));
        }
    }

    static string Decode(string text) => Uri.UnescapeDataString(text.Replace('+', ' '));

    public static string? QueryParameter(Uri url, string name) => Query(url).Where(p => p.name == name).Select(p => p.value).FirstOrDefault();

    /// <summary>
    /// Bounce links that only pass the visitor on, as Brave's debouncing skips them: host test, path test and the
    /// parameter that holds the real address.
    /// </summary>
    sealed record Bounce(Func<string, bool> Host, Func<string, bool> Path, string[] Parameters);
    static readonly Regex google = new(@"^(www\.)?google\.[a-z.]+$");
    static readonly Bounce[] bounces =
    [
        new(h => google.IsMatch(h), p => p == "/url", ["q", "url"]),
        new(h => h is "l.facebook.com" or "lm.facebook.com", p => p == "/l.php", ["u"]),
        new(h => h == "l.instagram.com", _ => true, ["u"]),
        new(h => h == "out.reddit.com", _ => true, ["url"]),
        new(h => h is "youtube.com" or "www.youtube.com" or "m.youtube.com", p => p == "/redirect", ["q"]),
        new(h => h.EndsWith(".safelinks.protection.outlook.com", StringComparison.Ordinal), _ => true, ["url"]),
        new(h => h == "steamcommunity.com", p => p.StartsWith("/linkfilter", StringComparison.Ordinal), ["url", "u"]),
        new(h => h is "vk.com" or "m.vk.com", p => p == "/away.php", ["to"]),
        new(h => h == "slack-redir.net", p => p == "/link", ["url"]),
    ];

    /// <summary>The address a bounce link passes on to, or null when <paramref name="url"/> is none.</summary>
    public static Uri? Unbounced(Uri url)
    {
        var host = Host(url);
        var path = url.AbsolutePath.ToLowerInvariant();
        var bounce = bounces.FirstOrDefault(b => b.Host(host) && b.Path(path));
        return bounce?.Parameters.Select(name => WebUrl(QueryParameter(url, name)?.Trim())).FirstOrDefault(u => u != null);
    }

    /// <summary>Strips known ad and campaign click-ID parameters while leaving login/OAuth callbacks untouched.</summary>
    public static Uri CleanUrl(Uri url)
    {
        if (url.Query.Length <= 1) return url;
        if (Unbounced(url) is { } target) return CleanUrl(target);
        var path = url.AbsolutePath.ToLowerInvariant();
        if (new[] { "oauth", "callback", "login", "signin", "authorize", "sso" }.Any(path.Contains)) return url;
        var parts = url.Query[1..].Split('&');
        var kept = parts.Where(p => !trackingParams.Contains(Decode(p.Split('=')[0]).ToLowerInvariant())).ToArray();
        if (kept.Length == parts.Length) return url;
        return new UriBuilder(url) { Query = string.Join('&', kept) }.Uri;
    }

    public static Uri SearchUrl(string query, SearchEngine? engine = null) =>
        new((engine ?? SearchEngines[0]).Prefix + Uri.EscapeDataString(query));

    public static Uri? Destination(string raw, SearchEngine? engine = null)
    {
        var input = raw.Trim();
        if (input.Length == 0) return null;
        if (webScheme.IsMatch(input)) return WebUrl(input) is { } web ? CleanUrl(web) : null;
        if (input.Contains("://")) return null;
        var authority = new string(input.TakeWhile(c => !"/?#".Contains(c)).ToArray());
        var looksLikeHost = authority.Contains('.') || authority.StartsWith('[') ||
            authority.Split(':')[0].Equals("localhost", StringComparison.OrdinalIgnoreCase);
        if (looksLikeHost && !input.Any(char.IsWhiteSpace))
        {
            // Servers on this device or the home network rarely speak HTTPS, as in Chrome's address bar.
            var scheme = WebUrl("http://" + input) is { } plain && IsLocal(Host(plain)) ? "http" : "https";
            return WebUrl(scheme + "://" + input) is { } typed ? CleanUrl(typed) : null;
        }
        if (otherScheme.IsMatch(input) && !input.Any(char.IsWhiteSpace)) return null;
        return SearchUrl(input, engine);
    }

    /// <summary>
    /// Whether a navigation goes where the user clicked. A link must match up to the fragment. A form
    /// adds its fields as the query, so there only the page counts.
    /// </summary>
    public static bool SameTarget(Uri tapped, Uri to, bool form)
    {
        var parts = form ? UriComponents.SchemeAndServer | UriComponents.Path : UriComponents.HttpRequestUrl;
        return tapped.GetComponents(parts, UriFormat.UriEscaped) == to.GetComponents(parts, UriFormat.UriEscaped);
    }

    /// <summary>
    /// The https address to try first for an http page, as in Chrome's HTTPS-First mode; null for the home
    /// network, single names ("router") and plain IP addresses, which rarely have certificates.
    /// </summary>
    public static Uri? HttpsFirst(Uri url)
    {
        var host = Host(url);
        if (IsRiftAtlasBridge(url) || url.Scheme != "http" || url.Port != 80 || IsLocal(host) || !host.Contains('.') ||
            host.All(c => char.IsDigit(c) || c == '.') || host.Contains(':')) return null;
        return new UriBuilder(url) { Scheme = "https", Port = -1 }.Uri;
    }

    public static bool IsRiftAtlasBridge(Uri url) => url.Scheme == "http" && url.Host == "127.0.0.1" && url.Port == 8765;

    public static bool IsOAuthHost(string host) =>
        host is "accounts.google.com" or "discord.com" or "id.twitch.tv" or "metafy.gg" or "clerk.riftatlas.com" or "auth.riftatlas.com";

    public static bool IsOAuthCallback(Uri url)
    {
        var path = url.AbsolutePath.ToLowerInvariant();
        return new[] { "/api/auth/", "oauth", "callback", "login", "signin", "sign-in", "authorize", "sso" }.Any(path.Contains);
    }

    public static bool IsUnfilteredSite(Uri url) =>
        Site(url) is "riftatlas.com" or "riftatlas-workers.com" || IsOAuthHost(Host(url));

    public static string Site(Uri url) => PublicSuffix.Registrable(Host(url)) ?? Host(url).TrimEnd('.');

    /// <summary>This device or the local network: loopback, private IPv4 ranges, link-local, localhost, .local.</summary>
    public static bool IsLocal(string host)
    {
        var name = host.ToLowerInvariant().TrimEnd('.').Trim('[', ']');
        if (name == "localhost" || name.EndsWith(".localhost", StringComparison.Ordinal) || name.EndsWith(".local", StringComparison.Ordinal)) return true;
        if (name == "::1" || name.StartsWith("fe80:", StringComparison.Ordinal) || name.StartsWith("fc", StringComparison.Ordinal) || name.StartsWith("fd", StringComparison.Ordinal)) return name.Contains(':');
        var parts = name.Split('.');
        if (parts.Length != 4 || !parts.All(p => int.TryParse(p, out _))) return false;
        int a = int.Parse(parts[0]), b = int.Parse(parts[1]);
        return a == 127 || a == 10 || a == 192 && b == 168 || a == 172 && b is >= 16 and <= 31 || a == 169 && b == 254;
    }

    public static bool AllowsNavigation(Uri? from, Uri to, bool userGesture, bool serverRedirect, bool trustedChain) =>
        from == null || Site(from) == Site(to) || userGesture || (serverRedirect && trustedChain) ||
        IsOAuthHost(Host(to)) || (from != null && IsOAuthHost(Host(from)) && IsOAuthCallback(to));
}
