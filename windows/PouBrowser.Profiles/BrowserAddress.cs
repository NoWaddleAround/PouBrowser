using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Net;

namespace PouBrowser;

internal static class BrowserAddress
{
    internal const string DefaultSearchPrefix = "https://duckduckgo.com/?q=";
    internal const string ExternalLaunchOption = "--open-url";

    private static readonly HashSet<string> TrackingParameters = new(StringComparer.OrdinalIgnoreCase)
    {
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "utm_id",
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "twclid", "ttclid",
        "yclid", "mc_eid", "igshid", "_hsenc", "_hsmi", "mkt_tok",
    };

    private static readonly string[] SignInPathMarkers = ["oauth", "callback", "login", "signin", "authorize", "sso"];
    private static readonly HashSet<string> ProtectedQueryKeys = new(StringComparer.OrdinalIgnoreCase)
    {
        "code", "state", "token", "access_token", "id_token", "sig", "signature",
        "X-Amz-Signature", "X-Goog-Signature",
    };

    internal static string? CleanPageLink(string? input)
    {
        if (ExternalWebUrl(input) is not { } address) return null;
        var link = address.OriginalString;
        var fragment = link.IndexOf('#');
        var queryEnd = fragment < 0 ? link.Length : fragment;
        var queryStart = link.IndexOf('?');
        if (queryStart < 0 || queryStart >= queryEnd) return link;
        var path = Uri.UnescapeDataString(address.AbsolutePath);
        if (SignInPathMarkers.Any(marker => path.Contains(marker, StringComparison.OrdinalIgnoreCase))) return link;

        var parts = link[(queryStart + 1)..queryEnd].Split('&');
        var kept = new List<string>(parts.Length);
        foreach (var part in parts)
        {
            var equals = part.IndexOf('=');
            var key = Uri.UnescapeDataString(equals < 0 ? part : part[..equals]);
            if (ProtectedQueryKeys.Contains(key)) return link;
            if (!TrackingParameters.Contains(key)) kept.Add(part);
        }
        if (kept.Count == parts.Length) return link;
        return link[..queryStart] + (kept.Count == 0 ? "" : "?" + string.Join("&", kept)) + link[queryEnd..];
    }

    internal static string? PermissionOrigin(string input)
    {
        if (WebUrl(input) is not { } url) return null;

        string host;
        try { host = url.IdnHost.ToLowerInvariant(); }
        catch (UriFormatException) { return null; }
        if (host.Contains('%')) return null;
        // System.Uri also canonicalizes the DNS name "loopback" to "localhost".
        if (host == "localhost" && !NamesLocalhost(input)) return null;
        if (url.Scheme == "http" && host != "localhost" &&
            (!IPAddress.TryParse(host.Trim('[', ']'), out var address) || !IPAddress.IsLoopback(address))) return null;
        if (url.HostNameType == UriHostNameType.IPv6 && !host.StartsWith('[')) host = "[" + host + "]";
        var port = url.IsDefaultPort ? "" : ":" + url.Port.ToString(CultureInfo.InvariantCulture);
        return url.Scheme + "://" + host + port;
    }

    private static bool NamesLocalhost(string input)
    {
        var schemeEnd = input.IndexOf("://", StringComparison.Ordinal);
        if (schemeEnd < 0) return false;
        var authority = input.AsSpan(schemeEnd + 3);
        var end = authority.IndexOfAny('/', '?', '#');
        if (end >= 0) authority = authority[..end];
        var colon = authority.IndexOf(':');
        var host = colon >= 0 ? authority[..colon] : authority;
        return host.Equals("localhost", StringComparison.OrdinalIgnoreCase);
    }

    internal static Uri? WebUrl(string input)
    {
        if (!Uri.TryCreate(input, UriKind.Absolute, out var url) ||
            url.Scheme is not ("http" or "https") || url.Host.Length == 0 || url.UserInfo.Length != 0)
        {
            return null;
        }

        return url;
    }

    internal static Uri? ExternalLaunch(IReadOnlyList<string> arguments) =>
        arguments.Count == 2 && arguments[0] == ExternalLaunchOption ? ExternalWebUrl(arguments[1]) : null;

    internal static Uri? ExternalWebUrl(string? input)
    {
        if (input is null || input.Any(c => char.IsWhiteSpace(c) || char.IsControl(c) || c == '\\') ||
            !(input.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ||
              input.StartsWith("http://", StringComparison.OrdinalIgnoreCase)) ||
            WebUrl(input) is not { } address || !address.IsWellFormedOriginalString()) return null;

        var authority = input.AsSpan(input.IndexOf("://", StringComparison.Ordinal) + 3);
        var end = authority.IndexOfAny('/', '?', '#');
        if (end >= 0) authority = authority[..end];
        return authority.Contains('@') ? null : address;
    }

    internal static bool IsInsecureNavigation(string address) =>
        address.AsSpan().TrimStart().StartsWith("http:", StringComparison.OrdinalIgnoreCase) && PermissionOrigin(address) is null;

    internal static Uri UseHttpsForGet(Uri address)
    {
        if (!IsInsecureNavigation(address.OriginalString)) return address;
        const string prefix = "http://";
        var original = address.OriginalString.Trim();
        if (!original.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return address;

        // Preserve the supplied host and escaped URL rather than reserializing the Uri.
        var authority = original.AsSpan(prefix.Length);
        var end = authority.IndexOfAny('/', '?', '#');
        if (end >= 0) authority = authority[..end];
        var port = authority.LastIndexOf(':');
        if (address.IsDefaultPort && port > authority.LastIndexOf(']') && port >= 0)
            original = original.Remove(prefix.Length + port, authority.Length - port);

        return new Uri("https" + original["http".Length..], UriKind.Absolute);
    }

    internal static string? SessionAddress(string? input)
    {
        if (input is null) return null;
        // System.Uri canonicalizes the DNS name "loopback" to "localhost"; preserve a validated spelling.
        return ExternalWebUrl(input)?.OriginalString ?? WebUrl(input)?.AbsoluteUri;
    }

    internal static Uri? Destination(string input, Func<string, Uri?>? search = null)
    {
        var text = input.Trim();
        if (text.Length == 0 || text.Any(char.IsControl) || text.Contains('\\')) return null;
        if (text.Contains("://", StringComparison.Ordinal) ||
            text.StartsWith("http:", StringComparison.OrdinalIgnoreCase) ||
            text.StartsWith("https:", StringComparison.OrdinalIgnoreCase)) return WebUrl(text);

        if (!text.Any(char.IsWhiteSpace))
        {
            var hostAndPort = text.Split('/', '?', '#')[0];
            var isLocal = hostAndPort.Equals("localhost", StringComparison.OrdinalIgnoreCase) ||
                          hostAndPort.StartsWith("localhost:", StringComparison.OrdinalIgnoreCase);
            var looksLikeHost = isLocal || hostAndPort.Contains('.') || hostAndPort.StartsWith('[');
            if (looksLikeHost)
            {
                return WebUrl((isLocal ? "http://" : "https://") + text);
            }

            if (text.Contains(':')) return null;
        }

        return search is null ? SearchUrl(DefaultSearchPrefix, text) : search(text);
    }

    internal static Uri? SearchUrl(string prefix, string query) =>
        Uri.TryCreate(prefix + Uri.EscapeDataString(query), UriKind.Absolute, out var url) ? url : null;
}
