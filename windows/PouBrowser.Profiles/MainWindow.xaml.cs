using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Threading.Tasks;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.Web.WebView2.Core;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;

namespace PouBrowser;

public sealed partial class MainWindow : Window
{
    private readonly App app;
    private readonly BrowserProfile profile;
    private readonly BrowserBookmarks bookmarks;
    private readonly BrowserHistory? history;
    private readonly BrowserSession? session;
    private readonly BrowserSearchSettings search;
    private readonly BrowserHttpsMode httpsMode;
    private readonly bool isPrivate;
    private BrowserTab? lastSelectedRegularTab;
    private Task? reopeningClosedTab;
    private bool historyErrorShown;
    private bool closingForHistory;
    private bool keepOpenForLaunch;

    internal MainWindow(App app, BrowserProfile profile, bool isPrivate, bool restoreSession, Uri? initialAddress,
        bool recoveredLaunch)
    {
        this.app = app;
        this.profile = profile;
        bookmarks = app.BookmarksFor(profile);
        history = isPrivate ? null : app.HistoryFor(profile);
        session = isPrivate ? null : app.SessionFor(profile);
        search = app.SearchFor(profile);
        this.isPrivate = isPrivate;
        var profileHttpsMode = app.HttpsModeFor(profile);
        httpsMode = isPrivate ? profileHttpsMode.ForPrivateWindow() : profileHttpsMode;
        InitializeComponent();
        if (isPrivate)
        {
            Title += " (Private)";
            HistoryButton.Visibility = Visibility.Collapsed;
            ExtensionsItem.Visibility = Visibility.Collapsed;
            ReopenClosedTabItem.Visibility = Visibility.Collapsed;
            SearchEngineItem.Visibility = Visibility.Collapsed;
            SharedTabsMenu.Visibility = Visibility.Collapsed;
            DownloadFolderItem.IsEnabled = false;
        }
        if (profile != BrowserProfile.Default) Title += $" — {profile.Name}";
        AppWindow.Closing += WaitForHistoryBeforeClosing;
        Closed += (_, _) =>
        {
            SaveSession();
            foreach (BrowserTab tab in Tabs.TabItems) tab.Close();
        };
        if (restoreSession && session?.Load() is { } saved)
        {
            foreach (var address in saved.Tabs)
                AddTab(initialAddress: address is null ? null : BrowserAddress.WebUrl(address), select: false);
            lastSelectedRegularTab = (BrowserTab)Tabs.TabItems[saved.Selected];
            Tabs.SelectedItem = lastSelectedRegularTab;
            // A closing process may have saved the new tab before its acknowledgement reached the sender.
            if (recoveredLaunch && initialAddress is not null && lastSelectedRegularTab.SessionAddress is { } savedTarget &&
                (string.Equals(savedTarget, initialAddress.OriginalString, StringComparison.Ordinal) ||
                 string.Equals(savedTarget, BrowserGetTarget(initialAddress), StringComparison.Ordinal)))
                initialAddress = null;
        }
        if (initialAddress is not null || Tabs.TabItems.Count == 0) AddTab(initialAddress: initialAddress);
    }

    private BrowserTab? SelectedTab => Tabs.SelectedItem as BrowserTab;

    internal bool IsRegularWindowFor(BrowserProfile target) => !isPrivate && profile.Id == target.Id;

    internal bool AcceptLaunch(Uri? address)
    {
        if (isPrivate) return false;
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } minimized)
            minimized.Restore();
        Activate();
        if (closingForHistory) keepOpenForLaunch = true;
        if (address is not null) AddTab(initialAddress: address);
        return true;
    }

    private async void WaitForHistoryBeforeClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (closingForHistory)
        {
            args.Cancel = true;
            return;
        }

        var pending = history?.DrainAsync();
        if (reopeningClosedTab is { IsCompleted: false } reopening)
            pending = pending is null ? reopening : Task.WhenAll(pending, reopening);
        if (pending is null || pending.IsCompleted) return;
        args.Cancel = true;
        closingForHistory = true;
        try
        {
            await Task.Yield();
            await pending;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            // The browser reports history errors while open. A storage failure must not trap the window.
        }
        finally
        {
            closingForHistory = false;
            if (keepOpenForLaunch)
            {
                keepOpenForLaunch = false;
            }
            else
            {
                AppWindow.Closing -= WaitForHistoryBeforeClosing;
                Close();
            }
        }
    }

    private void SaveSession()
    {
        if (session is null) return;
        var tabs = Tabs.TabItems.OfType<BrowserTab>().Where(tab => !tab.IsPopup && !tab.Closed).ToArray();
        var selected = Array.IndexOf(tabs, lastSelectedRegularTab);
        try
        {
            session.Save(new BrowserSessionSnapshot(tabs.Select(tab => tab.SessionAddress).ToArray(), selected));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            System.Diagnostics.Debug.WriteLine("Could not save this profile's tabs.");
        }
    }

    private BrowserTab AddTab(bool isPopup = false, Uri? initialAddress = null, bool select = true)
    {
        var tab = new BrowserTab(isPopup, initialAddress);
        tab.View.Loaded += async (_, _) =>
        {
            if (tab.Started || tab.Closed) return;
            tab.Started = true;
            CoreWebView2? ready = null;
            try
            {
                var environment = await app.GetWebEnvironmentAsync(isPrivate);
                if (tab.Closed) return;
                var webViewProfile = profile.WebViewProfileName(isPrivate);
                if (webViewProfile is not null)
                {
                    var options = environment.CreateCoreWebView2ControllerOptions();
                    options.ProfileName = webViewProfile;
                    options.IsInPrivateModeEnabled = isPrivate;
                    await tab.View.EnsureCoreWebView2Async(environment, options);
                }
                else
                {
                    await tab.View.EnsureCoreWebView2Async(environment);
                }
                if (tab.Closed) return;

                var core = tab.View.CoreWebView2;
                if (core.Profile.IsInPrivateModeEnabled != isPrivate ||
                    (webViewProfile is not null &&
                     !string.Equals(core.Profile.ProfileName, webViewProfile, StringComparison.OrdinalIgnoreCase)))
                {
                    tab.View.Close();
                    tab.ShowStatus("WebView2 did not open the requested browser profile.");
                    return;
                }
                await app.RequestBlocker.Ready;
                if (tab.Closed) return;
                Configure(tab, core);
                if (isPopup)
                    core.WindowCloseRequested += (_, _) => CloseTab(tab);
                else
                {
                    ConfigureRequestFilter(tab, core);
                    tab.Core = core;
                    tab.ObserveAudio(core);
                    if (tab.SessionAddress is { } text && BrowserAddress.WebUrl(text) is { } address)
                        NavigateFromBrowser(tab, address);
                    else OpenStartPage(tab);
                }
                ready = core;
            }
            catch (Exception error)
            {
                if (!tab.Closed)
                    tab.ShowStatus($"Could not start WebView2 (0x{error.HResult:X8}). Close this tab and try again.");
            }
            finally
            {
                tab.Initialization.TrySetResult(ready);
                if (!tab.Closed && SelectedTab == tab)
                {
                    RefreshButtons();
                    if (tab.Core is not null && initialAddress is null)
                        (tab.StartPageAddress ?? Address).Focus(FocusState.Programmatic);
                }
            }
        };
        Tabs.TabItems.Add(tab);
        if (select) Tabs.SelectedItem = tab;
        return tab;
    }

    private void Configure(BrowserTab tab, CoreWebView2 core)
    {
        core.Settings.AreHostObjectsAllowed = false;
        core.Settings.IsWebMessageEnabled = false;
        core.Settings.IsPasswordAutosaveEnabled = false;
        core.Settings.IsGeneralAutofillEnabled = false;
        if (isPrivate)
            core.PermissionRequested += (_, args) => args.SavesInProfile = false;

        ulong? latestNavigation = null;
        Uri? latestTarget = null;
        core.NavigationStarting += (_, args) =>
        {
            var destination = BrowserAddress.WebUrl(args.Uri);
            var insecure = httpsMode.Enabled && BrowserAddress.IsInsecureNavigation(args.Uri);
            args.Cancel = insecure || (destination is null && args.Uri != "about:blank");
            if (!args.Cancel)
            {
                if (args.Uri != "about:blank") tab.ShowWebPage();
                latestNavigation = args.NavigationId;
                latestTarget = BrowserAddress.ExternalWebUrl(args.Uri);
                tab.ConnectionDocument = null;
                tab.PermissionDocument = null;
                if (SelectedTab == tab) RefreshButtons();
            }
            else if (latestNavigation == args.NavigationId) latestNavigation = null;
            tab.ShowStatus(insecure ? HttpsRequiredMessage : args.Cancel ? "This address cannot open in PouBrowser." : "");
        };
        core.LaunchingExternalUriScheme += (_, args) => args.Cancel = true;
        core.ServerCertificateErrorDetected += (_, args) => args.Action = CoreWebView2ServerCertificateErrorAction.Cancel;
        core.NewWindowRequested += async (_, args) => await OpenPopupAsync(tab, args);
        core.ContextMenuRequested += (_, args) => AddOpenLinkCommand(tab, core, args);
        core.DocumentTitleChanged += (_, _) =>
            tab.Header = string.IsNullOrWhiteSpace(core.DocumentTitle) ? "New tab" : core.DocumentTitle;
        core.SourceChanged += (_, _) =>
        {
            if (session is not null && !tab.IsPopup && !tab.Closed)
                tab.SessionAddress = BrowserAddress.SessionAddress(core.Source);
            if (SelectedTab == tab) RefreshToolbar();
        };
        core.HistoryChanged += (_, _) =>
        {
            if (SelectedTab == tab) RefreshButtons();
        };
        core.NavigationCompleted += async (_, args) =>
        {
            if (tab.Closed || latestNavigation != args.NavigationId) return;
            var certificateIssue = args.IsSuccess ? null : CertificateIssue(args.WebErrorStatus);
            if (args.IsSuccess && BrowserAddress.ExternalWebUrl(core.Source) is { } source)
                tab.ConnectionDocument = new SiteConnectionDocument(source, null);
            else if (certificateIssue is not null && latestTarget is { Scheme: "https" } failed)
            {
                tab.ConnectionDocument = new SiteConnectionDocument(failed, certificateIssue);
                tab.ShowStatus("Certificate error. The connection was blocked.");
            }
            else if (!args.IsSuccess && args.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled)
                tab.ShowStatus($"Page could not load ({args.WebErrorStatus}).");

            if (!isPrivate && args.IsSuccess && args.HttpStatusCode < 400 &&
                BrowserAddress.PermissionOrigin(core.Source) is { } origin)
            {
                tab.PermissionDocument = new SitePermissionDocument(origin);
            }
            if (SelectedTab == tab) RefreshButtons();

            if (history is not null && !tab.IsPopup && !closingForHistory && args.IsSuccess && args.HttpStatusCode < 400)
            {
                try
                {
                    await history.RecordAsync(core.Source, core.DocumentTitle, DateTimeOffset.UtcNow);
                    historyErrorShown = false;
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
                {
                    if (!tab.Closed && !historyErrorShown)
                    {
                        tab.ShowStatus("Could not save this visit to history.");
                        historyErrorShown = true;
                    }
                }
            }
        };
    }

    private void ConfigureRequestFilter(BrowserTab tab, CoreWebView2 core)
    {
        core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All,
            CoreWebView2WebResourceRequestSourceKinds.Document);
        core.WebResourceRequested += (_, args) =>
        {
            if (tab.Closed) return;
            if (args.ResourceContext == CoreWebView2WebResourceContext.Document)
            {
                // WebView2 may start a GET while NavigationStarting is still being handled.
                if (httpsMode.Enabled && BrowserAddress.IsInsecureNavigation(args.Request.Uri))
                {
                    args.Response = core.Environment.CreateWebResourceResponse(null, 403, "HTTPS required", "Cache-Control: no-store");
                }
                return;
            }

            if (!tab.BlockAds || BrowserPolicy.WebUrl(core.Source) is not { } page ||
                BrowserPolicy.WebUrl(args.Request.Uri) is not { } url) return;

            var headers = args.Request.Headers;
            var referer = headers.Contains("Referer") ? headers.GetHeader("Referer") : null;
            if (app.RequestBlocker.Blocks(url, page, referer, args.ResourceContext, cachePage: !isPrivate))
                args.Response = core.Environment.CreateWebResourceResponse(null, 403, "Blocked by PouBrowser", "Cache-Control: no-store");
        };
    }

    private async Task OpenPopupAsync(BrowserTab opener, CoreWebView2NewWindowRequestedEventArgs args)
    {
        args.Handled = true;
        if (opener.Closed || !args.IsUserInitiated) return;
        if (args.Uri != "about:blank")
        {
            if (BrowserAddress.WebUrl(args.Uri) is null) return;
            if (httpsMode.Enabled && BrowserAddress.IsInsecureNavigation(args.Uri))
            {
                opener.ShowStatus(HttpsRequiredMessage);
                return;
            }
        }

        var deferral = args.GetDeferral();
        BrowserTab? popup = null;
        var attached = false;
        try
        {
            popup = AddTab(isPopup: true);
            var core = await popup.Initialization.Task.WaitAsync(TimeSpan.FromSeconds(10));
            if (opener.Closed || popup.Closed) return;
            if (core is null)
            {
                opener.ShowStatus("The popup could not be opened.");
                return;
            }

            // Let WebView2 perform the original navigation and preserve the opener.
            args.NewWindow = core;
            ConfigureRequestFilter(popup, core);
            popup.Core = core;
            popup.ObserveAudio(core);
            attached = true;
            if (SelectedTab == popup) RefreshToolbar();
        }
        catch (Exception error) when (error is COMException or TimeoutException or InvalidOperationException)
        {
            if (!opener.Closed) opener.ShowStatus("The popup could not be opened.");
        }
        finally
        {
            try
            {
                deferral.Complete();
            }
            catch (Exception error) when (error is COMException or InvalidOperationException)
            {
                attached = false;
                if (!opener.Closed) opener.ShowStatus("The popup could not be opened.");
            }

            if (!attached && popup is not null) CloseTab(popup);
        }
    }

    private void RefreshToolbar()
    {
        printContextVersion++;
        var source = SelectedTab?.Core?.Source;
        Address.Text = source is null || source == "about:blank" ? "" : source;
        RefreshButtons();
    }

    private void RefreshButtons()
    {
        var core = SelectedTab?.Core;
        Back.IsEnabled = core?.CanGoBack == true;
        Forward.IsEnabled = core?.CanGoForward == true;
        Reload.IsEnabled = core is not null;
        RefreshSiteInfo();
        Go.IsEnabled = core is not null;
        DownloadsButton.IsEnabled = core is not null;
        BlockAdsInTabItem.IsEnabled = core is not null;
        BlockAdsInTabItem.IsChecked = SelectedTab?.BlockAds == true;
        PrivacyMenu.IsEnabled = !isPrivate && core is not null;
        ExtensionsItem.IsEnabled = !isPrivate && core is not null && SelectedTab?.IsPopup == false;
        FindOnPageItem.IsEnabled = core is not null;
        PrintPageItem.IsEnabled = CanPrintPage;
        SavePdfItem.IsEnabled = CanPrintPage;
        DeveloperToolsItem.IsEnabled = core is not null;
        Address.IsEnabled = core is not null;
        Address.PlaceholderText = core is not null ? "Search or enter an address" : "Address";
    }

    private void Navigate()
    {
        if (SelectedTab is { } tab) Navigate(tab, Address.Text);
    }

    private void Navigate(BrowserTab tab, string text)
    {
        if (tab.Core is null) return;
        Uri? destination;
        try
        {
            destination = search.Destination(text);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            tab.ShowStatus("Could not read the search engine for this profile.");
            return;
        }
        if (destination is null)
        {
            tab.ShowStatus("Enter an HTTP or HTTPS address, or a search query.");
            return;
        }

        OpenAddress(tab, destination);
    }

    private void OpenAddress(BrowserTab tab, Uri address)
    {
        if (NavigateFromBrowser(tab, address)) tab.View.Focus(FocusState.Programmatic);
    }

    private bool NavigateFromBrowser(BrowserTab tab, Uri address)
    {
        if (tab.Core is not { } core) return false;
        if (BrowserGetTarget(address) is not { } target)
        {
            tab.ShowStatus(HttpsRequiredMessage);
            return false;
        }

        core.Navigate(target);
        if (session is not null && !tab.IsPopup) tab.SessionAddress = target;
        tab.ShowWebPage();
        return true;
    }

    private string? BrowserGetTarget(Uri address)
    {
        var destination = httpsMode.Enabled ? BrowserAddress.UseHttpsForGet(address) : address;
        if (httpsMode.Enabled && BrowserAddress.IsInsecureNavigation(destination.OriginalString)) return null;
        return BrowserAddress.SessionAddress(destination.OriginalString) ?? destination.AbsoluteUri;
    }

    private void AddressKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != VirtualKey.Enter) return;
        args.Handled = true;
        Navigate();
    }

    private void GoToAddress(object sender, RoutedEventArgs args) => Navigate();

    private async void OpenHistory(object sender, RoutedEventArgs args)
    {
        if (history is null || closingForHistory) return;
        try
        {
            var list = new ListView { MaxHeight = 340 };
            var message = new TextBlock { TextWrapping = TextWrapping.Wrap };
            try
            {
                foreach (var visit in await history.ListAsync())
                {
                    var item = new StackPanel();
                    item.Children.Add(new TextBlock { Text = visit.Title, TextTrimming = TextTrimming.CharacterEllipsis });
                    item.Children.Add(new TextBlock { Text = visit.Address, TextTrimming = TextTrimming.CharacterEllipsis });
                    item.Children.Add(new TextBlock { Text = visit.VisitedAt.ToLocalTime().ToString("g") });
                    list.Items.Add(new ListViewItem { Content = item, Tag = visit });
                }
                if (list.Items.Count == 0) message.Text = "No visits in this profile.";
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException or JsonException)
            {
                message.Text = "Could not read the history for this profile.";
            }

            if (Tabs.XamlRoot is not { } xamlRoot) return;
            var dialog = new ContentDialog
            {
                XamlRoot = xamlRoot, Title = "History",
                Content = new StackPanel { Spacing = 8, Children = { message, list } },
                PrimaryButtonText = "Open in new tab", SecondaryButtonText = "Clear history…", CloseButtonText = "Close",
                IsPrimaryButtonEnabled = false,
            };
            list.SelectionChanged += (_, _) => dialog.IsPrimaryButtonEnabled = list.SelectedItem is not null;

            var choice = await dialog.ShowAsync();
            if (choice == ContentDialogResult.Primary && list.SelectedItem is ListViewItem { Tag: BrowserVisit selected } &&
                BrowserAddress.WebUrl(selected.Address) is { } address)
            {
                AddTab(initialAddress: address);
            }
            else if (choice == ContentDialogResult.Secondary && Tabs.XamlRoot is { } confirmationRoot)
            {
                var ranges = new (string Label, TimeSpan? Age)[]
                {
                    ("Last hour", TimeSpan.FromHours(1)),
                    ("Last 24 hours", TimeSpan.FromDays(1)),
                    ("Last 7 days", TimeSpan.FromDays(7)),
                    ("All time", null),
                };
                var range = new ComboBox
                {
                    Header = "Time range",
                    ItemsSource = Array.ConvertAll(ranges, item => item.Label),
                    SelectedIndex = 0,
                };
                var confirmation = new ContentDialog
                {
                    XamlRoot = confirmationRoot, Title = "Clear browsing history?",
                    Content = new StackPanel
                    {
                        Spacing = 8,
                        Children = { new TextBlock { Text = "Remove saved visits and closed tabs for this profile." }, range },
                    },
                    PrimaryButtonText = "Clear history", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
                };
                if (await confirmation.ShowAsync() == ContentDialogResult.Primary && !closingForHistory &&
                    range.SelectedIndex >= 0)
                {
                    var age = ranges[range.SelectedIndex].Age;
                    await history.ClearAsync(age is { } duration ? DateTimeOffset.UtcNow - duration : null);
                    app.RefreshStartPages(profile);
                    SelectedTab?.ShowStatus("History cleared.", InfoBarSeverity.Informational);
                }
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or COMException or
            InvalidOperationException or InvalidDataException or JsonException)
        {
            SelectedTab?.ShowStatus("Could not open or clear history.");
        }
    }

    private void BookmarkPage(object sender, RoutedEventArgs args)
    {
        var tab = SelectedTab;
        if (tab is null) return;
        if (tab.Core is not { } core || BrowserAddress.WebUrl(core.Source) is not { } address)
        {
            tab.ShowStatus("Open a web page before adding a bookmark.");
            return;
        }

        try
        {
            var added = bookmarks.Add(address.AbsoluteUri, core.DocumentTitle);
            if (added) app.RefreshStartPages(profile);
            tab.ShowStatus(added ? "Bookmark added." : "This page is already bookmarked.", InfoBarSeverity.Informational);
        }
        catch (InvalidDataException)
        {
            tab.ShowStatus("The saved bookmark is unreadable. Use Remove this page's bookmark, then add it again.");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            tab.ShowStatus("Could not save this bookmark.");
        }
    }

    private void RemovePageBookmark(object sender, RoutedEventArgs args)
    {
        var tab = SelectedTab;
        if (tab is null) return;
        if (tab.Core is not { } core || BrowserAddress.WebUrl(core.Source) is not { } address)
        {
            tab.ShowStatus("Open a bookmarked page first.");
            return;
        }

        try
        {
            var removed = bookmarks.Remove(address.AbsoluteUri);
            if (removed) app.RefreshStartPages(profile);
            tab.ShowStatus(removed ? "Bookmark removed." : "This page is not bookmarked.", InfoBarSeverity.Informational);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            tab.ShowStatus("Could not remove this bookmark.");
        }
    }

    private async void OpenBookmarks(SplitButton sender, SplitButtonClickEventArgs args)
    {
        try
        {
            var list = new ListView { MaxHeight = 340 };
            var message = new TextBlock { TextWrapping = TextWrapping.Wrap };
            var edit = new Button { Content = "Edit selected bookmark…", IsEnabled = false };
            BrowserBookmark? editing = null;
            var dialog = new ContentDialog
            {
                XamlRoot = Tabs.XamlRoot, Title = "Bookmarks",
                Content = new StackPanel { Spacing = 8, Children = { message, list, edit } },
                PrimaryButtonText = "Open in new tab", SecondaryButtonText = "Remove", CloseButtonText = "Close",
                IsPrimaryButtonEnabled = false, IsSecondaryButtonEnabled = false,
                DefaultButton = ContentDialogButton.Primary,
            };

            void LoadBookmarks()
            {
                list.Items.Clear();
                foreach (var bookmark in bookmarks.List())
                {
                    var item = new StackPanel();
                    if (bookmark.FolderPath is { Length: > 0 } path)
                        item.Children.Add(new TextBlock
                        {
                            Text = string.Join(" / ", path), TextTrimming = TextTrimming.CharacterEllipsis,
                        });
                    item.Children.Add(new TextBlock { Text = bookmark.Title, TextTrimming = TextTrimming.CharacterEllipsis });
                    item.Children.Add(new TextBlock { Text = bookmark.Address, TextTrimming = TextTrimming.CharacterEllipsis });
                    list.Items.Add(new ListViewItem { Content = item, Tag = bookmark });
                }
                message.Text = list.Items.Count == 0 ? "No bookmarks in this profile." : "";
            }

            list.SelectionChanged += (_, _) =>
            {
                dialog.IsPrimaryButtonEnabled = list.SelectedItem is not null;
                dialog.IsSecondaryButtonEnabled = list.SelectedItem is not null;
                edit.IsEnabled = list.SelectedItem is not null;
            };
            edit.Click += (_, _) =>
            {
                if (list.SelectedItem is not ListViewItem { Tag: BrowserBookmark bookmark }) return;
                editing = bookmark;
                dialog.Hide();
            };
            dialog.SecondaryButtonClick += (_, click) =>
            {
                click.Cancel = true;
                if (list.SelectedItem is not ListViewItem { Tag: BrowserBookmark bookmark }) return;
                try
                {
                    if (bookmarks.Remove(bookmark.Address)) app.RefreshStartPages(profile);
                    LoadBookmarks();
                }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException)
                {
                    message.Text = "Could not remove this bookmark.";
                }
            };

            LoadBookmarks();
            var outcome = await dialog.ShowAsync();
            if (editing is not null)
                await EditBookmarkAsync(editing);
            else if (outcome == ContentDialogResult.Primary &&
                list.SelectedItem is ListViewItem { Tag: BrowserBookmark selected } &&
                BrowserAddress.WebUrl(selected.Address) is { } address)
                AddTab(initialAddress: address);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or COMException or InvalidOperationException)
        {
            SelectedTab?.ShowStatus("Could not open bookmarks.");
        }
    }

    private void OpenWindow(SplitButton sender, SplitButtonClickEventArgs args) => app.OpenWindow(profile, isPrivate);
    private void OpenRegularWindow(object sender, RoutedEventArgs args) => app.OpenWindow(profile);
    private void OpenPrivateWindow(object sender, RoutedEventArgs args) => app.OpenWindow(profile, isPrivate: true);

    private async void OpenProfile(object sender, RoutedEventArgs args)
    {
        try
        {
            var profiles = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch, Header = "Browser profile" };
            foreach (var choice in app.Profiles.List())
                profiles.Items.Add(new ComboBoxItem { Content = choice.Name, Tag = choice });
            profiles.SelectedIndex = 0;

            var dialog = new ContentDialog
            {
                XamlRoot = Tabs.XamlRoot, Title = "Open browser profile", Content = profiles,
                PrimaryButtonText = "Open", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary,
            };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary &&
                profiles.SelectedItem is ComboBoxItem { Tag: BrowserProfile choiceProfile })
                app.OpenWindow(choiceProfile, isPrivate, restoreSession: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or COMException or InvalidOperationException)
        {
            SelectedTab?.ShowStatus("Could not open browser profiles.");
        }
    }

    private async void CreateProfile(object sender, RoutedEventArgs args)
    {
        var name = new TextBox { Header = "Profile name", MaxLength = 64 };
        var status = new TextBlock { TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
        var form = new StackPanel { Spacing = 8, Children = { name, status } };
        var dialog = new ContentDialog
        {
            XamlRoot = Tabs.XamlRoot, Title = "Create browser profile", Content = form,
            PrimaryButtonText = "Create", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary,
        };

        BrowserProfile? created = null;
        dialog.PrimaryButtonClick += (_, click) =>
        {
            try
            {
                created = app.Profiles.Create(name.Text);
            }
            catch (Exception error) when (error is ArgumentException or InvalidOperationException or IOException or UnauthorizedAccessException)
            {
                status.Text = error is ArgumentException or InvalidOperationException ? error.Message : "Could not save the browser profile.";
                status.Visibility = Visibility.Visible;
                click.Cancel = true;
            }
        };

        try
        {
            if (await dialog.ShowAsync() == ContentDialogResult.Primary && created is not null)
                app.OpenWindow(created, isPrivate);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException)
        {
            SelectedTab?.ShowStatus("Could not open the profile editor.");
        }
    }

    private void AddTabClicked(TabView sender, object args) => AddTab();
    private void SelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        foreach (var removed in args.RemovedItems)
        {
            if (removed is BrowserTab tab) CloseDownloads(tab);
        }
        if (SelectedTab is { IsPopup: false } regular) lastSelectedRegularTab = regular;
        RefreshToolbar();
    }

    private void GoBack(object sender, RoutedEventArgs args)
    {
        if (SelectedTab?.Core is { CanGoBack: true } core) core.GoBack();
    }

    private void GoForward(object sender, RoutedEventArgs args)
    {
        if (SelectedTab?.Core is { CanGoForward: true } core) core.GoForward();
    }

    private void ToggleAdBlockingInTab(object sender, RoutedEventArgs args)
    {
        if (SelectedTab is { Core: not null } tab)
            tab.BlockAds = BlockAdsInTabItem.IsChecked;
    }

    private void ReloadPage(object sender, RoutedEventArgs args) => SelectedTab?.Core?.Reload();

    private void TabCloseRequested(TabView sender, TabViewTabCloseRequestedEventArgs args)
    {
        if (args.Tab is BrowserTab tab) CloseTab(tab);
    }

    private void CloseTab(BrowserTab tab)
    {
        if (tab.Closed || !Tabs.TabItems.Contains(tab)) return;
        if (!tab.IsPopup && !closingForHistory && history is { } profileHistory)
            _ = RememberClosedTabAsync(profileHistory, tab.SessionAddress);
        if (Tabs.TabItems.Count == 1) AddTab();
        Tabs.TabItems.Remove(tab);
        tab.Close();
    }

    private static async Task RememberClosedTabAsync(BrowserHistory profileHistory, string? address)
    {
        try
        {
            await profileHistory.RecordClosedTabAsync(address, DateTimeOffset.UtcNow);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException or JsonException)
        {
            System.Diagnostics.Debug.WriteLine("Could not save this closed tab.");
        }
    }

    private void ReopenClosedTabClicked(object sender, RoutedEventArgs args) => RequestReopenClosedTab();

    private void ReopenClosedTabInvoked(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args) =>
        args.Handled = RequestReopenClosedTab();

    private bool RequestReopenClosedTab()
    {
        if (history is not { } profileHistory || closingForHistory) return false;
        reopeningClosedTab = ReopenClosedTabAsync(profileHistory, reopeningClosedTab);
        return true;
    }

    private async Task ReopenClosedTabAsync(BrowserHistory profileHistory, Task? previous)
    {
        try
        {
            if (previous is not null) await previous;
            if (await profileHistory.TakeClosedTabAsync() is { } address)
                AddTab(initialAddress: address);
            else
                SelectedTab?.ShowStatus("No closed web tabs in this profile.", InfoBarSeverity.Informational);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException or JsonException or
            COMException or InvalidOperationException)
        {
            SelectedTab?.ShowStatus("Could not reopen a closed tab.");
        }
    }

    private sealed class BrowserTab : TabViewItem
    {
        private readonly MenuFlyoutItem muteItem = new() { Text = "Mute tab", IsEnabled = false };
        private readonly InfoBar status = new() { IsClosable = true, Severity = InfoBarSeverity.Warning };
        private readonly Grid content = new();
        private ScrollViewer? startPage;

        internal WebView2 View { get; } = new();
        internal TextBox? StartPageAddress { get; private set; }
        internal ContentControl? StartPageShortcuts { get; private set; }
        internal TaskCompletionSource<CoreWebView2?> Initialization { get; } =
            new(TaskCreationOptions.RunContinuationsAsynchronously);
        internal CoreWebView2? Core { get; set; }
        internal bool IsPopup { get; }
        internal bool BlockAds { get; set; } = true;
        internal string? SessionAddress { get; set; }
        internal SitePermissionDocument? PermissionDocument { get; set; }
        internal SiteConnectionDocument? ConnectionDocument { get; set; }
        internal bool Started { get; set; }
        internal bool Closed { get; private set; }

        internal BrowserTab(bool isPopup, Uri? initialAddress)
        {
            IsPopup = isPopup;
            SessionAddress = BrowserAddress.SessionAddress(initialAddress?.OriginalString);
            Header = initialAddress?.Host ?? "New tab";
            var tabMenu = new MenuFlyout { Items = { muteItem } };
            if (!isPopup)
            {
                var copyLink = new MenuFlyoutItem { Text = "Copy clean page link" };
                copyLink.Click += CopyCleanPageLink;
                tabMenu.Opening += (_, _) => copyLink.IsEnabled = !Closed && Core is not null && StartPageAddress is null;
                tabMenu.Items.Add(copyLink);
            }
            ContextFlyout = tabMenu;
            muteItem.Click += ToggleMute;
            content.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            content.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Grid.SetRow(View, 1);
            content.Children.Add(status);
            content.Children.Add(View);
            Content = content;
        }

        private void CopyCleanPageLink(object sender, RoutedEventArgs args)
        {
            if (Closed || IsPopup || Core is not { } core) return;
            try
            {
                var source = core.Source;
                if (BrowserAddress.CleanPageLink(source) is not { } cleanLink) return;
                var content = new DataPackage();
                content.SetText(cleanLink);
                var options = new ClipboardContentOptions { IsAllowedInHistory = false, IsRoamable = false };
                if (!Clipboard.SetContentWithOptions(content, options))
                {
                    ShowStatus("Could not copy the page link.");
                    return;
                }
                ShowStatus(cleanLink == source ? "Page link copied." : "Clean page link copied.", InfoBarSeverity.Informational);
            }
            catch (Exception error) when (error is COMException or InvalidOperationException or UnauthorizedAccessException)
            {
                ShowStatus("Could not copy the page link.");
            }
        }

        internal void ObserveAudio(CoreWebView2 core)
        {
            try
            {
                core.IsMutedChanged += (_, _) => RefreshAudioIndicator();
                core.IsDocumentPlayingAudioChanged += (_, _) => RefreshAudioIndicator();
                RefreshAudioIndicator();
            }
            catch (Exception error) when (error is COMException or InvalidOperationException or NotSupportedException)
            {
                muteItem.IsEnabled = false;
            }
        }

        private void ToggleMute(object sender, RoutedEventArgs args)
        {
            if (Closed || Core is not { } core) return;
            try
            {
                core.IsMuted = !core.IsMuted;
                RefreshAudioIndicator();
            }
            catch (Exception error) when (error is COMException or InvalidOperationException or NotSupportedException)
            {
                ShowStatus("Could not change audio for this tab.");
            }
        }

        private void RefreshAudioIndicator()
        {
            if (Closed || Core is not { } core) return;
            try
            {
                var muted = core.IsMuted;
                var playing = core.IsDocumentPlayingAudio;
                muteItem.Text = muted ? "Unmute tab" : "Mute tab";
                IconSource = muted || playing ? new SymbolIconSource { Symbol = muted ? Symbol.Mute : Symbol.Volume } : null;
                AutomationProperties.SetHelpText(this, muted ? "Audio muted" : playing ? "Playing audio" : "");
                muteItem.IsEnabled = true;
            }
            catch (Exception error) when (error is COMException or InvalidOperationException or NotSupportedException)
            {
                muteItem.IsEnabled = false;
            }
        }

        internal void ShowStartPage(ScrollViewer page, TextBox address, ContentControl? shortcuts)
        {
            startPage = page;
            StartPageAddress = address;
            StartPageShortcuts = shortcuts;
            Grid.SetRow(page, 1);
            content.Children.Add(page);
            View.Visibility = Visibility.Collapsed;
        }

        internal void ShowWebPage()
        {
            if (startPage is null) return;
            content.Children.Remove(startPage);
            startPage = null;
            StartPageAddress = null;
            StartPageShortcuts = null;
            View.Visibility = Visibility.Visible;
        }

        internal void ShowStatus(string message, InfoBarSeverity severity = InfoBarSeverity.Warning)
        {
            status.Severity = severity;
            status.Message = message;
            status.IsOpen = message.Length > 0;
        }

        internal void Close()
        {
            Closed = true;
            Initialization.TrySetResult(null);
            Core = null;
            View.Close();
        }
    }
}
