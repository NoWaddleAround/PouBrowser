using System;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private void OpenStartPage(BrowserTab tab)
    {
        var heading = new TextBlock { Text = isPrivate ? "Private tab" : "New tab", FontSize = 32 };
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level1);
        var address = new TextBox { PlaceholderText = "Search or enter an address" };
        AutomationProperties.SetName(address, "Search or enter an address");
        var submit = new Button { Content = "Go" };
        submit.Click += (_, _) => Navigate(tab, address.Text);
        address.KeyDown += (_, args) =>
        {
            if (args.Key != VirtualKey.Enter) return;
            args.Handled = true;
            Navigate(tab, address.Text);
        };
        var search = new Grid { ColumnSpacing = 8 };
        search.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        search.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(submit, 1);
        search.Children.Add(address);
        search.Children.Add(submit);
        var content = new StackPanel
        {
            MaxWidth = 540, Margin = new Thickness(24, 48, 24, 24), Spacing = 16,
            Children = { heading, search },
        };
        var shortcutArea = history is null ? null : new ContentControl
        {
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        if (shortcutArea is not null) content.Children.Add(shortcutArea);
        tab.ShowStartPage(new ScrollViewer
        {
            Content = content, HorizontalContentAlignment = HorizontalAlignment.Stretch,
        }, address, shortcutArea);
        _ = RefreshStartPageShortcutsAsync(tab);
    }

    internal void RefreshStartPages(BrowserProfile changedProfile)
    {
        if (history is null || profile.Id != changedProfile.Id) return;
        foreach (BrowserTab tab in Tabs.TabItems) _ = RefreshStartPageShortcutsAsync(tab);
    }

    private async Task RefreshStartPageShortcutsAsync(BrowserTab tab)
    {
        if (history is null || tab.StartPageShortcuts is not { } shortcutArea) return;
        var shortcuts = new StackPanel { Spacing = 8 };
        shortcutArea.Content = shortcuts;
        bool IsCurrent() => !tab.Closed && tab.StartPageShortcuts == shortcutArea && shortcutArea.Content == shortcuts;

        try
        {
            var links = await Task.Run(() => bookmarks.List().Take(8).Select(link => (link.Address, link.Title)).ToArray());
            if (!IsCurrent()) return;
            var heading = "Bookmarks";
            if (links.Length == 0)
            {
                links = (await history.ListAsync()).Take(8).Select(visit => (visit.Address, visit.Title)).ToArray();
                heading = "Recently visited";
            }
            if (!IsCurrent() || links.Length == 0) return;

            var label = new TextBlock { Text = heading, FontSize = 18 };
            AutomationProperties.SetHeadingLevel(label, AutomationHeadingLevel.Level2);
            shortcuts.Children.Add(label);
            foreach (var link in links)
            {
                if (BrowserAddress.WebUrl(link.Address) is not { } address) continue;
                var button = new Button
                {
                    Content = new TextBlock { Text = link.Title, TextTrimming = TextTrimming.CharacterEllipsis },
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    HorizontalContentAlignment = HorizontalAlignment.Left,
                };
                AutomationProperties.SetName(button, link.Title);
                ToolTipService.SetToolTip(button, address.AbsoluteUri);
                button.Click += (_, _) => OpenAddress(tab, address);
                shortcuts.Children.Add(button);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            if (IsCurrent()) tab.ShowStatus("Could not read shortcuts for this profile.");
        }
    }
}
