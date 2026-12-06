using System;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private bool choosingDownloadFolder;

    private void OpenDownloads(SplitButton sender, SplitButtonClickEventArgs args)
    {
        var tab = SelectedTab;
        if (tab is null || tab.Core is not { } core) return;

        try
        {
            if (core.IsDefaultDownloadDialogOpen)
                core.CloseDefaultDownloadDialog();
            else
                core.OpenDefaultDownloadDialog();
        }
        catch (Exception error) when (error is COMException or InvalidOperationException)
        {
            tab.ShowStatus("Could not open downloads.");
        }
    }

    private static void CloseDownloads(BrowserTab tab)
    {
        if (tab.Core is not { } core) return;
        try
        {
            if (core.IsDefaultDownloadDialogOpen) core.CloseDefaultDownloadDialog();
        }
        catch (Exception error) when (error is COMException or InvalidOperationException)
        {
            // WebView2 can become unavailable as its tab closes.
        }
    }

    private async void ChangeDownloadFolder(object sender, RoutedEventArgs args)
    {
        var tab = SelectedTab;
        if (isPrivate || choosingDownloadFolder || tab is null || tab.Core is not { } core) return;

        choosingDownloadFolder = true;
        try
        {
            var picker = new FolderPicker(AppWindow.Id)
            {
                CommitButtonText = "Use this folder",
                SettingsIdentifier = "PouBrowser-Downloads-" + profile.Id.ToString("N"),
                SuggestedFolder = core.Profile.DefaultDownloadFolderPath,
            };

            var folder = await picker.PickSingleFolderAsync();
            if (folder is null || tab.Closed || tab.Core != core) return;
            if (!Path.IsPathFullyQualified(folder.Path))
            {
                tab.ShowStatus("Select a folder on your computer.");
                return;
            }

            core.Profile.DefaultDownloadFolderPath = folder.Path;
            tab.ShowStatus("Download folder updated.", InfoBarSeverity.Informational);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or ArgumentException or IOException or UnauthorizedAccessException)
        {
            if (!tab.Closed) tab.ShowStatus("Could not change the download folder.");
        }
        finally
        {
            choosingDownloadFolder = false;
        }
    }
}
