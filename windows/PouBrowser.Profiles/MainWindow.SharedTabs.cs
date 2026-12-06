using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Windows.Storage.Pickers;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private bool handlingTabShare;

    private async void ImportSharedTabs(object sender, RoutedEventArgs args)
    {
        if (isPrivate || handlingTabShare || closingForHistory) return;
        handlingTabShare = true;
        try
        {
            var picker = new FileOpenPicker(AppWindow.Id) { Title = "Open PouBrowser tab share" };
            picker.FileTypeFilter.Add(".json");
            var file = await picker.PickSingleFileAsync();
            if (file is null || Tabs.XamlRoot is null) return;
            var path = file.Path;
            var links = await Task.Run(() => SharedTabFile.Read(path));
            if (Tabs.XamlRoot is not { } root) return;
            if (links.Count == 0)
            {
                SelectedTab?.ShowStatus("The tab share is empty.", InfoBarSeverity.Informational);
                return;
            }

            var preview = new ListView { MaxHeight = 340, SelectionMode = ListViewSelectionMode.None };
            foreach (var link in links)
                preview.Items.Add(new TextBlock { Text = link.OriginalString, TextWrapping = TextWrapping.Wrap });
            var confirmation = new ContentDialog
            {
                XamlRoot = root, Title = $"Open {links.Count} shared links in {profile.Name}?",
                Content = preview, PrimaryButtonText = "Open tabs", CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await confirmation.ShowAsync() != ContentDialogResult.Primary ||
                closingForHistory || Tabs.XamlRoot != root) return;

            var first = AddTab(initialAddress: links[0], select: false);
            foreach (var link in links.Skip(1)) AddTab(initialAddress: link, select: false);
            Tabs.SelectedItem = first;
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or ArgumentException or
            IOException or InvalidDataException or UnauthorizedAccessException or JsonException)
        {
            SelectedTab?.ShowStatus("Could not open this PouBrowser tab share.");
        }
        finally
        {
            handlingTabShare = false;
        }
    }

    private async void ExportSharedTabs(object sender, RoutedEventArgs args)
    {
        if (isPrivate || handlingTabShare || closingForHistory) return;
        var addresses = Tabs.TabItems.OfType<BrowserTab>().Where(tab => !tab.Closed && !tab.IsPopup)
            .Select(tab => tab.SessionAddress).OfType<string>().ToArray();
        if (addresses.Length == 0)
        {
            SelectedTab?.ShowStatus("Open a regular web tab to export it.", InfoBarSeverity.Informational);
            return;
        }

        handlingTabShare = true;
        try
        {
            var picker = new FileSavePicker(AppWindow.Id)
            {
                Title = "Export tabs in this window",
                SuggestedFileName = "PouBrowser-Tabs-" + Guid.NewGuid().ToString("D"),
                DefaultFileExtension = ".json",
                ShowOverwritePrompt = true,
            };
            picker.FileTypeChoices.Add("PouBrowser tab share", new[] { ".json" });
            var file = await picker.PickSaveFileAsync();
            if (file is null || Tabs.XamlRoot is null || closingForHistory) return;
            var path = file.Path;
            var count = await Task.Run(() => SharedTabFile.Write(path, addresses));
            SelectedTab?.ShowStatus(count > 0 ? $"Tab links exported: {count}." : "No supported tab links to export.",
                InfoBarSeverity.Informational);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or ArgumentException or
            IOException or InvalidDataException or UnauthorizedAccessException)
        {
            SelectedTab?.ShowStatus("Could not export this window's tabs.");
        }
        finally
        {
            handlingTabShare = false;
        }
    }
}
