using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private bool handlingBookmarkFile;

    private async Task EditBookmarkAsync(BrowserBookmark bookmark)
    {
        if (Tabs.XamlRoot is not { } root) return;
        var title = new TextBox { Header = "Title", Text = bookmark.Title, MaxLength = 250 };
        var folders = new TextBox
        {
            Header = "Folder path (one folder per line)", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap,
            MaxHeight = 160, Text = string.Join("\n", bookmark.FolderPath ?? Array.Empty<string>()),
        };
        var dialog = new ContentDialog
        {
            XamlRoot = root, Title = "Edit bookmark", PrimaryButtonText = "Save", CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
            Content = new StackPanel
            {
                Spacing = 8,
                Children = { new TextBlock { Text = bookmark.Address, TextWrapping = TextWrapping.Wrap }, title, folders },
            },
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary || Tabs.XamlRoot != root || closingForHistory) return;
        try
        {
            if (!bookmarks.Edit(bookmark, title.Text, folders.Text.ReplaceLineEndings("\n").Split('\n')))
            {
                SelectedTab?.ShowStatus("The saved bookmark no longer matches this editor. Open the list again.");
                return;
            }
            app.RefreshStartPages(profile);
            SelectedTab?.ShowStatus("Bookmark updated.", InfoBarSeverity.Informational);
        }
        catch (InvalidDataException error)
        {
            SelectedTab?.ShowStatus(error.Message);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            SelectedTab?.ShowStatus("Could not save this bookmark.");
        }
    }

    private async void ImportBookmarks(object sender, RoutedEventArgs args)
    {
        if (handlingBookmarkFile) return;
        handlingBookmarkFile = true;
        try
        {
            var picker = new FileOpenPicker(AppWindow.Id)
            {
                CommitButtonText = "Choose bookmark file",
                Title = "Choose a Netscape HTML export or a Chromium Bookmarks file",
                SettingsIdentifier = "PouBrowser-BookmarkImport-" + profile.Id.ToString("N"),
            };
            var file = await picker.PickSingleFileAsync();
            if (file is null || Tabs.XamlRoot is null) return;
            var path = file.Path;
            var entries = await Task.Run(() => BrowserBookmarks.ReadImport(path));
            if (Tabs.XamlRoot is not { } root) return;
            if (entries.Count == 0)
            {
                SelectedTab?.ShowStatus("No supported bookmarks in this file.", InfoBarSeverity.Informational);
                return;
            }

            var confirmation = new ContentDialog
            {
                XamlRoot = root, Title = $"Import bookmarks into {profile.Name}?",
                Content = $"{entries.Count} web links found. Folder paths are imported with new bookmarks. Existing bookmarks are kept.",
                PrimaryButtonText = "Import", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
            };
            if (await confirmation.ShowAsync() != ContentDialogResult.Primary || Tabs.XamlRoot is null) return;

            var (added, unreadableConflicts, complete) = await Task.Run(() => bookmarks.Import(entries));
            if (added > 0) app.RefreshStartPages(profile);
            var message = complete ? $"Bookmarks added: {added}." :
                $"Import stopped after adding {added} bookmarks. You can try again.";
            if (unreadableConflicts > 0) message += $" Unreadable existing bookmarks skipped: {unreadableConflicts}.";
            SelectedTab?.ShowStatus(message, complete && unreadableConflicts == 0 ?
                InfoBarSeverity.Informational : InfoBarSeverity.Warning);
        }
        catch (InvalidDataException error)
        {
            SelectedTab?.ShowStatus(error.Message);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or ArgumentException or
            IOException or UnauthorizedAccessException or RegexMatchTimeoutException)
        {
            SelectedTab?.ShowStatus("Could not read the bookmark file.");
        }
        finally
        {
            handlingBookmarkFile = false;
        }
    }

    private async void ExportBookmarks(object sender, RoutedEventArgs args)
    {
        if (handlingBookmarkFile) return;
        handlingBookmarkFile = true;
        try
        {
            var picker = new FileSavePicker(AppWindow.Id)
            {
                CommitButtonText = "Export",
                SuggestedFileName = "PouBrowser-Bookmarks",
                DefaultFileExtension = ".html",
                ShowOverwritePrompt = true,
                SettingsIdentifier = "PouBrowser-BookmarkExport-" + profile.Id.ToString("N"),
            };
            picker.FileTypeChoices.Add("Bookmarks HTML", new[] { ".html" });

            var file = await picker.PickSaveFileAsync();
            if (file is null || Tabs.XamlRoot is null) return;
            var path = file.Path;
            await Task.Run(() => bookmarks.ExportHtml(path));
            SelectedTab?.ShowStatus("Bookmarks exported.", InfoBarSeverity.Informational);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or ArgumentException or IOException or UnauthorizedAccessException)
        {
            SelectedTab?.ShowStatus("Could not export bookmarks.");
        }
        finally
        {
            handlingBookmarkFile = false;
        }
    }
}
