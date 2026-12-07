using System.IO.Compression;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Web.WebView2.Core;
using Microsoft.Windows.Storage.Pickers;
using static PouBrowser.BrowserPolicy;

namespace PouBrowser;

/// <summary>
/// Chrome extensions on WebView2: installed from the Chrome Web Store page, unpacked into the data folder and
/// loaded into the profile. WebView2 draws no toolbar for them, so pinned ones get a button that opens their popup.
/// Private tabs run without extensions, as Chrome does by default.
/// </summary>
public sealed partial class MainWindow
{
    static readonly string extensionFolder = Path.Combine(App.DataFolder, "Extensions");
    IReadOnlyList<CoreWebView2BrowserExtension> extensions = [];
    CoreWebView2Profile? extensionProfile;
    bool loadingLocalExtension;

    sealed record ExtensionInfo(string? Popup, string? Options, string? Icon);

    async Task LoadExtensions(CoreWebView2Profile profile)
    {
        extensionProfile = profile;
        extensions = await profile.GetBrowserExtensionsAsync();
        await SyncLocalExtensions(profile);
        extensions = await profile.GetBrowserExtensionsAsync();
        ShowExtensions();
    }

    async Task SyncLocalExtensions(CoreWebView2Profile profile)
    {
        var folders = new HashSet<string>(settings.LocalExtensionFolders, StringComparer.OrdinalIgnoreCase);
        if (Environment.GetEnvironmentVariable("POUBROWSER_RIFTATLAS_EXT") is { Length: > 0 } envExt
            && File.Exists(Path.Combine(envExt, "manifest.json")))
            folders.Add(Path.TrimEndingDirectorySeparator(Path.GetFullPath(envExt)));
        else
        {
            var dir = Path.GetDirectoryName(Environment.ProcessPath) ?? AppContext.BaseDirectory;
            for (var i = 0; i < 6 && dir != null; i++, dir = Directory.GetParent(dir)?.FullName)
            {
                var candidate = Path.Combine(dir, "riftbound_ML", "extensions", "riftatlas-assistant");
                if (File.Exists(Path.Combine(candidate, "manifest.json")))
                {
                    folders.Add(Path.TrimEndingDirectorySeparator(Path.GetFullPath(candidate)));
                    break;
                }
            }
        }
        var changed = false;
        foreach (var folder in folders)
        {
            if (!File.Exists(Path.Combine(folder, "manifest.json"))) continue;
            try
            {
                var oldId = settings.ExtensionFolders.FirstOrDefault(p =>
                    string.Equals(p.Value, folder, StringComparison.OrdinalIgnoreCase)).Key;
                var wasEnabled = extensions.FirstOrDefault(x => x.Id == oldId)?.IsEnabled ?? true;
                var added = await profile.AddBrowserExtensionAsync(folder);
                if (!wasEnabled) await added.EnableAsync(false);
                if (oldId != null && oldId != added.Id)
                {
                    var old = extensions.FirstOrDefault(x => x.Id == oldId);
                    if (old != null) await old.RemoveAsync();
                    settings.ExtensionFolders.Remove(oldId);
                }
                settings.ExtensionFolders[added.Id] = folder;
                settings.LocalExtensionFolders.Add(folder);
                changed = true;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException or System.Runtime.InteropServices.COMException) { }
        }
        if (changed) settings.Save();
    }

    async void LoadLocalExtension(string? folder = null)
    {
        if (extensionProfile is not { } profile || loadingLocalExtension) return;
        loadingLocalExtension = true;
        try
        {
            if (folder == null)
            {
                var picker = new FolderPicker(AppWindow.Id) { SettingsIdentifier = "PouBrowser-LocalExtension" };
                folder = (await picker.PickSingleFolderAsync())?.Path;
                if (folder == null) return;
            }
            folder = Path.TrimEndingDirectorySeparator(Path.GetFullPath(folder));
            if (!File.Exists(Path.Combine(folder, "manifest.json"))) throw new IOException("manifest.json missing");
            var oldId = settings.ExtensionFolders.FirstOrDefault(pair =>
                string.Equals(pair.Value, folder, StringComparison.OrdinalIgnoreCase)).Key;
            var enabled = extensions.FirstOrDefault(item => item.Id == oldId)?.IsEnabled ?? true;
            // The profile API reinstalls from the same directory without deleting the user's source.
            var added = await profile.AddBrowserExtensionAsync(folder);
            if (!enabled) await added.EnableAsync(false);
            if (oldId != null && oldId != added.Id)
            {
                var old = extensions.FirstOrDefault(item => item.Id == oldId);
                if (old != null) await old.RemoveAsync();
                settings.ExtensionFolders.Remove(oldId);
                if (settings.PinnedExtensions.Remove(oldId)) settings.PinnedExtensions.Add(added.Id);
            }
            settings.ExtensionFolders[added.Id] = folder;
            settings.LocalExtensionFolders.Add(folder);
            settings.Save();
            await LoadExtensions(profile);
            if (current is { Private: false } tab && enabled) tab.Core?.Reload();
            Show(L($"{added.Name} geladen", $"{added.Name} loaded"));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            Show(L("Lokale Erweiterung konnte nicht geladen werden: ", "Could not load local extension: ") + e.Message, lasting: true);
        }
        finally { loadingLocalExtension = false; }
    }

    /// <summary>A Web Store page of an extension that is not installed yet: offer it.</summary>
    void OfferExtension(Tab tab)
    {
        if (tab != current || Crx.StoreId(tab.Committed) is not { } id || extensions.Any(e => e.Id == id)) return;
        Show(L("Diese Erweiterung zu PouBrowser hinzufügen?", "Add this extension to PouBrowser?"), L("Hinzufügen", "Add"), () => Install(id), lasting: true);
    }

    async void Install(string id)
    {
        if (extensionProfile is not { } profile) return;
        var env = await environment.Value;
        Show(L("Erweiterung wird geladen …", "Downloading extension …"), lasting: true);
        var folder = Path.Combine(extensionFolder, id);
        try
        {
            using var http = new HttpClient { MaxResponseContentBufferSize = 64 * 1024 * 1024, Timeout = TimeSpan.FromSeconds(60) };
            using var response = await http.GetAsync(Crx.Download(id, env.BrowserVersionString));
            if (response.RequestMessage?.RequestUri?.Scheme != "https") throw new IOException("HTTPS required");
            response.EnsureSuccessStatusCode();
            var package = await response.Content.ReadAsByteArrayAsync();
            using var archive = new ZipArchive(new MemoryStream(Crx.Zip(package)));
            var entry = archive.GetEntry("manifest.json") ?? throw new InvalidDataException("manifest.json missing");
            using var manifest = JsonDocument.Parse(entry.Open(), new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
            var root = manifest.RootElement;
            var name = Localized(archive, root, root.TryGetProperty("name", out var n) ? n.GetString() ?? id : id);
            var rights = new[] { "permissions", "host_permissions", "optional_permissions" }
                .SelectMany(key => root.TryGetProperty(key, out var list) && list.ValueKind == JsonValueKind.Array ? list.EnumerateArray() : Enumerable.Empty<JsonElement>())
                .Where(p => p.ValueKind == JsonValueKind.String).Select(p => p.GetString()!).Distinct().ToList();
            Notice.IsOpen = false;
            var text = L("Die Erweiterung kann: ", "The extension can use: ") + (rights.Count == 0 ? "–" : string.Join(", ", rights));
            if (!await Ask(L($"„{name}“ hinzufügen?", $"Add “{name}”?"), new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap }, L("Hinzufügen", "Add"), L("Abbrechen", "Cancel")))
                return;
            // An earlier install from this folder (an update, or one without the key) goes first.
            foreach (var old in extensions.Where(x => x.Id == id || settings.ExtensionFolders.GetValueOrDefault(x.Id) == folder).ToList())
            {
                await old.RemoveAsync();
                settings.PinnedExtensions.Remove(old.Id);
                settings.ExtensionFolders.Remove(old.Id);
            }
            if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true);
            archive.ExtractToDirectory(folder);
            // Chrome's own signature files: names starting with "_" are reserved and refused when loading unpacked.
            if (Directory.Exists(Path.Combine(folder, "_metadata"))) Directory.Delete(Path.Combine(folder, "_metadata"), recursive: true);
            // The Web Store's ID, as in Chrome: the extension's own app or site may check it.
            if (Crx.PublicKey(package, id) is { } key)
            {
                var file = Path.Combine(folder, "manifest.json");
                var node = System.Text.Json.Nodes.JsonNode.Parse(File.ReadAllText(file), documentOptions: new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true })!;
                node["key"] = Convert.ToBase64String(key);
                File.WriteAllText(file, node.ToJsonString());
            }
            var added = await profile.AddBrowserExtensionAsync(folder);
            settings.ExtensionFolders[added.Id] = folder;
            settings.PinnedExtensions.Add(added.Id);
            settings.Save();
            extensions = await profile.GetBrowserExtensionsAsync();
            ShowExtensions();
            Show(added.Id == id ? L($"{added.Name} hinzugefügt", $"{added.Name} added")
                : L($"{added.Name} hinzugefügt, aber mit anderer ID als im Web Store", $"{added.Name} added, but with another ID than in the Web Store"));
        }
        catch (Exception e) when (e is HttpRequestException or IOException or InvalidDataException or JsonException or TaskCanceledException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException or ArgumentException)
        {
            Show(L("Erweiterung nicht hinzugefügt: ", "Extension not added: ") + e.Message, lasting: true);
        }
    }

    /// <summary>A manifest text like <c>__MSG_extensionName__</c> from the package's messages, in the UI language or the default one.</summary>
    static string Localized(ZipArchive archive, JsonElement manifest, string text)
    {
        if (!text.StartsWith("__MSG_", StringComparison.Ordinal) || !text.EndsWith("__", StringComparison.Ordinal)) return text;
        var key = text[6..^2];
        var fallback = manifest.TryGetProperty("default_locale", out var d) ? d.GetString() : null;
        foreach (var locale in new[] { System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName, fallback, "en" })
        {
            if (locale == null || archive.GetEntry($"_locales/{locale}/messages.json") is not { } entry) continue;
            try
            {
                using var messages = JsonDocument.Parse(entry.Open());
                foreach (var message in messages.RootElement.EnumerateObject())
                    if (message.Name.Equals(key, StringComparison.OrdinalIgnoreCase) && message.Value.TryGetProperty("message", out var m)) return m.GetString() ?? text;
            }
            catch (JsonException) { }
        }
        return text;
    }

    ExtensionInfo Info(string id)
    {
        try
        {
            var folder = settings.ExtensionFolders.GetValueOrDefault(id) ?? Path.Combine(extensionFolder, id);
            using var manifest = JsonDocument.Parse(File.ReadAllText(Path.Combine(folder, "manifest.json")),
                new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
            var root = manifest.RootElement;
            JsonElement? action = null;
            foreach (var key in new[] { "action", "browser_action", "page_action" })
                if (root.TryGetProperty(key, out var a) && a.ValueKind == JsonValueKind.Object) { action = a; break; }
            var popup = action is { } act && act.TryGetProperty("default_popup", out var p) ? p.GetString() : null;
            var options = root.TryGetProperty("options_ui", out var ui) && ui.TryGetProperty("page", out var page) ? page.GetString()
                : root.TryGetProperty("options_page", out var op) ? op.GetString() : null;
            // The action's icon, else the extension's; the size nearest 32 px.
            string? icon = null;
            foreach (var source in new[] { action is { } a2 && a2.TryGetProperty("default_icon", out var di) ? di : (JsonElement?)null, root.TryGetProperty("icons", out var ic) ? ic : null })
            {
                if (source is not { } s) continue;
                if (s.ValueKind == JsonValueKind.String) { icon = s.GetString(); break; }
                if (s.ValueKind == JsonValueKind.Object)
                {
                    icon = s.EnumerateObject().OrderBy(o => Math.Abs((int.TryParse(o.Name, out var size) ? size : 0) - 32)).Select(o => o.Value.GetString()).FirstOrDefault();
                    if (icon != null) break;
                }
            }
            return new(popup?.TrimStart('/'), options?.TrimStart('/'), icon == null ? null : Path.Combine(folder, icon.TrimStart('/')));
        }
        catch (Exception e) when (e is IOException or JsonException or InvalidOperationException or UnauthorizedAccessException) { return new(null, null, null); }
    }

    /// <summary>The pinned extensions' buttons, left of the ad blocker's shield, as in Chrome.</summary>
    void ShowExtensions()
    {
        ExtensionBar.Children.Clear();
        foreach (var extension in extensions.Where(e => e.IsEnabled && settings.PinnedExtensions.Contains(e.Id)))
        {
            var info = Info(extension.Id);
            var button = new Button { Style = (Style)Root.Resources["Bar"], Content = Icon(info) };
            ToolTipService.SetToolTip(button, extension.Name);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, extension.Name);
            button.Click += (_, _) => OpenPopup(extension, info, button);
            ExtensionBar.Children.Add(button);
        }
    }

    static UIElement Icon(ExtensionInfo info) => info.Icon != null && File.Exists(info.Icon)
        ? new Image { Width = 16, Height = 16, Source = new BitmapImage(new Uri(info.Icon)) }
        : new FontIcon { Glyph = "", FontSize = 16 };

    async void OpenPopup(CoreWebView2BrowserExtension extension, ExtensionInfo info, FrameworkElement anchor)
    {
        if (info.Popup == null)
        {
            Show(L($"{extension.Name} hat kein eigenes Fenster", $"{extension.Name} has no popup"));
            return;
        }
        var env = await environment.Value;
        var view = new WebView2 { Width = 400, Height = 560 };
        var style = new Style(typeof(FlyoutPresenter));
        style.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(0)));
        style.Setters.Add(new Setter(FrameworkElement.MaxWidthProperty, 800.0));
        style.Setters.Add(new Setter(FrameworkElement.MaxHeightProperty, 800.0));
        var flyout = new Flyout { Content = view, Placement = FlyoutPlacementMode.BottomEdgeAlignedRight, FlyoutPresenterStyle = style };
        flyout.Closed += (_, _) => view.Close();
        flyout.ShowAt(anchor);
        await view.EnsureCoreWebView2Async(env);
        view.CoreWebView2.WindowCloseRequested += (_, _) => flyout.Hide();
        // Links in the popup open as tabs, as in Chrome.
        view.CoreWebView2.NewWindowRequested += (_, e) =>
        {
            e.Handled = true;
            if (WebUrl(e.Uri) is { } url) NewTab(url);
            flyout.Hide();
        };
        view.CoreWebView2.Navigate($"chrome-extension://{extension.Id}/{info.Popup}");
    }

    void ExtensionsMenu_Opening(object sender, object e)
    {
        ExtensionsMenu.Items.Clear();
        var local = new MenuFlyoutItem
        {
            Text = L("Lokale entpackte Erweiterung laden (Ordner wählen)", "Load local unpacked extension (choose folder)"),
            IsEnabled = extensionProfile != null && !loadingLocalExtension,
        };
        local.Click += (_, _) => LoadLocalExtension();
        ExtensionsMenu.Items.Add(local);
        foreach (var folder in settings.LocalExtensionFolders.Order())
        {
            var reload = new MenuFlyoutItem
            {
                Text = L($"Neu laden · {Path.GetFileName(folder)}", $"Reload · {Path.GetFileName(folder)}"),
                IsEnabled = local.IsEnabled,
            };
            reload.Click += (_, _) => LoadLocalExtension(folder);
            ExtensionsMenu.Items.Add(reload);
        }
        ExtensionsMenu.Items.Add(new MenuFlyoutSeparator());
        if (Crx.StoreId(current?.Committed) is { } id && extensions.All(x => x.Id != id))
        {
            var add = new MenuFlyoutItem { Text = L("Diese Erweiterung hinzufügen", "Add this extension"), Icon = new FontIcon { Glyph = "" } };
            add.Click += (_, _) => Install(id);
            ExtensionsMenu.Items.Add(add);
            ExtensionsMenu.Items.Add(new MenuFlyoutSeparator());
        }
        foreach (var extension in extensions)
        {
            var info = Info(extension.Id);
            var sub = new MenuFlyoutSubItem { Text = extension.Name };
            var pin = new ToggleMenuFlyoutItem { Text = L("Anheften", "Pin"), IsChecked = settings.PinnedExtensions.Contains(extension.Id) };
            pin.Click += (_, _) =>
            {
                if (pin.IsChecked) settings.PinnedExtensions.Add(extension.Id); else settings.PinnedExtensions.Remove(extension.Id);
                settings.Save();
                ShowExtensions();
            };
            var enabled = new ToggleMenuFlyoutItem { Text = L("Aktiviert", "Enabled"), IsChecked = extension.IsEnabled };
            enabled.Click += async (_, _) =>
            {
                await extension.EnableAsync(enabled.IsChecked);
                ShowExtensions();
            };
            sub.Items.Add(pin);
            sub.Items.Add(enabled);
            if (info.Options is { } options)
            {
                var open = new MenuFlyoutItem { Text = L("Optionen", "Options") };
                open.Click += (_, _) => NewTab(new Uri($"chrome-extension://{extension.Id}/{options}"));
                sub.Items.Add(open);
            }
            var remove = new MenuFlyoutItem { Text = L("Entfernen", "Remove"), Icon = new FontIcon { Glyph = "" } };
            remove.Click += async (_, _) =>
            {
                if (!await Ask(L($"„{extension.Name}“ entfernen?", $"Remove “{extension.Name}”?"), "", L("Entfernen", "Remove"), L("Abbrechen", "Cancel"))) return;
                var folder = settings.ExtensionFolders.GetValueOrDefault(extension.Id);
                await extension.RemoveAsync();
                settings.PinnedExtensions.Remove(extension.Id);
                settings.ExtensionFolders.Remove(extension.Id);
                var isLocal = folder != null && settings.LocalExtensionFolders.Remove(folder);
                settings.Save();
                try { if (!isLocal && folder != null && string.Equals(Path.GetDirectoryName(folder), extensionFolder, StringComparison.OrdinalIgnoreCase)) Directory.Delete(folder, recursive: true); }
                catch (IOException) { }   // still open in the browser process; the next install replaces it
                if (extensionProfile != null) extensions = await extensionProfile.GetBrowserExtensionsAsync();
                ShowExtensions();
            };
            sub.Items.Add(new MenuFlyoutSeparator());
            sub.Items.Add(remove);
            ExtensionsMenu.Items.Add(sub);
        }
        if (extensions.Count > 0) ExtensionsMenu.Items.Add(new MenuFlyoutSeparator());
        var store = new MenuFlyoutItem { Text = L("Chrome Web Store öffnen", "Open Chrome Web Store"), Icon = new FontIcon { Glyph = "" } };
        store.Click += (_, _) => NewTab(new Uri("https://chromewebstore.google.com/"));
        ExtensionsMenu.Items.Add(store);
    }
}
