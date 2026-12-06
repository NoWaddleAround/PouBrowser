using System.Text;
using System.Text.Json;
using Microsoft.Web.WebView2.Core;
using static PouBrowser.BrowserPolicy;

namespace PouBrowser;

/// <summary>
/// The ad blocker: downloads the filter lists of the iOS and Android apps, keeps them as a <see cref="FilterEngine"/>,
/// drops matching requests and builds the scripts that hide ad areas and defuse ad scripts inside pages.
/// A port of Android's <c>TrackerBlocker.kt</c>.
/// </summary>
sealed class Blocker
{
    sealed record FilterList(string Name, int Days, params string[] Addresses);

    // The lists of the iOS and Android apps, in AdGuard's Windows editions; the mobile ads list is left out.
    static readonly FilterList[] lists =
    [
        new("adguard-base", 3, "https://filters.adtidy.org/windows/filters/2.txt"),
        new("adguard-popups", 3, "https://filters.adtidy.org/windows/filters/19.txt"),
        // Mostly hiding rules and click-away scriptlets: they reach pages through the same page scripts.
        new("adguard-cookies", 3, "https://filters.adtidy.org/windows/filters/18.txt"),
        new("easyprivacy", 3, "https://easylist.to/easylist/easyprivacy.txt"),
        // "Quick fixes" changes several times a day, hence the daily refresh.
        new("ublock", 1,
            "https://ublockorigin.github.io/uAssets/filters/filters.min.txt",
            "https://ublockorigin.github.io/uAssets/filters/badware.min.txt",
            "https://ublockorigin.github.io/uAssets/filters/privacy.min.txt",
            "https://ublockorigin.github.io/uAssets/filters/quick-fixes.min.txt",
            "https://ublockorigin.github.io/uAssets/filters/unbreak.min.txt"),
    ];

    const string seed = """
        ||adnxs.com^
        ||adsystem.com^
        ||advertising.com^
        ||amazon-adsystem.com^
        ||analytics.google.com^
        ||app-measurement.com^
        ||criteo.com^
        ||doubleclick.net^
        ||googleadservices.com^
        ||googlesyndication.com^
        ||googletagmanager.com^
        ||moatads.com^
        ||outbrain.com^
        ||pubmatic.com^
        ||scorecardresearch.com^
        ||taboola.com^
        """;

    const long maxBytes = 16L * 1024 * 1024;

    readonly string folder;
    readonly HttpClient client = new(new HttpClientHandler { AllowAutoRedirect = true }) { Timeout = TimeSpan.FromSeconds(40) };
    int busy;

    FilterEngine engine = FilterEngine.Parse(seed.Split('\n'));
    /// <summary>Done once the lists saved by the last run are read, so the first page after a start is filtered too.</summary>
    public Task Ready { get; }
    /// <summary>Goes up with every new set of rules: tabs use it to notice that their page scripts are out of date.</summary>
    public int Version { get; private set; }
    public string Status { get; private set; } = L("Werbeblocker startet …", "Ad blocker starting …");
    public event Action? Changed;

    public Blocker(string folder)
    {
        this.folder = folder;
        Ready = Task.Run(() =>
        {
            try
            {
                if (Build() is { } built) Activate(built);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                Status = L("Gespeicherte Filterlisten nicht lesbar", "Could not read cached filter lists");
            }
        });
    }

    static string Resource(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Resources", name));

    /// <summary>AdGuard's scriptlets as function source, under every name the lists use.</summary>
    readonly Lazy<Dictionary<string, string>> scriptlets = new(() =>
    {
        var byName = new Dictionary<string, string>();
        try
        {
            using var json = JsonDocument.Parse(Resource("scriptlets.corelibs.json"));
            foreach (var entry in json.RootElement.GetProperty("scriptlets").EnumerateArray())
                foreach (var name in entry.GetProperty("names").EnumerateArray())
                    byName[name.GetString()!] = entry.GetProperty("scriptlet").GetString()!;
        }
        catch (Exception e) when (e is IOException or JsonException or KeyNotFoundException) { }
        return byName;
    });
    readonly Lazy<string> extendedCss = new(() => Resource("extended-css.min.js"));

    /// <summary>Dark Reader (MIT licence), kept inside a function so pages get no <c>DarkReader</c> object of their own to find.</summary>
    public readonly Lazy<string> DarkScript = new(() =>
        "(() => {\nconst exports = {}, module = {};\n" + Resource("darkreader.js") +
        "\ntry { exports.setFetchMethod(window.fetch); exports.enable({ brightness: 100, contrast: 95, sepia: 0 }); } catch (error) {}\n})();");

    /// <summary>
    /// Whether to drop a request of <paramref name="page"/>. Rules speak about the document a request comes from:
    /// inside an embedded frame (a video player) that is the frame, which the Referer header names.
    /// </summary>
    public bool Blocks(Uri url, Uri page, string? referer, CoreWebView2WebResourceContext context,
        bool cachePage = true)
    {
        var exemptions = cachePage ? Exemptions(page) : engine.Exemptions(page.AbsoluteUri, Host(page));
        if ((exemptions & FilterEngine.EXEMPT_ALL) != 0) return false;
        var from = WebUrl(referer) is { } r ? Host(r) : Host(page);
        return engine.Blocks(url.AbsoluteUri, Host(url).TrimEnd('.'), from, TypeOf(context));
    }

    /// <summary>Whether a list bans the page a tab is being sent to (malware and ad landing pages).</summary>
    public bool BlocksPage(Uri to, Uri? from) =>
        (from == null || (Exemptions(from) & FilterEngine.EXEMPT_ALL) == 0) &&
        engine.BlocksPage(to.AbsoluteUri, Host(to), from == null ? null : Host(from));

    /// <summary>WebView2 says what a request is for, unlike Android's WebView.</summary>
    static int TypeOf(CoreWebView2WebResourceContext context) => context switch
    {
        CoreWebView2WebResourceContext.Script => FilterEngine.SCRIPT,
        CoreWebView2WebResourceContext.Image => FilterEngine.IMAGE,
        CoreWebView2WebResourceContext.Stylesheet => FilterEngine.CSS,
        CoreWebView2WebResourceContext.XmlHttpRequest or CoreWebView2WebResourceContext.Fetch or
            CoreWebView2WebResourceContext.EventSource or CoreWebView2WebResourceContext.TextTrack => FilterEngine.XHR,
        CoreWebView2WebResourceContext.Document => FilterEngine.FRAME,
        CoreWebView2WebResourceContext.Media => FilterEngine.MEDIA,
        CoreWebView2WebResourceContext.Font => FilterEngine.FONT,
        _ => FilterEngine.OTHER,
    };

    /// <summary>
    /// The scripts a page gets before its own run. <c>Generic</c> is the hide-everywhere sheet for every frame
    /// (null where the page's exceptions rule it out); <c>Page</c> the page's own rules, which only run on its host.
    /// </summary>
    public sealed record ScriptPlan(bool Generic, string? Page);

    (string key, ScriptPlan plan) lastPlan = ("", new(false, null));

    public ScriptPlan Plan(Uri page)
    {
        var host = Host(page);
        var exempt = Exemptions(page);
        var key = host + "|" + exempt + "|" + Version;
        if (lastPlan.key == key) return lastPlan.plan;
        ScriptPlan plan;
        if ((exempt & (FilterEngine.EXEMPT_ALL | FilterEngine.EXEMPT_COSMETIC)) != 0) plan = new(false, null);
        else
        {
            var own = FrameScript(host);
            if ((exempt & FilterEngine.EXEMPT_GENERIC) != 0) plan = new(false, own);
            else if (engine.GenericCssFor(host) is { } custom) plan = new(false, StyleScript(custom) + "\n" + own);
            else plan = new(true, own);
        }
        lastPlan = (key, plan);
        return plan;
    }

    /// <summary>Scriptlets and styles for documents on <paramref name="host"/>, or null when no rule names it.</summary>
    public string? FrameScript(string host)
    {
        var rules = engine.Page(host);
        if (rules.IsEmpty) return null;
        var parts = new List<string>();
        // Scriptlets first: they have to be in place before the page's own scripts run.
        foreach (var scriptlet in rules.Scriptlets)
        {
            if (!scriptlets.Value.TryGetValue(scriptlet.Name, out var function) && !scriptlets.Value.TryGetValue(scriptlet.Name + ".js", out function)) continue;
            var args = "[" + string.Join(",", scriptlet.Args.Select(Quote)) + "]";
            parts.Add($"try{{({function})({{name:{Quote(scriptlet.Name)},args:{args},engine:\"corelibs\",version:\"pou\",verbose:false}},{args})}}catch(e){{}}");
        }
        foreach (var script in rules.Js) parts.Add("try{(function(){" + script + "\n})()}catch(e){}");
        if (rules.Css.Count > 0) parts.Add(StyleScript(string.Join("\n", rules.Css)));
        if (rules.Extended.Count > 0)
        {
            var list = "[" + string.Join(",", rules.Extended.Select(Quote)) + "]";
            // One bad rule must not cost the page the others, so each is tried alone first.
            parts.Add("try{(function(){" + extendedCss.Value + "\nconst rules=" + list + ".filter(rule=>{try{new ExtendedCss({cssRules:[rule]});return true}catch(e){return false}});" +
                "const run=()=>{try{new ExtendedCss({cssRules:rules}).apply()}catch(e){}};" +
                "if(document.readyState==='loading')addEventListener('DOMContentLoaded',run);else run()})()}catch(e){}");
        }
        return parts.Count == 0 ? null : string.Join("\n", parts);
    }

    (int version, string script) generic = (-1, "");

    public string GenericScript()
    {
        if (generic.version != Version) generic = (Version, StyleScript(engine.GenericCss));
        return generic.script;
    }

    /// <summary>Adds a style sheet as early as the document allows: at document start there may be no root element yet.</summary>
    public static string StyleScript(string css) =>
        "(()=>{const s=document.createElement('style');s.textContent=" + Quote(css) + ";" +
        "const put=()=>{const r=document.head||document.documentElement;if(r)r.appendChild(s);return !!r};" +
        "if(!put())new MutationObserver((m,o)=>{if(put())o.disconnect()}).observe(document,{childList:true,subtree:true})})();";

    (string url, int mask) exempt = ("", 0);

    int Exemptions(Uri page)
    {
        var url = page.AbsoluteUri;
        if (exempt.url == url) return exempt.mask;
        var mask = engine.Exemptions(url, Host(page));
        exempt = (url, mask);
        return mask;
    }

    /// <summary>Downloads the lists that are due (or all of them) and switches to the new rules.</summary>
    public async Task Refresh(bool force = false)
    {
        if (Interlocked.Exchange(ref busy, 1) == 1) return;
        try
        {
            await Ready;
            Directory.CreateDirectory(folder);
            var due = lists.Where(list => force || list.Addresses.Select((_, i) => ListFile(list, i)).Any(file =>
                !File.Exists(file) || DateTime.UtcNow - File.GetLastWriteTimeUtc(file) > TimeSpan.FromDays(list.Days))).ToList();
            if (due.Count == 0) return;
            Status = L("Filterlisten werden geladen …", "Loading filter lists …");
            Changed?.Invoke();
            var failed = new List<string>();
            await Task.WhenAll(due.Select(async list =>
            {
                try { for (var i = 0; i < list.Addresses.Length; i++) await Download(list.Addresses[i], ListFile(list, i)); }
                catch (Exception e) when (e is HttpRequestException or IOException or TaskCanceledException) { lock (failed) failed.Add(list.Name); }
            }));
            if (await Task.Run(Build) is { } built) Activate(built);
            if (failed.Count > 0) Status += L(" · Aktualisierung fehlgeschlagen: ", " · Update failed: ") + string.Join(", ", failed);
            Changed?.Invoke();
        }
        finally
        {
            busy = 0;
        }
    }

    string ListFile(FilterList list, int index) => Path.Combine(folder, $"{list.Name}-{index}.txt");

    async Task Download(string address, string destination)
    {
        using var response = await client.GetAsync(address, HttpCompletionOption.ResponseHeadersRead);
        // Lists go into every page: a redirect away from HTTPS must not deliver them.
        if (response.RequestMessage?.RequestUri?.Scheme != "https") throw new IOException("HTTPS required");
        response.EnsureSuccessStatusCode();
        var stage = destination + ".next";
        await using (var source = await response.Content.ReadAsStreamAsync())
        await using (var target = File.Create(stage))
        {
            var buffer = new byte[81920];
            long total = 0;
            int read;
            while ((read = await source.ReadAsync(buffer)) > 0)
            {
                if ((total += read) > maxBytes) throw new IOException("Filter file too large");
                await target.WriteAsync(buffer.AsMemory(0, read));
            }
        }
        File.Move(stage, destination, overwrite: true);
    }

    /// <summary>The seed plus every saved list; null when none is saved yet.</summary>
    FilterEngine? Build()
    {
        var files = lists.SelectMany(list => list.Addresses.Select((_, i) => ListFile(list, i))).Where(File.Exists).ToList();
        if (files.Count == 0) return null;
        return FilterEngine.Parse(seed.Split('\n').Concat(files.SelectMany(File.ReadLines)));
    }

    void Activate(FilterEngine built)
    {
        engine = built;
        Task.Run(built.Warm);
        exempt = ("", 0);
        Version++;
        Status = L("Werbeblocker aktiv · ", "Ad blocker active · ") + built.Count.ToString("N0") + L(" Regeln", " rules");
        Changed?.Invoke();
    }

    /// <summary>A JavaScript string literal.</summary>
    public static string Quote(string text)
    {
        var o = new StringBuilder(text.Length + 16).Append('"');
        foreach (var c in text)
        {
            switch (c)
            {
                case '"': o.Append("\\\""); break;
                case '\\': o.Append("\\\\"); break;
                case '\n': o.Append("\\n"); break;
                case '\r': o.Append("\\r"); break;
                case '<': o.Append("\\u003c"); break;
                case (char)0x2028: o.Append("\\u2028"); break;
                case (char)0x2029: o.Append("\\u2029"); break;
                default: if (c < ' ') o.Append($"\\u{(int)c:x4}"); else o.Append(c); break;
            }
        }
        return o.Append('"').ToString();
    }
}
