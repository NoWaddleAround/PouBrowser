using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Web.WebView2.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using static PouBrowser.BrowserPolicy;

namespace PouBrowser;

/// <summary>
/// Window, tabs and address bar, and per tab the rules of Android's <c>BrowserSession.kt</c> on WebView2:
/// navigation rules, popups, ad blocker, page scripts, HTTPS first.
/// </summary>
public sealed partial class MainWindow : Window
{
    sealed class Tab(TabViewItem item, WebView2 view, bool isPrivate)
    {
        public readonly TabViewItem Item = item;
        public readonly WebView2 View = view;
        public readonly bool Private = isPrivate;
        public CoreWebView2? Core => View.CoreWebView2;
        /// <summary>The page on screen, and the one the main frame is loading (its subresources belong to it).</summary>
        public Uri? Committed, Requested;
        /// <summary>The main frame's request as WebView2 names it, to tell it from the frames' documents.</summary>
        public string? Pending;
        /// <summary>The next navigation is the app's own (address bar, bookmark, restored tab).</summary>
        public bool AppNavigation;
        /// <summary>The http address the app upgraded to https; set until the https page loaded.</summary>
        public Uri? UpgradedFrom;
        public bool TrustedChain;
        /// <summary>The link or form browser.js saw the user click, for telling a click from a script's redirect.</summary>
        public Uri? Tapped;
        public bool TappedForm;
        public long TappedAt;
        public int Blocked;
        public string GlobalFor = "", PageFor = "";
        public int GlobalGeneration, PageGeneration;
        public readonly List<string> GlobalScripts = [], PageScripts = [];
        public readonly HashSet<string> Frames = [];
        public Tab? Opener;
        /// <summary>The WebView2 is set up: restored tabs wait until they are first shown.</summary>
        public bool Started;
        public long HiddenAt;
        /// <summary>The picture-in-picture window the tab's WebView2 is in, if any.</summary>
        public Window? Pip;

        public Uri? FreshTap() => Environment.TickCount64 - TappedAt < 3000 ? Tapped : null;
        public Uri? Address => Committed ?? Requested;
    }

    readonly List<Tab> tabs = [];
    Tab? current;
    readonly Stack<(string url, bool isPrivate)> closed = new();
    readonly Blocker blocker = new();
    readonly Library library = new(App.DataFolder);
    readonly Settings settings = Settings.Load();
    readonly HashSet<string> cookieNotices = [];
    readonly Lazy<Task<CoreWebView2Environment>> environment;
    /// <summary>Seeds the fingerprint noise: new at every app start, so sites cannot link visits across runs either.</summary>
    readonly string key = Guid.NewGuid().ToString("N");
    readonly string browserScript = Resource("browser.js");
    readonly Lazy<string> privacyScript, consentScript;
    readonly Microsoft.UI.Dispatching.DispatcherQueueTimer noticeTimer, sleepTimer;
    Action? noticeAction;
    bool editing;

    /// <summary>
    /// The named channels of Android (<c>pouTap</c>) on WebView2's single one. Pages can post there too, as on
    /// Android: a forged click report still needs a real user gesture (<c>IsUserInitiated</c>) to count.
    /// </summary>
    const string channels = "(() => { try { const post = kind => ({ postMessage: m => { try { chrome.webview.postMessage(kind + '\\n' + m); } catch (e) {} } }); window.pouTap = post('tap'); } catch (e) {} })();";

    public MainWindow(string? start)
    {
        InitializeComponent();
        Title = "PouBrowser";
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragArea);
        // Taskbar and Alt+Tab; the .exe itself carries the same icon (ApplicationIcon).
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "PouBrowser.ico"));
        environment = new(() => CoreWebView2Environment.CreateWithOptionsAsync(null, Path.Combine(App.DataFolder, "WebView2"), new CoreWebView2EnvironmentOptions
        {
            // The app's own blocker covers Edge's tracking prevention with more lists; checking twice only costs time.
            EnableTrackingPrevention = false,
            AreBrowserExtensionsEnabled = true,
            // Off: everything is drawn without the graphics card. Slower, but screen sharing (Discord) then sees videos
            // that hardware decoding hides. Chromium picks GPU rasterization and video decoding on its own otherwise.
            AdditionalBrowserArguments = settings.HardwareAcceleration ? "" : "--disable-gpu --disable-gpu-compositing",
        }).AsTask());
        privacyScript = new(() => Wrapped("privacy.js"));
        consentScript = new(() => Wrapped("autoconsent.js"));
        Address.PlaceholderText = L("Suchen oder Adresse eingeben", "Search or enter address");
        noticeTimer = DispatcherQueue.CreateTimer();
        noticeTimer.Interval = TimeSpan.FromSeconds(6);
        noticeTimer.Tick += (_, _) => { noticeTimer.Stop(); Notice.IsOpen = false; };
        // Tabs out of sight for five minutes sleep, as Edge's sleeping tabs: no CPU, less memory. They wake when shown.
        sleepTimer = DispatcherQueue.CreateTimer();
        sleepTimer.Interval = TimeSpan.FromMinutes(1);
        sleepTimer.Tick += (_, _) => Sleep();
        sleepTimer.Start();
        blocker.Changed += () => DispatcherQueue.TryEnqueue(UpdateChrome);
        _ = blocker.Refresh();
        AddShortcuts();

        var restore = settings.Tabs.Select(u => WebUrl(u)).OfType<Uri>().ToList();
        if (start != null && WebUrl(start) is { } link && !restore.Contains(link)) restore.Add(link);
        if (restore.Count == 0) NewTab(null);
        foreach (var url in restore) NewTab(url, select: url == restore[^1], lazy: true);
        ShowBookmarks();
        _ = FetchIcons();
        Closed += (_, _) =>
        {
            library.Flush();
            foreach (var t in tabs.ToList()) t.Pip?.Close();
            settings.Tabs = tabs.Where(t => !t.Private).Select(t => t.Address?.AbsoluteUri).OfType<string>().ToList();
            settings.Save();
        };
    }

    static string Resource(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Resources", name));

    /// <summary>A shared page script with its app-side names, which no page and no other site can read.</summary>
    string Wrapped(string file) => "(() => {\nconst pouKey = \"" + key + "\";\n" +
        "const pouTell = (kind, text) => { try { chrome.webview.postMessage('privacy\\n' + kind + '\\n' + text); } catch (e) {} };\n" +
        Resource(file) + "\n})();";

    bool Filtered(Uri? url) => url == null || (!IsUnfilteredSite(url) && !settings.UnfilteredSites.Contains(Site(url)));

    // Tabs

    Tab NewTab(Uri? url, bool isPrivate = false, bool select = true, int? at = null, bool lazy = false)
    {
        var view = new WebView2 { Visibility = Visibility.Collapsed };
        var item = new TabViewItem { Header = isPrivate ? L("Privat", "Private") : url?.Host ?? L("Neuer Tab", "New tab") };
        if (!isPrivate && url != null && File.Exists(IconFile(url.Host)))
            item.IconSource = new ImageIconSource { ImageSource = CachedIcon(url.Host) };
        if (isPrivate) item.IconSource = new FontIconSource { Glyph = "" };
        var tab = new Tab(item, view, isPrivate) { Requested = url };
        item.Tag = tab;
        Host.Children.Add(view);
        var index = Math.Min(at ?? tabs.Count, tabs.Count);
        tabs.Insert(index, tab);
        Tabs.TabItems.Insert(index, item);
        if (select) Tabs.SelectedItem = item;
        if (!lazy) Start(tab);
        return tab;
    }

    void Start(Tab tab)
    {
        if (tab.Started) return;
        tab.Started = true;
        _ = Setup(tab, tab.Requested);
    }

    void Select(Tab tab)
    {
        if (current is { Core: { } before, Pip: null } && current != tab)
        {
            before.MemoryUsageTargetLevel = CoreWebView2MemoryUsageTargetLevel.Low;
            current.HiddenAt = Environment.TickCount64;
        }
        if (tab.Core is { } core) core.MemoryUsageTargetLevel = CoreWebView2MemoryUsageTargetLevel.Normal;
        current = tab;
        Start(tab);
        foreach (var t in tabs) if (t.Pip == null) t.View.Visibility = t == tab ? Visibility.Visible : Visibility.Collapsed;
        ShowPipNote();
        Notice.IsOpen = false;
        UpdateChrome();
        if (tab.Address == null) Address.Focus(FocusState.Programmatic);
        else tab.View.Focus(FocusState.Programmatic);
    }

    async void Sleep()
    {
        foreach (var tab in tabs.ToList())
        {
            if (tab == current || tab.Pip != null || tab.Core is not { } core || core.IsSuspended || core.IsDocumentPlayingAudio ||
                Environment.TickCount64 - tab.HiddenAt < 5 * 60_000) continue;
            try { await core.TrySuspendAsync(); }
            catch (Exception) { }   // shown again meanwhile, or closed
        }
    }

    void Close(Tab tab)
    {
        tab.Pip?.Close();
        if (tab.Address is { } url) closed.Push((url.AbsoluteUri, tab.Private));
        var index = tabs.IndexOf(tab);
        tabs.Remove(tab);
        Tabs.TabItems.Remove(tab.Item);
        Host.Children.Remove(tab.View);
        tab.View.Close();
        if (tabs.Count == 0) { Close(); return; }
        if (tab == current) Tabs.SelectedItem = tabs[Math.Min(index, tabs.Count - 1)].Item;
    }

    void Tabs_AddTabButtonClick(TabView sender, object args) => NewTab(null);
    void Tabs_TabCloseRequested(TabView sender, TabViewTabCloseRequestedEventArgs args) => Close((Tab)args.Tab.Tag);
    void Tabs_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (Tabs.SelectedItem is TabViewItem { Tag: Tab tab }) Select(tab);
    }

    async Task Setup(Tab tab, Uri? url)
    {
        var env = await environment.Value;
        if (tab.Private)
        {
            var options = env.CreateCoreWebView2ControllerOptions();
            options.IsInPrivateModeEnabled = true;
            await tab.View.EnsureCoreWebView2Async(env, options);
        }
        else await tab.View.EnsureCoreWebView2Async(env);
        var core = tab.Core!;
        if (!tab.Private && extensionProfile == null) _ = LoadExtensions(core.Profile);
        // Edge keeps passwords and form data in the profile until PouBrowser has its own manager (Library.kt).
        core.Settings.IsStatusBarEnabled = true;

        await core.AddScriptToExecuteOnDocumentCreatedAsync(channels);
        await core.AddScriptToExecuteOnDocumentCreatedAsync(browserScript);

        core.WebMessageReceived += (_, e) => { if (!RiftAtlasPreview(tab, core, e)) Message(tab, e); };
        core.FrameCreated += (_, e) => e.Frame.WebMessageReceived += (_, m) => Message(tab, m);
        core.NavigationStarting += (_, e) => Navigating(tab, e);
        core.NewWindowRequested += (_, e) => Popup(tab, e);
        core.WindowCloseRequested += (_, _) => { if (tab.Opener != null && tabs.Contains(tab)) Close(tab); };
        core.LaunchingExternalUriScheme += (_, e) =>
        {
            e.Cancel = true;
            if (tab == current) Show(L("App-Weiterleitung blockiert", "App redirect blocked"));
        };
        // Every request, frames and workers included: the ad blocker.
        core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
        core.WebResourceRequested += (_, e) => Request(tab, env, e);
        core.NavigationCompleted += (_, e) => Completed(tab, e);
        core.SourceChanged += (_, _) => { if (tab == current) UpdateChrome(); };
        core.HistoryChanged += (_, _) => { if (tab == current) UpdateChrome(); };
        core.DocumentTitleChanged += (_, _) =>
        {
            var title = core.DocumentTitle.Length > 250 ? core.DocumentTitle[..250] : core.DocumentTitle;
            tab.Item.Header = title.Length > 0 ? title : core.Source;
            ToolTipService.SetToolTip(tab.Item, title);
            if (!tab.Private && WebUrl(core.Source) is { } page) library.Retitle(page, title);
        };
        core.FaviconChanged += async (_, _) =>
        {
            if (tab.Private) return;
            try
            {
                using var stream = await core.GetFaviconAsync(CoreWebView2FaviconImageFormat.Png);
                using var copy = new MemoryStream();
                await stream.AsStreamForRead().CopyToAsync(copy);
                var bytes = copy.ToArray();
                if (bytes.Length == 0) { tab.Item.IconSource = null; return; }
                var image = new BitmapImage();
                await image.SetSourceAsync(new MemoryStream(bytes).AsRandomAccessStream());
                tab.Item.IconSource = new ImageIconSource { ImageSource = image };
                // Kept for the bookmarks bar and restored tabs, as Android keeps them for the start page.
                if (WebUrl(core.Source) is { } page) await SaveIcon(page.Host, bytes);
            }
            catch (Exception) { tab.Item.IconSource = null; }
        };
        core.ContainsFullScreenElementChanged += (_, _) =>
        {
            var full = core.ContainsFullScreenElement;
            // A tab in picture in picture leaves the browser window as it is.
            if (tab.Pip != null) return;
            AppWindow.SetPresenter(full ? AppWindowPresenterKind.FullScreen : AppWindowPresenterKind.Default);
            Tabs.Visibility = Toolbar.Visibility = full ? Visibility.Collapsed : Visibility.Visible;
            BookmarkBar.Visibility = full || !settings.BookmarkBar ? Visibility.Collapsed : Visibility.Visible;
        };
        core.ContextMenuRequested += (_, e) => VideoMenu(tab, env, e);
        core.ServerCertificateErrorDetected += (_, e) => CertificateError(tab, e);
        core.BasicAuthenticationRequested += (_, e) => Login(tab, e);
        core.DownloadStarting += (_, e) => Download(tab, e);
        core.ProcessFailed += (_, e) =>
        {
            if (tab != current) return;
            var hung = e.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessUnresponsive;
            Show(hung ? L("Seite reagiert nicht", "The page is not responding") : L("Seitenprozess beendet", "The page's process ended"),
                L("Neu laden", "Reload"), () => tab.Core?.Reload(), lasting: true);
        };

        // Not before the ad blocker has read its lists: otherwise the page open at launch loads unfiltered.
        await blocker.Ready;
        if (url != null && tabs.Contains(tab)) Load(tab, url);
    }

    // Loading

    void Open(string text)
    {
        var tab = current;
        if (tab == null || Destination(text, SearchEngines[Math.Clamp(settings.Engine, 0, SearchEngines.Length - 1)]) is not { } url) return;
        Load(tab, url);
        tab.View.Focus(FocusState.Programmatic);
    }

    void Load(Tab tab, Uri requested)
    {
        var url = HttpsFirst(tab, requested);
        if (tab.Core == null) return;
        tab.AppNavigation = true;
        tab.TrustedChain = true;
        tab.Requested = url;
        Prepare(tab, url);
        tab.Core.Navigate(url.AbsoluteUri);
        if (tab == current) UpdateChrome();
    }

    /// <summary>The https address to load instead of <paramref name="url"/>, or <paramref name="url"/> itself.</summary>
    Uri HttpsFirst(Tab tab, Uri url)
    {
        if (!settings.HttpsOnly || settings.HttpSites.Contains(Site(url)) || BrowserPolicy.HttpsFirst(url) is not { } secure) return url;
        tab.UpgradedFrom = url;
        return secure;
    }

    /// <summary>https did not work for the page the user wanted over http: say so, and offer it unencrypted.</summary>
    void HttpsFailed(Tab tab)
    {
        if (tab.UpgradedFrom is not { } plain) return;
        tab.UpgradedFrom = null;
        if (tab != current) return;
        Show(L($"{Host(plain)} bietet keine sichere Verbindung", $"{Host(plain)} has no secure connection"),
            L("Trotzdem laden (unsicher)", "Load anyway (not secure)"), () =>
            {
                settings.HttpSites.Add(Site(plain));
                settings.Save();
                Load(tab, plain);
            }, lasting: true);
    }

    void Navigating(Tab tab, CoreWebView2NavigationStartingEventArgs e)
    {
        // about:blank, and extension pages (options, opened from the extensions menu).
        if (e.Uri == "about:blank" || e.Uri.StartsWith("chrome-extension://", StringComparison.Ordinal)) return;
        var url = WebUrl(e.Uri);
        void Refuse(string text, Uri? offer = null)
        {
            e.Cancel = true;
            if (tab == current) Show(text, offer);
        }
        if (url == null)
        {
            Refuse(L("App-Weiterleitung blockiert", "App redirect blocked"));
            return;
        }
        var own = tab.AppNavigation || e.NavigationKind != CoreWebView2NavigationKind.NewDocument;
        tab.AppNavigation = false;
        if (!own)
        {
            if (url.AbsolutePath.EndsWith(".ics", StringComparison.OrdinalIgnoreCase))
            {
                Refuse(L("Kalender-Datei blockiert · ", "Calendar file blocked · ") + Host(url));
                return;
            }
            var from = tab.Committed;
            // A click alone is no proof: ad scripts send the tab away from inside the click handler. The
            // navigation must go to the link or form that browser.js saw the user click.
            var gesture = e.IsUserInitiated && tab == current && tab.FreshTap() is { } tapped && SameTarget(tapped, url, tab.TappedForm);
            if (!AllowsNavigation(from, url, gesture, e.IsRedirected, tab.TrustedChain))
            {
                Refuse(L("Weiterleitung blockiert · ", "Redirect blocked · ") + Host(url), url);
                return;
            }
            // A popup's first page counts as opened from its opener, for the filter lists' `$popup` rules.
            if (Filtered(from) && blocker.BlocksPage(url, from ?? tab.Opener?.Address))
            {
                Refuse(L("Von Filterliste blockiert · ", "Blocked by a filter list · ") + Host(url), url);
                return;
            }
            // An https page that sends back to http of the same host has no secure version.
            if (e.IsRedirected && tab.UpgradedFrom is { } upgraded && url.Scheme == "http" && Host(url) == Host(upgraded) && !settings.HttpSites.Contains(Site(url)))
            {
                e.Cancel = true;
                HttpsFailed(tab);
                return;
            }
            if (!e.IsRedirected) tab.UpgradedFrom = null;
            var next = HttpsFirst(tab, url);
            if (next == url && gesture && !e.IsRedirected && !tab.TappedForm) next = CleanUrl(url);
            if (next != url)
            {
                e.Cancel = true;
                DispatcherQueue.TryEnqueue(() => Load(tab, next));
                return;
            }
            if (!e.IsRedirected) tab.TrustedChain = gesture;
        }
        tab.Pending = e.Uri;
        tab.Requested = url;
        if (!e.IsRedirected) tab.Blocked = 0;
        Prepare(tab, url);
        if (tab == current) UpdateChrome();
    }

    void Popup(Tab tab, CoreWebView2NewWindowRequestedEventArgs e)
    {
        e.Handled = true;
        if (WebUrl(e.Uri) is not { } to) return;
        if (!e.IsUserInitiated && !IsOAuthHost(Host(to)) &&
            !(tab.Address != null && Site(tab.Address) == "riftatlas.com" && Site(to) == "riftatlas.com"))
        {
            if (tab == current) Show(L("Popup blockiert", "Popup blocked"), to);
            return;
        }
        if (Filtered(tab.Address) && blocker.BlocksPage(to, tab.Address))
        {
            if (tab == current) Show(L("Von Filterliste blockiert · ", "Blocked by a filter list · ") + Host(to), to);
            return;
        }
        // Ctrl-click: a tab behind this one, as in every desktop browser.
        var background = (GetAsyncKeyState(0x11) & 0x8000) != 0;
        NewTab(CleanUrl(to), tab.Private, select: !background, at: tabs.IndexOf(tab) + 1).Opener = tab;
    }

    [DllImport("user32.dll")]
    static extern short GetAsyncKeyState(int key);

    void Request(Tab tab, CoreWebView2Environment env, CoreWebView2WebResourceRequestedEventArgs e)
    {
        if (WebUrl(e.Request.Uri) is not { } url || IsRiftAtlasBridge(url)) return;
        if (e.ResourceContext == CoreWebView2WebResourceContext.Document && WithoutFragment(e.Request.Uri) == WithoutFragment(tab.Pending)) return;
        var page = tab.Requested ?? tab.Committed;
        if (page == null || !Filtered(page)) return;
        // An embedded frame (a video player, an ad) gets the rules for its own host before it loads.
        if (e.ResourceContext == CoreWebView2WebResourceContext.Document && tab.Frames.Add(Host(url)) && blocker.FrameScript(Host(url)) is { } script)
            AddPageScript(tab, Host(url), script, tab.PageGeneration);
        var referer = e.Request.Headers.Contains("Referer") ? e.Request.Headers.GetHeader("Referer") : null;
        if (!blocker.Blocks(url, page, referer, e.ResourceContext)) return;
        e.Response = env.CreateWebResourceResponse(null, 403, "Blocked by PouBrowser", "Cache-Control: no-store");
        tab.Blocked++;
        if (tab == current) BlockedText.Text = tab.Blocked.ToString();
    }

    static string? WithoutFragment(string? url) => url?.Split('#')[0];

    void Completed(Tab tab, CoreWebView2NavigationCompletedEventArgs e)
    {
        var core = tab.Core!;
        var page = WebUrl(core.Source);
        if (e.IsSuccess && e.HttpStatusCode is not (404 or 410))
        {
            tab.Committed = page;
            tab.TrustedChain = false;
            tab.UpgradedFrom = null;
            if (!tab.Private && page != null) library.Visited(page, core.DocumentTitle);
            OfferExtension(tab);
        }
        else if (e.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled)
        {
            tab.TrustedChain = false;
            if (tab.UpgradedFrom != null && tab.Requested is { } failed && Host(failed) == Host(tab.UpgradedFrom)) HttpsFailed(tab);
            else if (tab == current && tab.Requested is { } lost && Site(lost) != "archive.org" && !IsLocal(Host(lost)) &&
                (e.HttpStatusCode is 404 or 410 || e.WebErrorStatus is CoreWebView2WebErrorStatus.HostNameNotResolved or CoreWebView2WebErrorStatus.CannotConnect))
                Show(L("Seite nicht erreichbar – Archiv-Version?", "Page unavailable – archived copy?"),
                    WebUrl("https://web.archive.org/web/2/" + lost.GetLeftPart(UriPartial.Query)), lasting: true);
        }
        if (tab == current) UpdateChrome();
    }

    // Page scripts

    /// <summary>
    /// Gets the tab ready for a page before it loads: the scripts that must run ahead of the page's own. Scripts for
    /// every frame (Dark Reader, generic CSS, privacy) stay across clicks; the page's own rules swap per host.
    /// WebView2 has no origin list as Android has, so those check <c>location.hostname</c> themselves.
    /// </summary>
    async void Prepare(Tab tab, Uri url)
    {
        if (tab.Core is not { } core) return;
        var filtered = Filtered(url);
        var plan = filtered ? blocker.Plan(url) : null;
        var global = $"{plan?.Generic}|{settings.DarkPages}|{blocker.Version}|{filtered}|{settings.RejectCookies}";
        var host = Host(url);
        var own = $"{host}|{filtered}|{blocker.Version}";
        if (own != tab.PageFor)
        {
            tab.PageFor = own;
            var generation = ++tab.PageGeneration;
            foreach (var id in tab.PageScripts) core.RemoveScriptToExecuteOnDocumentCreated(id);
            tab.PageScripts.Clear();
            tab.Frames.Clear();
            if (plan?.Page is { } script) AddPageScript(tab, host, script, generation);
        }
        if (global == tab.GlobalFor) return;
        tab.GlobalFor = global;
        var round = ++tab.GlobalGeneration;
        foreach (var id in tab.GlobalScripts) core.RemoveScriptToExecuteOnDocumentCreated(id);
        tab.GlobalScripts.Clear();
        var scripts = new List<string>();
        if (settings.DarkPages) scripts.Add(blocker.DarkScript.Value);
        if (plan?.Generic == true) scripts.Add(blocker.GenericScript());
        // Every frame of a protected page: ping links, fingerprint noise, clipboard watch, cookie banners.
        if (filtered) scripts.Add(privacyScript.Value);
        if (filtered && settings.RejectCookies) scripts.Add(consentScript.Value);
        foreach (var script in scripts)
        {
            var id = await core.AddScriptToExecuteOnDocumentCreatedAsync(script);
            if (round != tab.GlobalGeneration) { core.RemoveScriptToExecuteOnDocumentCreated(id); return; }
            tab.GlobalScripts.Add(id);
        }
    }

    async void AddPageScript(Tab tab, string host, string script, int generation)
    {
        if (tab.Core is not { } core) return;
        var id = await core.AddScriptToExecuteOnDocumentCreatedAsync("if (location.hostname === " + Blocker.Quote(host) + ") {\n" + script + "\n}");
        if (generation == tab.PageGeneration) tab.PageScripts.Add(id);
        else core.RemoveScriptToExecuteOnDocumentCreated(id);
    }

    void Message(Tab tab, CoreWebView2WebMessageReceivedEventArgs e)
    {
        string data;
        try { data = e.TryGetWebMessageAsString(); } catch (ArgumentException) { return; }
        var parts = data.Split('\n', 2);
        var body = parts.Length > 1 ? parts[1] : "";
        if (parts[0] == "tap")
        {
            try
            {
                using var json = JsonDocument.Parse(body);
                var root = json.RootElement;
                if (root.TryGetProperty("popup", out var popup))
                {
                    if (tab == current) Show(L("Popup blockiert", "Popup blocked"), WebUrl(popup.GetString()));
                    return;
                }
                tab.Tapped = WebUrl(root.GetProperty("url").GetString());
                tab.TappedForm = root.TryGetProperty("form", out var form) && form.ValueKind == JsonValueKind.True;
                tab.TappedAt = Environment.TickCount64;
            }
            catch (Exception ex) when (ex is JsonException or KeyNotFoundException or InvalidOperationException) { }
            return;
        }
        // privacy.js and autoconsent.js report here. Pages can post too: both only show a notice.
        if (parts[0] != "privacy" || tab != current) return;
        var report = body.Split('\n', 2);
        var text = report.Length > 1 ? report[1] : "";
        if (report[0] == "clipboard" && text.Trim().Length > 0)
        {
            Show(L("Seite hat den kopierten Text verändert", "Page changed the copied text"), L("Original kopieren", "Copy original"), () =>
            {
                var package = new DataPackage();
                package.SetText(text.Length > 100_000 ? text[..100_000] : text);
                Clipboard.SetContent(package);
                Show(L("Original kopiert", "Original copied"));
            }, lasting: true);
        }
        else if (report[0] == "cookies" && tab.Address is { } page && cookieNotices.Add(Site(page)))
            Show(L("Cookie-Banner abgelehnt", "Cookie banner rejected"));
    }

    // Questions

    async Task<bool> Ask(string title, object content, string yes, string no)
    {
        var dialog = new ContentDialog
        {
            Title = title, Content = content, PrimaryButtonText = yes, CloseButtonText = no,
            DefaultButton = ContentDialogButton.Close, XamlRoot = Content.XamlRoot,
        };
        try { return await dialog.ShowAsync() == ContentDialogResult.Primary; }
        catch (Exception) { return false; }   // another dialog is open
    }

    /// <summary>As in Chrome: a warning with the reason for the page itself; images and scripts with bad certificates stay out.</summary>
    async void CertificateError(Tab tab, CoreWebView2ServerCertificateErrorDetectedEventArgs e)
    {
        var deferral = e.GetDeferral();
        var url = WebUrl(e.RequestUri);
        if (url != null && tab.UpgradedFrom is { } upgraded && Host(url) == Host(upgraded))
        {
            e.Action = CoreWebView2ServerCertificateErrorAction.Cancel;
            deferral.Complete();
            HttpsFailed(tab);
            return;
        }
        if (tab != current || url == null || tab.Requested is not { } page || Host(url) != Host(page))
        {
            e.Action = CoreWebView2ServerCertificateErrorAction.Cancel;
            deferral.Complete();
            return;
        }
        var reason = e.ErrorStatus switch
        {
            CoreWebView2WebErrorStatus.CertificateExpired => L("Das Zertifikat ist abgelaufen.", "The certificate has expired."),
            CoreWebView2WebErrorStatus.CertificateCommonNameIsIncorrect => L("Das Zertifikat gilt für eine andere Adresse.", "The certificate is for another address."),
            CoreWebView2WebErrorStatus.CertificateRevoked => L("Das Zertifikat wurde widerrufen.", "The certificate was revoked."),
            _ => L("Das Zertifikat ist ungültig.", "The certificate is invalid."),
        };
        var proceed = await Ask(L("Verbindung nicht sicher", "Connection not secure"), Host(url) + "\n\n" + reason,
            L("Trotzdem öffnen", "Open anyway"), L("Zurück", "Go back"));
        e.Action = proceed && tab.Core != null ? CoreWebView2ServerCertificateErrorAction.AlwaysAllow : CoreWebView2ServerCertificateErrorAction.Default;
        deferral.Complete();
    }

    async void Login(Tab tab, CoreWebView2BasicAuthenticationRequestedEventArgs e)
    {
        var deferral = e.GetDeferral();
        var user = new TextBox { Header = L("Benutzername", "User name") };
        var password = new PasswordBox { Header = L("Passwort", "Password") };
        var form = new StackPanel { Spacing = 8, Children = { new TextBlock { Text = (WebUrl(e.Uri) is { } u ? Host(u) : e.Uri) + (e.Challenge.Length > 0 ? " · " + e.Challenge : ""), TextWrapping = TextWrapping.Wrap }, user, password } };
        if (tab == current && await Ask(L("Anmelden", "Sign in"), form, L("Anmelden", "Sign in"), L("Abbrechen", "Cancel")))
        {
            e.Response.UserName = user.Text;
            e.Response.Password = password.Password;
        }
        else e.Cancel = true;
        deferral.Complete();
    }

    /// <summary>Asked every time: a page alone must not fill the Downloads folder.</summary>
    async void Download(Tab tab, CoreWebView2DownloadStartingEventArgs e)
    {
        var deferral = e.GetDeferral();
        var name = Path.GetFileName(e.ResultFilePath);
        var from = WebUrl(e.DownloadOperation.Uri) is { } u ? Host(u) : "";
        e.Cancel = tab != current || !await Ask(L("Datei laden?", "Download file?"), name + "\n" + from, L("Laden", "Download"), L("Abbrechen", "Cancel"));
        deferral.Complete();
    }

    // Window chrome

    void Show(string text, Uri? offer = null, bool lasting = false) =>
        Show(text, offer == null ? null : L("Öffnen", "Open"), offer == null ? null : () => { if (current != null) Load(current, offer); }, lasting);

    void Show(string text, string? label, Action? action, bool lasting = false)
    {
        Notice.Message = text;
        noticeAction = action;
        NoticeAction.Content = label;
        NoticeAction.Visibility = action == null ? Visibility.Collapsed : Visibility.Visible;
        Notice.IsOpen = true;
        noticeTimer.Stop();
        if (!lasting) noticeTimer.Start();
    }

    void NoticeAction_Click(object sender, RoutedEventArgs e)
    {
        Notice.IsOpen = false;
        noticeAction?.Invoke();
    }

    void UpdateChrome()
    {
        var tab = current;
        if (tab == null) return;
        var core = tab.Core;
        BackButton.IsEnabled = core?.CanGoBack == true;
        ForwardButton.IsEnabled = core?.CanGoForward == true;
        var url = WebUrl(core?.Source) ?? tab.Requested;
        if (!editing) Address.Text = url?.AbsoluteUri ?? "";
        StarIcon.Glyph = url != null && library.IsBookmarked(url) ? "" : "";
        var filtered = Filtered(url);
        ShieldIcon.Opacity = filtered ? 1 : 0.4;
        BlockedText.Text = filtered && tab.Blocked > 0 ? tab.Blocked.ToString() : "";
        ToolTipService.SetToolTip(ShieldButton, blocker.Status);
    }

    void Back_Click(object sender, RoutedEventArgs e) => current?.Core?.GoBack();
    void Forward_Click(object sender, RoutedEventArgs e) => current?.Core?.GoForward();
    void Reload_Click(object sender, RoutedEventArgs e) => current?.Core?.Reload();

    void Star_Click(object sender, RoutedEventArgs e)
    {
        if (current?.Address is not { } url) return;
        var added = library.ToggleBookmark(url, current.Core?.DocumentTitle ?? "");
        Show(added ? L("Lesezeichen gesetzt", "Bookmarked") : L("Lesezeichen entfernt", "Bookmark removed"));
        UpdateChrome();
        ShowBookmarks();
        _ = FetchIcons();
    }

    void Shield_Opening(object sender, object e)
    {
        var url = current?.Address;
        ShieldStatus.Text = blocker.Status + (current?.Blocked > 0 ? "\n" + L("Auf dieser Seite blockiert: ", "Blocked on this page: ") + current.Blocked : "");
        ShieldSwitch.Header = url == null ? L("Werbeblocker", "Ad blocker") : L("Werbeblocker auf ", "Ad blocker on ") + Site(url);
        ShieldSwitch.IsEnabled = url != null;
        ShieldSwitch.IsOn = Filtered(url);
    }

    void ShieldSwitch_Toggled(object sender, RoutedEventArgs e)
    {
        if (current?.Address is not { } url || ShieldSwitch.IsOn == Filtered(url)) return;
        if (ShieldSwitch.IsOn) settings.UnfilteredSites.Remove(Site(url)); else settings.UnfilteredSites.Add(Site(url));
        settings.Save();
        Load(current, url);
    }

    void Address_GotFocus(object sender, RoutedEventArgs e) => editing = true;

    void Address_LostFocus(object sender, RoutedEventArgs e)
    {
        editing = false;
        UpdateChrome();
    }

    void Address_TextChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args)
    {
        if (args.Reason != AutoSuggestionBoxTextChangeReason.UserInput) return;
        sender.ItemsSource = library.Suggest(sender.Text).Select(p => new Suggestion(p)).ToList();
    }

    sealed record Suggestion(Page Page)
    {
        public override string ToString() => Page.Title.Length > 0 ? Page.Title + "  ·  " + Page.Url : Page.Url;
    }

    void Address_QuerySubmitted(AutoSuggestBox sender, AutoSuggestBoxQuerySubmittedEventArgs args)
    {
        sender.ItemsSource = null;
        editing = false;
        Open(args.ChosenSuggestion is Suggestion s ? s.Page.Url : args.QueryText);
    }

    void Menu_Opening(object sender, object e)
    {
        Menu.Items.Clear();
        MenuFlyoutItem Item(string text, string? glyph, Action action, string? keys = null)
        {
            var item = new MenuFlyoutItem { Text = text, KeyboardAcceleratorTextOverride = keys };
            if (glyph != null) item.Icon = new FontIcon { Glyph = glyph };
            item.Click += (_, _) => action();
            return item;
        }
        ToggleMenuFlyoutItem Toggle(string text, bool on, Action<bool> set)
        {
            var item = new ToggleMenuFlyoutItem { Text = text, IsChecked = on };
            item.Click += (_, _) =>
            {
                set(item.IsChecked);
                settings.Save();
                current?.Core?.Reload();
            };
            return item;
        }
        MenuFlyoutSubItem Pages(string text, string glyph, IEnumerable<Page> pages)
        {
            var sub = new MenuFlyoutSubItem { Text = text, Icon = new FontIcon { Glyph = glyph } };
            foreach (var page in pages.Take(30))
                sub.Items.Add(Item(page.Title.Length > 0 ? page.Title : page.Url, null, () => Open(page.Url)));
            if (sub.Items.Count == 0) sub.Items.Add(new MenuFlyoutItem { Text = L("Leer", "Empty"), IsEnabled = false });
            return sub;
        }

        Menu.Items.Add(Item(L("Neuer Tab", "New tab"), "", () => NewTab(null), "Strg+T"));
        Menu.Items.Add(Item(L("Neuer privater Tab", "New private tab"), "", () => NewTab(null, isPrivate: true), "Strg+Umschalt+N"));
        if (closed.Count > 0) Menu.Items.Add(Item(L("Geschlossenen Tab öffnen", "Reopen closed tab"), "", Reopen, "Strg+Umschalt+T"));
        Menu.Items.Add(new MenuFlyoutSeparator());
        Menu.Items.Add(Pages(L("Lesezeichen", "Bookmarks"), "", library.Bookmarks));
        var history = Pages(L("Verlauf", "History"), "", library.History);
        if (library.History.Count > 0)
        {
            history.Items.Add(new MenuFlyoutSeparator());
            history.Items.Add(Item(L("Verlauf löschen", "Clear history"), "", library.ClearHistory));
        }
        Menu.Items.Add(history);
        Menu.Items.Add(new MenuFlyoutSeparator());
        var engines = new MenuFlyoutSubItem { Text = L("Suchmaschine", "Search engine"), Icon = new FontIcon { Glyph = "" } };
        for (var i = 0; i < SearchEngines.Length; i++)
        {
            var index = i;
            var item = new RadioMenuFlyoutItem { Text = SearchEngines[i].Name, GroupName = "engine", IsChecked = settings.Engine == i };
            item.Click += (_, _) => { settings.Engine = index; settings.Save(); };
            engines.Items.Add(item);
        }
        Menu.Items.Add(engines);
        Menu.Items.Add(Toggle(L("Cookie-Banner ablehnen", "Reject cookie banners"), settings.RejectCookies, on => settings.RejectCookies = on));
        Menu.Items.Add(Toggle(L("Nur HTTPS", "HTTPS only"), settings.HttpsOnly, on => settings.HttpsOnly = on));
        Menu.Items.Add(Toggle(L("Dunkle Seiten", "Dark pages"), settings.DarkPages, on => settings.DarkPages = on));
        var bar = new ToggleMenuFlyoutItem { Text = L("Lesezeichenleiste", "Bookmarks bar"), IsChecked = settings.BookmarkBar, KeyboardAcceleratorTextOverride = "Strg+Umschalt+B" };
        bar.Click += (_, _) => ToggleBookmarkBar();
        Menu.Items.Add(bar);
        var gpu = new ToggleMenuFlyoutItem { Text = L("Hardwarebeschleunigung", "Hardware acceleration"), IsChecked = settings.HardwareAcceleration };
        gpu.Click += (_, _) =>
        {
            settings.HardwareAcceleration = gpu.IsChecked;
            settings.Save();
            Show(L("Gilt nach dem nächsten Start von PouBrowser", "Takes effect when PouBrowser starts again"), lasting: true);
        };
        Menu.Items.Add(gpu);
        if (current?.Core is { } core)
        {
            var mute = new ToggleMenuFlyoutItem { Text = L("Tab stumm", "Mute tab"), IsChecked = core.IsMuted };
            mute.Click += (_, _) => core.IsMuted = mute.IsChecked;
            Menu.Items.Add(mute);
        }
        Menu.Items.Add(new MenuFlyoutSeparator());
        Menu.Items.Add(Item(L("Filterlisten aktualisieren", "Update filter lists"), "", () => _ = blocker.Refresh(force: true)));
        if (current is { Core: not null } front) Menu.Items.Add(Item(L("Bild im Bild", "Picture in picture"), "", () => StartPip(front)));
        Menu.Items.Add(Item(L("Entwicklertools", "Developer tools"), "", () => current?.Core?.OpenDevToolsWindow(), "F12"));
    }

    void Reopen()
    {
        if (closed.Count == 0) return;
        var (url, isPrivate) = closed.Pop();
        if (WebUrl(url) is { } address) NewTab(address, isPrivate);
    }

    void AddShortcuts()
    {
        void Add(VirtualKey key, VirtualKeyModifiers modifiers, Action action)
        {
            var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
            accelerator.Invoked += (_, args) => { args.Handled = true; action(); };
            Root.KeyboardAccelerators.Add(accelerator);
        }
        const VirtualKeyModifiers ctrl = VirtualKeyModifiers.Control, shift = VirtualKeyModifiers.Shift;
        Add(VirtualKey.T, ctrl, () => NewTab(null));
        Add(VirtualKey.N, ctrl | shift, () => NewTab(null, isPrivate: true));
        Add(VirtualKey.T, ctrl | shift, Reopen);
        Add(VirtualKey.W, ctrl, () => { if (current != null) Close(current); });
        Add(VirtualKey.L, ctrl, () => { Address.Focus(FocusState.Keyboard); });
        Add(VirtualKey.D, ctrl, () => Star_Click(this, new RoutedEventArgs()));
        Add(VirtualKey.B, ctrl | shift, ToggleBookmarkBar);
        Add(VirtualKey.Tab, ctrl, () => Step(1));
        Add(VirtualKey.Tab, ctrl | shift, () => Step(-1));
        Root.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    void ToggleBookmarkBar()
    {
        settings.BookmarkBar = !settings.BookmarkBar;
        settings.Save();
        ShowBookmarks();
    }

    /// <summary>The bookmarks bar under the address bar: click opens here, Ctrl or middle click in a new tab.</summary>
    void ShowBookmarks()
    {
        BookmarkBar.PrimaryCommands.Clear();
        BookmarkBar.Visibility = settings.BookmarkBar && library.Bookmarks.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (BookmarkBar.Visibility == Visibility.Collapsed) return;
        // Oldest first, as in Chrome: a new bookmark goes to the end of the bar.
        foreach (var page in Enumerable.Reverse(library.Bookmarks))
        {
            if (WebUrl(page.Url) is not { } url) continue;
            var title = page.Title.Length > 0 ? page.Title : url.Host;
            var button = new AppBarButton
            {
                Label = title.Length > 24 ? title[..23] + "…" : title,
                Icon = File.Exists(IconFile(url.Host)) ? new ImageIcon { Source = CachedIcon(url.Host) } : new FontIcon { Glyph = "" },
            };
            ToolTipService.SetToolTip(button, title + Environment.NewLine + page.Url);
            void InNewTab() => NewTab(url, current?.Private ?? false, select: false, at: current == null ? null : tabs.IndexOf(current) + 1);
            button.Click += (_, _) =>
            {
                if ((GetAsyncKeyState(0x11) & 0x8000) != 0) InNewTab();
                else if (current != null) Load(current, url);
            };
            button.PointerPressed += (_, e) => { if (e.GetCurrentPoint(button).Properties.IsMiddleButtonPressed) { e.Handled = true; InNewTab(); } };
            var menu = new MenuFlyout();
            var open = new MenuFlyoutItem { Text = L("In neuem Tab öffnen", "Open in new tab") };
            open.Click += (_, _) => InNewTab();
            var remove = new MenuFlyoutItem { Text = L("Entfernen", "Remove"), Icon = new FontIcon { Glyph = "" } };
            remove.Click += (_, _) =>
            {
                library.RemoveBookmark(page.Url);
                ShowBookmarks();
                UpdateChrome();
            };
            menu.Items.Add(open);
            menu.Items.Add(remove);
            button.ContextFlyout = menu;
            BookmarkBar.PrimaryCommands.Add(button);
        }
    }

    static string IconFile(string host) =>
        Path.Combine(App.DataFolder, "icons", (host.StartsWith("www.", StringComparison.Ordinal) ? host[4..] : host) + ".img");

    static BitmapImage CachedIcon(string host) =>
        new(new Uri(IconFile(host))) { CreateOptions = BitmapCreateOptions.IgnoreImageCache, DecodePixelWidth = 32 };

    async Task SaveIcon(string host, byte[] bytes)
    {
        var file = IconFile(host);
        var fresh = !File.Exists(file);
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        await File.WriteAllBytesAsync(file, bytes);
        if (fresh && library.Bookmarks.Any(b => WebUrl(b.Url) is { } u && IconFile(u.Host) == file)) ShowBookmarks();
    }

    /// <summary>Bookmarks whose site was not visited since: the site's own /favicon.ico, asked once without cookies.</summary>
    async Task FetchIcons()
    {
        var missing = library.Bookmarks.Select(b => WebUrl(b.Url)).OfType<Uri>()
            .Where(u => !File.Exists(IconFile(u.Host))).DistinctBy(u => IconFile(u.Host)).ToList();
        if (missing.Count == 0) return;
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(10), MaxResponseContentBufferSize = 1024 * 1024 };
        var found = false;
        foreach (var url in missing)
        {
            try
            {
                using var response = await http.GetAsync("https://" + url.IdnHost + "/favicon.ico");
                if (!response.IsSuccessStatusCode || response.Content.Headers.ContentType?.MediaType?.StartsWith("image/", StringComparison.Ordinal) != true) continue;
                var file = IconFile(url.Host);
                Directory.CreateDirectory(Path.GetDirectoryName(file)!);
                await File.WriteAllBytesAsync(file, await response.Content.ReadAsByteArrayAsync());
                found = true;
            }
            catch (Exception e) when (e is HttpRequestException or TaskCanceledException or IOException) { }
        }
        if (found) ShowBookmarks();
    }

    /// <summary>PouBrowser was started again: its address opens as a tab here, else the window just comes forward.</summary>
    public void Reopened(string commandLine)
    {
        var link = commandLine.Split(' ', StringSplitOptions.RemoveEmptyEntries).Select(part => WebUrl(part.Trim('"'))).LastOrDefault(u => u != null);
        if (link != null) NewTab(link);
        AppWindow.Show();
        Activate();
    }

    void Step(int by)
    {
        if (current == null || tabs.Count < 2) return;
        Tabs.SelectedItem = tabs[(tabs.IndexOf(current) + by + tabs.Count) % tabs.Count].Item;
    }
}
