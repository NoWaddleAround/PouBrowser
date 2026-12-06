using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;
using Microsoft.Windows.Storage.Pickers;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private async void OpenExtensions(object sender, RoutedEventArgs args)
    {
        if (isPrivate || closingForHistory || SelectedTab is not { IsPopup: false, Core: { } core } tab ||
            Tabs.XamlRoot is not { } root || !app.TryOpenExtensionManager(profile)) return;

        bool CanManage() => !closingForHistory && !tab.Closed && tab.Core == core && Tabs.XamlRoot == root;

        try
        {
            var browserProfile = core.Profile;
            while (CanManage())
            {
                var extensions = await browserProfile.GetBrowserExtensionsAsync();
                if (!CanManage()) return;

                var items = extensions.OrderBy(extension => extension.Name, StringComparer.CurrentCultureIgnoreCase)
                    .ThenBy(extension => extension.Id, StringComparer.Ordinal).ToArray();
                var list = new ListView { MaxHeight = 320, SelectionMode = ListViewSelectionMode.Single };
                foreach (var extension in items)
                    list.Items.Add(new TextBlock { Text = ExtensionLabel(extension), TextWrapping = TextWrapping.Wrap });

                var dialog = new ContentDialog
                {
                    Title = $"Extensions — {profile.Name}", XamlRoot = root,
                    PrimaryButtonText = "Load folder…", SecondaryButtonText = "Manage selected…",
                    CloseButtonText = "Close", DefaultButton = ContentDialogButton.Close,
                    IsSecondaryButtonEnabled = false,
                    Content = items.Length == 0 ? new TextBlock { Text = "No extensions installed." } : list,
                };
                list.SelectionChanged += (_, _) => dialog.IsSecondaryButtonEnabled = list.SelectedIndex >= 0;
                var result = await dialog.ShowAsync();
                if (!CanManage() || result == ContentDialogResult.None) return;

                if (result == ContentDialogResult.Primary)
                    await LoadExtensionFolderAsync(browserProfile, root, CanManage);
                else if (list.SelectedIndex >= 0)
                    await ManageExtensionAsync(items[list.SelectedIndex], root, CanManage);
            }
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or ArgumentException or
                                       IOException or UnauthorizedAccessException or NotSupportedException)
        {
            if (CanManage()) tab.ShowStatus("Could not manage extensions in this profile.");
        }
        finally
        {
            app.CloseExtensionManager(profile);
        }
    }

    private async Task LoadExtensionFolderAsync(CoreWebView2Profile browserProfile, XamlRoot root, Func<bool> canManage)
    {
        var picker = new FolderPicker(AppWindow.Id) { CommitButtonText = "Choose extension folder" };
        var chosen = await picker.PickSingleFolderAsync();
        if (chosen is null || !canManage()) return;

        var folder = LocalExtensionFolder(chosen.Path);
        if (folder is null)
        {
            await new ContentDialog
            {
                Title = "Choose an unpacked extension folder", XamlRoot = root,
                Content = "Choose a local folder containing manifest.json. Network folders and links are unsupported.",
                CloseButtonText = "Back",
            }.ShowAsync();
            return;
        }

        var confirm = new ContentDialog
        {
            Title = "Load this unpacked extension?", XamlRoot = root,
            PrimaryButtonText = "Load extension", CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
            Content = new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    new TextBlock
                    {
                        Text = "Only load code you trust. Extensions can read or change pages within their permissions. " +
                               "Keep this folder in place while the extension is installed.",
                        TextWrapping = TextWrapping.Wrap,
                    },
                    new TextBlock { Text = folder, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true },
                },
            },
        };
        if (await confirm.ShowAsync() != ContentDialogResult.Primary || !canManage()) return;
        if (LocalExtensionFolder(folder) is null) throw new DirectoryNotFoundException();
        await browserProfile.AddBrowserExtensionAsync(folder);
    }

    private static string? LocalExtensionFolder(string path)
    {
        if (!Path.IsPathFullyQualified(path)) return null;

        var folder = Path.GetFullPath(path);
        var root = Path.GetPathRoot(folder);
        if (root is not { Length: 3 } || root[1] != ':' ||
            new DriveInfo(root).DriveType is not (DriveType.Fixed or DriveType.Removable or DriveType.CDRom or DriveType.Ram))
        {
            return null;
        }

        try
        {
            // Check from the root down so a link cannot redirect later checks to another drive.
            var directory = root;
            var segments = folder[root.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries);
            foreach (var segment in segments)
            {
                directory = Path.Combine(directory, segment);
                if (File.GetAttributes(directory).HasFlag(FileAttributes.ReparsePoint)) return null;
            }

            var manifest = File.GetAttributes(Path.Combine(folder, "manifest.json"));
            return (manifest & (FileAttributes.Directory | FileAttributes.ReparsePoint)) == 0 ? folder : null;
        }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException)
        {
            return null;
        }
    }

    private static async Task ManageExtensionAsync(CoreWebView2BrowserExtension extension, XamlRoot root, Func<bool> canManage)
    {
        var enabled = extension.IsEnabled;
        var dialog = new ContentDialog
        {
            Title = "Manage extension", XamlRoot = root,
            PrimaryButtonText = enabled ? "Disable" : "Enable", SecondaryButtonText = "Remove…",
            CloseButtonText = "Back", DefaultButton = ContentDialogButton.Close,
            Content = new TextBlock { Text = ExtensionLabel(extension), TextWrapping = TextWrapping.Wrap },
        };
        var result = await dialog.ShowAsync();
        if (!canManage()) return;

        if (result == ContentDialogResult.Primary)
            await extension.EnableAsync(!enabled);
        else if (result == ContentDialogResult.Secondary)
        {
            var confirm = new ContentDialog
            {
                Title = "Remove this extension from the profile?", XamlRoot = root,
                PrimaryButtonText = "Remove extension", CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
                Content = new TextBlock { Text = ExtensionLabel(extension), TextWrapping = TextWrapping.Wrap },
            };
            if (await confirm.ShowAsync() == ContentDialogResult.Primary && canManage())
                await extension.RemoveAsync();
        }
    }

    private static string ExtensionLabel(CoreWebView2BrowserExtension extension)
    {
        var name = new string(extension.Name.Where(character => !char.IsControl(character) &&
            char.GetUnicodeCategory(character) != System.Globalization.UnicodeCategory.Format).Take(120).ToArray());
        var status = extension.IsEnabled ? "Enabled" : "Disabled";
        return $"{name} · {status}\n{extension.Id}";
    }
}
