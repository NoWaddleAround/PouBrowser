using Xunit;
using static PouBrowser.FilterEngine;

namespace PouBrowser;

/// <summary>Android's FilterEngineTest, BrowserPolicyTest and SuggestTest on the C# port.</summary>
public class FilterEngineTest
{
    static FilterEngine Engine(params string[] lines) => Parse(lines);

    [Fact]
    public void HostRulesMatchWholeDomainsAndHonorExceptions()
    {
        var rules = Engine("||ads.example^", "@@||login.ads.example^", "||strict.login.ads.example^$important",
            "||fixed.example^", "||fixed.example^$badfilter", "||shop.example^$third-party");
        bool Blocks(string host, string page = "site.test") => rules.Blocks($"https://{host}/x.js", host, page, SCRIPT);
        Assert.True(Blocks("pixel.ads.example"));
        Assert.False(Blocks("notads.example"));
        Assert.False(Blocks("ads.example.evil"));
        Assert.False(Blocks("login.ads.example"));
        Assert.True(Blocks("strict.login.ads.example"));
        Assert.False(Blocks("fixed.example"));
        Assert.True(Blocks("shop.example"));
        Assert.False(Blocks("cdn.shop.example", page: "www.shop.example"));
    }

    [Fact]
    public void PathRulesNeedTheirKeywordSeparatorsAndAnchors()
    {
        var rules = Engine("/banner/ads/*", "-advert-", "||cdn.example/track.js", "|https://start.example/", "/pixel.gif|", "&adslot=");
        bool Blocks(string url) => rules.Blocks(url, url.Split("://")[1].Split('/')[0], "site.test", SCRIPT | XHR | MEDIA);
        Assert.True(Blocks("https://a.test/banner/ads/top.js"));
        Assert.False(Blocks("https://a.test/banner/adserver/top.js"));
        Assert.True(Blocks("https://a.test/img-advert-1.png"));
        Assert.True(Blocks("https://x.cdn.example/track.js?v=2"));
        Assert.False(Blocks("https://cdn.example/other.js"));
        Assert.True(Blocks("https://start.example/page"));
        Assert.False(Blocks("https://a.test/?u=https://start.example/"));
        Assert.True(Blocks("https://a.test/pixel.gif"));
        Assert.False(Blocks("https://a.test/pixel.gif?x=1"));
        Assert.True(Blocks("https://a.test/get?x=1&adslot=3"));
    }

    [Fact]
    public void OptionsLimitRulesToTypesAndPages()
    {
        var c = Engine(
            "||media.example^$image", "||widget.example^$domain=news.test|~sport.news.test",
            "/player.js$script,domain=video.test", "@@||media.example/logo.png", "||frames.example^$subdocument",
            "||redirected.example^$redirect=noop.js", "||away.example^$doc", "||ad.example^$popup",
            "*$script,1p,domain=~fine.test|/regex/", "*$script,1p,domain=torrents.*");
        // A rule whose "only on" domains cannot be read must not turn into "everywhere".
        Assert.False(c.Blocks("https://site.test/app.js", "site.test", "site.test", SCRIPT));
        Assert.True(c.Blocks("https://torrents.co.uk/app.js", "torrents.co.uk", "www.torrents.co.uk", SCRIPT));
        Assert.True(c.Blocks("https://media.example/a.png", "media.example", "site.test", IMAGE));
        Assert.False(c.Blocks("https://media.example/a.js", "media.example", "site.test", SCRIPT));
        Assert.False(c.Blocks("https://media.example/logo.png", "media.example", "site.test", IMAGE));
        Assert.True(c.Blocks("https://widget.example/w.js", "widget.example", "www.news.test", SCRIPT));
        Assert.False(c.Blocks("https://widget.example/w.js", "widget.example", "sport.news.test", SCRIPT));
        Assert.False(c.Blocks("https://widget.example/w.js", "widget.example", "other.test", SCRIPT));
        Assert.True(c.Blocks("https://cdn.test/player.js", "cdn.test", "video.test", SCRIPT));
        Assert.False(c.Blocks("https://cdn.test/player.js", "cdn.test", "other.test", SCRIPT));
        Assert.True(c.Blocks("https://frames.example/", "frames.example", "site.test", FRAME));
        Assert.False(c.Blocks("https://frames.example/a.png", "frames.example", "site.test", IMAGE));
        Assert.False(c.Blocks("https://redirected.example/a.js", "redirected.example", "site.test", SCRIPT));
        Assert.True(c.BlocksPage("https://away.example/", "away.example", null));
        Assert.False(c.Blocks("https://away.example/a.js", "away.example", "site.test", SCRIPT));
        Assert.True(c.BlocksPage("https://ad.example/land", "ad.example", "site.test"));
        Assert.False(c.BlocksPage("https://ad.example/land", "ad.example", null));
        Assert.False(c.BlocksPage("https://media.example/", "media.example", "site.test"));
    }

    [Fact]
    public void PagesGetTheirOwnHidingStylesAndScriptlets()
    {
        var c = Engine(
            "##.ad-banner", "##.sponsor", "shop.test#@#.sponsor", "~plain.test##.sticky",
            "news.test,blog.test##.promo", "news.test#$#body { overflow: auto !important; }",
            "news.test#$#body { background: url(https://evil.test/x) }", "news.test#?#div:has-text(Anzeige)",
            "news.test#?#div.overlay:remove()",
            "news.test##.box:style(margin: 0 !important)", "search.*##.shopping",
            "news.test#%#//scriptlet('set-constant', 'adsOff', 'true')", "news.test##+js(nowoif, /ads, 1\\,2/)",
            "news.test#@%#//scriptlet('abort-on-property-read', 'x')", "news.test#%#//scriptlet('abort-on-property-read', 'x')",
            "@@||calm.test^$generichide", "@@||free.test^$document", "news.test##^script:has-text(ads)");
        Assert.Contains(".ad-banner{display:none!important}", c.GenericCss);
        Assert.Null(c.GenericCssFor("news.test"));
        var shop = c.GenericCssFor("www.shop.test")!;
        Assert.Contains(".ad-banner", shop);
        Assert.DoesNotContain(".sponsor", shop);
        Assert.DoesNotContain(".sticky", c.GenericCssFor("plain.test")!);

        var news = c.Page("m.news.test");
        Assert.Equal([".promo{display:none!important}", "body { overflow: auto !important; }", ".box { margin: 0 !important }"], news.Css);
        Assert.Equal(["div:has-text(Anzeige) { display: none !important; }", "div.overlay { remove: true; }"], news.Extended);
        Assert.Equal(["set-constant", "ubo-nowoif"], news.Scriptlets.Select(s => s.Name));
        Assert.Equal(["adsOff", "true"], news.Scriptlets[0].Args);
        Assert.Equal(["/ads", "1,2/"], news.Scriptlets[1].Args);
        Assert.True(c.Page("other.test").IsEmpty);
        Assert.Equal([".shopping{display:none!important}"], c.Page("www.search.co.uk").Css);

        Assert.Equal(EXEMPT_GENERIC, c.Exemptions("https://calm.test/a", "calm.test"));
        Assert.Equal(EXEMPT_ALL, c.Exemptions("https://www.free.test/", "www.free.test"));
        Assert.Equal(0, c.Exemptions("https://news.test/", "news.test"));
    }
}

public class BrowserPolicyTest
{
    static string? Go(string raw, BrowserPolicy.SearchEngine? engine = null) => BrowserPolicy.Destination(raw, engine)?.AbsoluteUri;
    static Uri Web(string raw) => BrowserPolicy.WebUrl(raw)!;
    static string Clean(string raw) => BrowserPolicy.CleanUrl(Web(raw)).AbsoluteUri;

    [Fact]
    public void AddressBarAcceptsWebAddressesAndSearches()
    {
        Assert.Equal("https://xn--bcher-kva.de/seite", Go("bücher.de/seite"));
        Assert.Equal("http://127.0.0.1:8765/path", Go("http://127.0.0.1:8765/path"));
        Assert.Equal("one piece", BrowserPolicy.QueryParameter(BrowserPolicy.Destination("one piece")!, "q"));
        Assert.Null(Go("javascript:alert(1)"));
        Assert.Null(Go("https://bank.example@tracker.com"));
    }

    [Fact]
    public void LocalAddressesOpenOverHttp()
    {
        Assert.Equal("http://127.0.0.1/", Go("127.0.0.1"));
        Assert.Equal("http://127.0.0.1:8765/index.html", Go("127.0.0.1:8765/index.html"));
        Assert.Equal("http://localhost:3000/", Go("localhost:3000"));
        Assert.Equal("http://192.168.1.20/", Go("192.168.1.20"));
        Assert.Equal("http://drucker.local/", Go("drucker.local"));
        Assert.Equal("http://[::1]:8080/", Go("[::1]:8080"));
        Assert.Equal("https://8.8.8.8/", Go("8.8.8.8"));
        Assert.Equal("https://172.32.0.1/", Go("172.32.0.1"));
        Assert.Equal("https://fcbarcelona.com/", Go("fcbarcelona.com"));
        Assert.True(BrowserPolicy.IsLocal("10.0.0.2"));
        Assert.False(BrowserPolicy.IsLocal("example.com"));
    }

    [Fact]
    public void SearchesGoToTheChosenEngine()
    {
        var engines = BrowserPolicy.SearchEngines.ToDictionary(e => e.Name);
        Assert.Equal("https://duckduckgo.com/?q=one%20piece%20%26%20co", Go("one piece & co"));
        Assert.Equal("https://www.google.com/search?q=test", Go("test", engines["Google"]));
        Assert.Equal("https://www.startpage.com/sp/search?query=a%2Bb", BrowserPolicy.SearchUrl("a+b", engines["Startpage"]).AbsoluteUri);
        Assert.Equal("https://example.com/", Go("example.com", engines["Bing"]));
    }

    [Fact]
    public void CleanUrlStripsTrackingParametersAndPreservesAuthCallbacks()
    {
        Assert.Equal("https://shop.example/item?id=42", Go("https://shop.example/item?id=42&fbclid=xyz&utm_source=feed&gclid=123"));
        Assert.Equal("https://shop.example/item", Go("shop.example/item?utm_medium=social&igshid=abc"));
        var oauth = Web("https://id.example/oauth/callback?code=999&utm_source=keep");
        Assert.Equal(oauth, BrowserPolicy.CleanUrl(oauth));
    }

    [Fact]
    public void ANavigationCountsAsTappedOnlyWhenItGoesToTheTouchedLinkOrForm()
    {
        var link = Web("https://shop.example/item?id=1#top");
        Assert.True(BrowserPolicy.SameTarget(link, Web("https://shop.example/item?id=1"), form: false));
        Assert.False(BrowserPolicy.SameTarget(link, Web("https://shop.example/item?id=2"), form: false));
        Assert.False(BrowserPolicy.SameTarget(link, Web("https://ads.example/item?id=1"), form: false));
        var form = Web("https://search.example/find");
        Assert.True(BrowserPolicy.SameTarget(form, Web("https://search.example/find?q=manga"), form: true));
        Assert.False(BrowserPolicy.SameTarget(form, Web("https://search.example/other?q=manga"), form: true));
    }

    [Fact]
    public void RedirectsRequireAUserGestureOrAnAlreadyTrustedServerRedirectChain()
    {
        var from = Web("https://www.bbc.co.uk/");
        var own = Web("https://news.bbc.co.uk/");
        var foreign = Web("https://other.co.uk/");
        Assert.True(BrowserPolicy.AllowsNavigation(from, own, false, false, false));
        Assert.False(BrowserPolicy.AllowsNavigation(from, foreign, false, false, true));
        Assert.False(BrowserPolicy.AllowsNavigation(from, foreign, false, true, false));
        Assert.True(BrowserPolicy.AllowsNavigation(from, foreign, false, true, true));
        Assert.True(BrowserPolicy.AllowsNavigation(from, foreign, true, false, false));
    }

    [Fact]
    public void BounceLinksGoStraightToTheTarget()
    {
        Assert.Equal("https://example.com/a?b=1", Clean("https://www.google.com/url?q=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1%26utm_source%3Dx&sa=D"));
        Assert.Equal("https://example.com/", Clean("https://www.google.de/url?sa=t&url=https://example.com/"));
        Assert.Equal("https://example.com/x", Clean("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.com%2Fx%3Ffbclid%3D1&h=AT0"));
        Assert.Equal("https://example.com/", Clean("https://l.instagram.com/?u=https%3A%2F%2Fexample.com%2F&e=1"));
        Assert.Equal("https://example.com/", Clean("https://out.reddit.com/t3_abc?url=https%3A%2F%2Fexample.com%2F&token=z"));
        Assert.Equal("https://example.com/", Clean("https://www.youtube.com/redirect?event=video_description&q=https%3A%2F%2Fexample.com%2F"));
        Assert.Equal("https://example.com/", Clean("https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.com%2F&data=05"));
        Assert.Equal("https://example.com/", Clean("https://steamcommunity.com/linkfilter/?u=https%3A%2F%2Fexample.com%2F"));
        Assert.Equal("https://example.com/", Clean("https://vk.com/away.php?to=https%3A%2F%2Fexample.com%2F"));
        Assert.Equal("https://example.com/", Clean("https://slack-redir.net/link?url=https%3A%2F%2Fexample.com%2F"));
        // Nested bounces unwrap all the way.
        Assert.Equal("https://example.com/", Clean("https://www.google.com/url?q=" + Uri.EscapeDataString("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.com%2F")));
        // Not a web address, or not a bounce page: left alone.
        Assert.Equal("https://www.google.com/url?q=javascript:alert(1)", Clean("https://www.google.com/url?q=javascript:alert(1)"));
        Assert.Equal("https://www.google.com/search?q=https://example.com", Clean("https://www.google.com/search?q=https://example.com"));
        Assert.Equal("https://notgoogle.com/url?q=https://example.com/", Clean("https://notgoogle.com/url?q=https://example.com/"));
    }

    [Fact]
    public void HttpsFirstSkipsTheHomeNetwork()
    {
        Assert.Equal("https://example.com/x?y=1", BrowserPolicy.HttpsFirst(Web("http://example.com/x?y=1"))?.AbsoluteUri);
        Assert.Null(BrowserPolicy.HttpsFirst(Web("https://example.com/")));
        Assert.Null(BrowserPolicy.HttpsFirst(Web("http://localhost:8765/")));
        Assert.Null(BrowserPolicy.HttpsFirst(Web("http://192.168.1.1/")));
        Assert.Null(BrowserPolicy.HttpsFirst(Web("http://drucker.local/")));
        Assert.Null(BrowserPolicy.HttpsFirst(Web("http://router/")));
        Assert.Null(BrowserPolicy.HttpsFirst(Web("http://8.8.8.8/")));
        Assert.Null(BrowserPolicy.HttpsFirst(Web("http://example.com:8080/")));
    }

    [Fact]
    public void SitesAreRegistrableDomains()
    {
        Assert.Equal("bbc.co.uk", BrowserPolicy.Site(Web("https://news.bbc.co.uk/x")));
        Assert.Equal("example.com", BrowserPolicy.Site(Web("https://www.Example.com/")));
        Assert.Equal("localhost", BrowserPolicy.Site(Web("http://localhost:3000/")));
        Assert.Equal("127.0.0.1", BrowserPolicy.Site(Web("http://127.0.0.1/")));
        Assert.True(BrowserPolicy.IsUnfilteredSite(Web("https://play.riftatlas.com/replays/abc")));
        Assert.True(BrowserPolicy.IsUnfilteredSite(Web("https://realtime.riftatlas-workers.com/api/replays/abc")));
        Assert.True(BrowserPolicy.IsUnfilteredSite(Web("https://accounts.google.com/v3/signin/identifier")));
        Assert.True(BrowserPolicy.AllowsNavigation(Web("https://riftatlas.com/sign-in"), Web("https://accounts.google.com/o/oauth2/v2/auth"), false, false, false));
        Assert.True(BrowserPolicy.AllowsNavigation(Web("https://accounts.google.com/signin/oauth"), Web("https://riftatlas.com/api/auth/callback/google"), false, false, false));
    }

    [Fact]
    public void SuggestionsPutBookmarksFirst()
    {
        Page[] bookmarks = [new("https://news.example/", "News", 1)];
        Page[] history = [new("https://www.news.example/a", "A", 5, 1), new("https://news.example/b", "Viel", 3, 9), new("https://news.example/", "News", 9, 4)];
        Assert.Equal(["https://news.example/", "https://news.example/b", "https://www.news.example/a"], Library.Suggest("news.ex", bookmarks, history).Select(p => p.Url));
        Assert.Empty(Library.Suggest("  ", bookmarks, history));
    }
}

public class CrxTest
{
    [Fact]
    public void StorePagesAndPackages()
    {
        Assert.Equal("lagbjgkmaafnlinaeonbhjchnjinjpeh", Crx.StoreId(new Uri("https://chromewebstore.google.com/detail/ghost-downloader-for-brow/lagbjgkmaafnlinaeonbhjchnjinjpeh?pli=1")));
        Assert.Equal("lagbjgkmaafnlinaeonbhjchnjinjpeh", Crx.StoreId(new Uri("https://chromewebstore.google.com/detail/lagbjgkmaafnlinaeonbhjchnjinjpeh")));
        Assert.Null(Crx.StoreId(new Uri("https://chromewebstore.google.com/")));
        Assert.Null(Crx.StoreId(new Uri("https://evil.example/detail/x/lagbjgkmaafnlinaeonbhjchnjinjpeh")));
        Assert.Contains("prodversion=158.0.4370.45&x=id%3Dlagbjgkmaafnlinaeonbhjchnjinjpeh%26uc", Crx.Download("lagbjgkmaafnlinaeonbhjchnjinjpeh", "158.0.4370.45"));

        byte[] zip = [(byte)'P', (byte)'K', 3, 4, 9, 9];
        byte[] crx3 = [.. "Cr24"u8, 3, 0, 0, 0, 2, 0, 0, 0, 7, 7, .. zip];
        Assert.Equal(zip, Crx.Zip(crx3));
        byte[] crx2 = [.. "Cr24"u8, 2, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 5, 6, .. zip];
        Assert.Equal(zip, Crx.Zip(crx2));
        Assert.Equal(zip, Crx.Zip(zip));
        Assert.Throws<InvalidDataException>(() => Crx.Zip([.. "Cr24"u8, 3, 0, 0, 0, 255, 255, 0, 0]));
    }
}

public class CrxKeyTest
{
    [Fact]
    public void FindsThePublicKeyOfTheStoreId()
    {
        byte[] key = [1, 2, 3, 4, 5];
        var id = Crx.IdOf(key);
        Assert.Matches("^[a-p]{32}$", id);
        // CrxFileHeader { sha256_with_rsa (2) { public_key (1), signature (2) } }, a foreign key first.
        byte[] proof(byte[] k) => [0x0A, (byte)k.Length, .. k, 0x12, 1, 9];
        byte[] other = [7, 7], mine = proof(key), first = proof(other);
        byte[] header = [0x12, (byte)first.Length, .. first, 0x12, (byte)mine.Length, .. mine];
        byte[] crx = [.. "Cr24"u8, 3, 0, 0, 0, (byte)header.Length, 0, 0, 0, .. header, (byte)'P', (byte)'K'];
        Assert.Equal(key, Crx.PublicKey(crx, id));
        Assert.Null(Crx.PublicKey(crx, new string('a', 32)));
    }
}
