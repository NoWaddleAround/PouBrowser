using System;
using System.Buffers.Binary;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using PouBrowser;

var cases = new (string Input, string? Expected)[]
{
    ("example.com/docs", "https://example.com/docs"),
    ("http://example.com/", "http://example.com/"),
    ("localhost:8765/clicks.html", "http://localhost:8765/clicks.html"),
    ("[::1]:8765/clicks.html", "https://[::1]:8765/clicks.html"),
    (" time: berlin ", "https://duckduckgo.com/?q=time%3A%20berlin"),
    ("a & b#c", "https://duckduckgo.com/?q=a%20%26%20b%23c"),
    ("https://name:secret@example.com/", null),
    ("name@example.com", null),
    ("https://", null),
    ("file:///C:/Users/Test/file.html", null),
    ("mailto:test@example.com", null),
    ("example.com/\nnext", null),
};

foreach (var (input, expected) in cases)
{
    var actual = BrowserAddress.Destination(input)?.AbsoluteUri;
    if (actual != expected) throw new InvalidOperationException($"Unexpected destination for {input}: {actual}");
}

Console.WriteLine($"{cases.Length} address navigation cases passed.");

var httpsCases = new (string Input, string Expected, bool BlockWebsiteNavigation)[]
{
    ("http://example.test/a?x=a%2Bb#part", "https://example.test/a?x=a%2Bb#part", true),
    ("http://example.test:80/", "https://example.test/", true),
    ("http://example.test/a%7E?x=%7e#%41", "https://example.test/a%7E?x=%7e#%41", true),
    ("http://[2001:db8::1]:80/", "https://[2001:db8::1]/", true),
    ("http://example.test:8080/a", "https://example.test:8080/a", true),
    ("https://example.test/", "https://example.test/", false),
    ("http://localhost:8765/", "http://localhost:8765/", false),
    ("http://127.0.0.1:8765/", "http://127.0.0.1:8765/", false),
    ("http://[::1]:8765/", "http://[::1]:8765/", false),
    ("http://loopback/", "https://loopback/", true),
    ("http://localhost.example/", "https://localhost.example/", true),
};

foreach (var (input, expected, block) in httpsCases)
{
    var address = BrowserAddress.WebUrl(input)!;
    Check(BrowserAddress.UseHttpsForGet(address).OriginalString == expected, $"Unexpected HTTPS destination for {input}");
    Check(BrowserAddress.IsInsecureNavigation(input) == block, $"Unexpected navigation policy for {input}");
}

Check(BrowserAddress.IsInsecureNavigation("http://name:secret@localhost/"),
    "Credentials must not qualify an HTTP request for the loopback exception");
Console.WriteLine($"{httpsCases.Length} HTTPS-mode address cases passed.");

var httpsPreferences = Directory.CreateTempSubdirectory("poubrowser-https-tests-");
try
{
    var workPath = Path.Combine(httpsPreferences.FullName, "work.enabled");
    var personalPath = Path.Combine(httpsPreferences.FullName, "personal.enabled");
    var work = BrowserHttpsMode.Load(workPath);
    Check(!work.Enabled, "New profiles preserve HTTP compatibility by default");
    work.SetEnabled(true);
    Check(BrowserHttpsMode.Load(workPath).Enabled, "HTTPS mode is restored for the same profile");
    Check(!BrowserHttpsMode.Load(personalPath).Enabled, "HTTPS mode stays isolated by profile");

    var privateWindow = work.ForPrivateWindow();
    Check(privateWindow.Enabled, "Private windows inherit the profile's HTTPS mode");
    privateWindow.SetEnabled(false);
    Check(!privateWindow.Enabled && work.Enabled && BrowserHttpsMode.Load(workPath).Enabled,
        "Changing a private window does not change the regular preference");

    work.SetEnabled(false);
    Check(!BrowserHttpsMode.Load(workPath).Enabled, "Turning HTTPS mode off persists");
}
finally
{
    httpsPreferences.Delete(recursive: true);
}

var permissionOrigins = new (string Input, string? Expected)[]
{
    ("https://Example.test:443/path?token=fixture#marker", "https://example.test"),
    ("https://example.test:8443/path", "https://example.test:8443"),
    ("https://Bücher.example/path", "https://xn--bcher-kva.example"),
    ("http://localhost:8765/permissions.html", "http://localhost:8765"),
    ("https://LOCALHOST:443/permissions.html", "https://localhost"),
    ("http://127.0.0.1:8765/permissions.html", "http://127.0.0.1:8765"),
    ("http://[::1]:8765/permissions.html", "http://[::1]:8765"),
    ("http://example.test/", null),
    ("http://loopback/", null),
    ("https://loopback:8443/", null),
    ("https://name:secret@example.test/", null),
    ("about:blank", null),
};

foreach (var (input, expected) in permissionOrigins)
{
    var actual = BrowserAddress.PermissionOrigin(input);
    if (actual != expected) throw new InvalidOperationException($"Unexpected permission origin for {input}: {actual}");
}

Console.WriteLine($"{permissionOrigins.Length} permission origin cases passed.");

Check(BrowserAddress.CleanPageLink("https://loopback:8443/path?%55tm_source=fixture&x=a%2bb&x=a+b&flag&FBCLID=fixture#part") ==
    "https://loopback:8443/path?x=a%2bb&x=a+b&flag#part",
    "Remove tracking keys while preserving raw URL spelling and unrelated parameters");
Check(BrowserAddress.CleanPageLink("https://example.test/?utm_source=fixture#part") == "https://example.test/#part",
    "Remove the query separator when no parameters remain");
foreach (var unchanged in new[]
{
    "https://example.test/?next=%3Futm_source%3Dfixture#utm_source=fixture",
    "https://example.test/auth/%63allback?state=fixture&utm_source=fixture",
    "https://example.test/download?X-Amz-Signature=fixture&utm_id=fixture",
    "https://example.test/download?token=fixture&fbclid=fixture",
})
    Check(BrowserAddress.CleanPageLink(unchanged) == unchanged, "Keep protected or already clean addresses intact");
Check(BrowserAddress.CleanPageLink("https://name:password@example.test/?utm_source=fixture") is null &&
    BrowserAddress.CleanPageLink("about:blank") is null, "Reject credentials and non-web URLs");

const string externalTarget = "https://example.test/guide?language=de&mode=read#chapter";
Check(BrowserAddress.ExternalWebUrl(externalTarget)?.AbsoluteUri == externalTarget,
    "Protocol activation preserves a web link's query and fragment");
Check(BrowserAddress.ExternalWebUrl("http://127.0.0.1:8765/clicks.html")?.Scheme == "http",
    "External HTTP links are accepted");
Check(BrowserAddress.ExternalWebUrl("https://example.test/with%20space?q=person%40example.test")?.AbsoluteUri ==
    "https://example.test/with%20space?q=person%40example.test",
    "Escaped separators and encoded query values are accepted");
var rejectedExternalLinks = new[]
{
    "https://name:password@example.test/", "https://@example.test/", "https://example.test/with space",
    "https://example.test\\path", "https://example.test/\nnext", "file:///C:/Users/Test/index.html",
    "javascript:alert(1)", "example.test", "terms to search",
};
foreach (var rejected in rejectedExternalLinks)
    Check(BrowserAddress.ExternalWebUrl(rejected) is null, "External activation requires an explicit, valid web URL");
Check(BrowserAddress.ExternalLaunch(new[] { "--open-url", externalTarget })?.AbsoluteUri == externalTarget,
    "An explicit command-line activation opens the address");
const string externalHost = "https://loopback:8443/path?q=1#section";
Check(BrowserAddress.SessionAddress(BrowserAddress.ExternalWebUrl(externalHost)?.OriginalString) == externalHost,
    "An explicit link to loopback must preserve the literal hostname for navigation");
Check(BrowserAddress.ExternalLaunch(new[] { externalTarget }) is null &&
    BrowserAddress.ExternalLaunch(new[] { "--open-url" }) is null &&
    BrowserAddress.ExternalLaunch(new[] { "--open-url", externalTarget, "--extra" }) is null,
    "Command-line activation ignores missing, extra, or unmarked arguments");

using (var relay = new MemoryStream())
{
    await new BrowserLaunchMessage(BrowserAddress.ExternalWebUrl(externalHost)).WriteAsync(relay, CancellationToken.None);
    relay.Position = 0;
    Check((await BrowserLaunchMessage.ReadAsync(relay, CancellationToken.None))?.Address?.OriginalString == externalHost,
        "A forwarded URL preserves the literal hostname, query and fragment");
    relay.SetLength(0);
    await new BrowserLaunchMessage(null).WriteAsync(relay, CancellationToken.None);
    relay.Position = 0;
    Check(await BrowserLaunchMessage.ReadAsync(relay, CancellationToken.None) is { Address: null },
        "An empty activation requests foreground without navigation");
}
foreach (var payload in new[] { Encoding.UTF8.GetBytes("https://name:password@example.test/"), new byte[] { 0xff } })
{
    var frame = new byte[sizeof(int) + payload.Length];
    BinaryPrimitives.WriteInt32LittleEndian(frame, payload.Length);
    payload.CopyTo(frame, sizeof(int));
    using var relay = new MemoryStream(frame);
    Check(await BrowserLaunchMessage.ReadAsync(relay, CancellationToken.None) is null,
        "A relay message must contain a valid UTF-8 web URL");
}
var oversized = new byte[sizeof(int)];
BinaryPrimitives.WriteInt32LittleEndian(oversized, int.MaxValue);
using (var relay = new MemoryStream(oversized))
    Check(await BrowserLaunchMessage.ReadAsync(relay, CancellationToken.None) is null,
        "An oversized relay frame is rejected before reading its body");

var directory = Directory.CreateTempSubdirectory("poubrowser-search-");
try
{
    var file = Path.Combine(directory.FullName, "work.txt");
    var work = new BrowserSearchSettings(file);
    var personal = new BrowserSearchSettings(Path.Combine(directory.FullName, "personal.txt"));
    const string input = "good & süß?#next";
    const string encoded = "good%20%26%20s%C3%BC%C3%9F%3F%23next";
    var providers = new (string Id, string Prefix)[]
    {
        ("duckduckgo", "https://duckduckgo.com/?q="),
        ("google", "https://www.google.com/search?q="),
        ("brave", "https://search.brave.com/search?q="),
        ("startpage", "https://www.startpage.com/sp/search?query="),
        ("ecosia", "https://www.ecosia.org/search?q="),
        ("bing", "https://www.bing.com/search?q="),
    };
    Check(work.Read().Id == "duckduckgo", "A fresh profile defaults to DuckDuckGo");
    foreach (var (id, prefix) in providers)
    {
        work.Select(id);
        var reopened = new BrowserSearchSettings(file);
        Check(reopened.Read().Id == id &&
            BrowserAddress.Destination(input, reopened.Search)?.AbsoluteUri == prefix + encoded,
            $"Saving and reopening selects the fixed HTTPS search endpoint for {id}");
    }

    Check(BrowserAddress.Destination("example.test/guide?q=literal",
        _ => throw new InvalidOperationException("A direct address must not call the search provider"))?.AbsoluteUri ==
        "https://example.test/guide?q=literal", "A website address bypasses the selected search provider");
    Check(BrowserAddress.Destination("https://name:password@example.test/", work.Search) is null,
        "Address validation remains independent of the selected provider");
    Check(personal.Read().Id == "duckduckgo", "Changing Work leaves Personal at its own default");

    try
    {
        work.Select("https://untrusted.test/?q=");
        throw new InvalidOperationException("An arbitrary search endpoint must be rejected");
    }
    catch (ArgumentException)
    {
        Check(work.Read().Id == "bing", "An unsupported choice preserves the previous selection");
    }
    File.WriteAllText(file, "unknown");
    Check(work.Read().Id == "duckduckgo", "Unknown saved providers fall back to the default");
    Check(!Directory.EnumerateFiles(directory.FullName, "*.tmp").Any(), "Saving leaves no staging files");

    File.WriteAllText(file, "brave");
    var wiki = new BrowserSearchDraft(Guid.NewGuid(), "Example Wiki", "Wiki", "https://example.test/search?lang=de&q=%s");
    work.SaveCustom(wiki, original: null);
    work = new BrowserSearchSettings(file);
    Check(work.Read().Id == "brave", "Adding a custom engine migrates the old selection");
    Check(work.Destination("@WIKI " + input)?.AbsoluteUri == "https://example.test/search?lang=de&q=" + encoded,
        "A shortcut is case insensitive and escapes only the query");
    Check(work.Destination(@"@wiki C:\docs")?.AbsoluteUri ==
        "https://example.test/search?lang=de&q=C%3A%5Cdocs", "A recognized shortcut treats Windows paths as search text");
    Check(work.Destination(input)?.Host == "search.brave.com" &&
        personal.Destination("@wiki text")?.Host == "duckduckgo.com", "Shortcuts are one-off and profile local");
    work.Select(wiki.Id.ToString("D"));
    Check(work.Destination(input)?.Host == "example.test", "A custom engine can become the default");

    var current = work.Entries().Single(engine => engine.Id == wiki.Id.ToString("D")).Custom!;
    var edited = current with { Template = "https://example.test/lookup/%s" };
    work.SaveCustom(edited, current);
    Check(work.Destination("@wiki a/b")?.AbsoluteUri == "https://example.test/lookup/a%2Fb" &&
        work.Destination("@wiki ..") is null, "A path search escapes separators and blocks dot segments");
    try
    {
        work.SaveCustom(current with { Name = "Stale edit" }, current);
        throw new Exception("Stale edits must not replace a saved search engine");
    }
    catch (InvalidOperationException)
    {
        Check(work.Read().Custom == edited, "A stale edit preserves the newer template");
    }

    var invalid = new[]
    {
        "http://example.test/?q=%s", "https://%s.example.test/", "https://user@example.test/?q=%s",
        "https://example.test/?%s=x", "https://example.test/#q=%s", "https://example.test/?q=%s&other=%s",
        "https://example.test/%2e%2e/%s", "https://example.test/?x=%zz&q=%s",
    };
    foreach (var template in invalid)
        Check(BrowserSearchEngine.FromCustom(wiki with { Template = template }) is null,
            $"Reject an unsafe or ambiguous search template {template}");
    var literalMarker = BrowserSearchEngine.FromCustom(wiki with
    {
        Template = "https://example.test/search?fixed=poubrowser-search-placeholder&q=%s"
    });
    Check(literalMarker?.Search("example")?.AbsoluteUri ==
        "https://example.test/search?fixed=poubrowser-search-placeholder&q=example",
        "A literal marker in a template remains distinct from the user placeholder");

    try
    {
        work.SaveCustom(wiki with { Id = Guid.NewGuid(), Name = "Another Wiki" }, original: null);
        throw new InvalidOperationException("Duplicate shortcuts must be rejected");
    }
    catch (ArgumentException) { }
    work.RemoveCustom(edited);
    Check(new BrowserSearchSettings(file).Read().Id == "duckduckgo" &&
        work.Entries().All(engine => engine.Custom is null), "Removing the selected custom engine restores DuckDuckGo");
    var forum = new BrowserSearchDraft(Guid.NewGuid(), "Example Forum", "forum", "https://forum.test/?s=%s");
    Task.WhenAll(Task.Run(() => work.SaveCustom(wiki, original: null)),
        Task.Run(() => new BrowserSearchSettings(file).SaveCustom(forum, original: null))).GetAwaiter().GetResult();
    Check(work.Entries().Count(engine => engine.Custom is not null) == 2,
        "Two windows can add different search engines without losing either");
}
finally
{
    directory.Delete(recursive: true);
}

Console.WriteLine("Search provider checks passed.");

static void Check(bool condition, string description)
{
    if (!condition) throw new InvalidOperationException(description);
}
