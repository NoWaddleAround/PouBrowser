using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private async void ChooseSearchEngine(object sender, RoutedEventArgs args)
    {
        if (isPrivate || Tabs.XamlRoot is not { } root) return;
        try
        {
            var (entries, current) = search.ReadOptions();
            var choices = new ComboBox
            {
                Header = "Default search engine",
                HorizontalAlignment = HorizontalAlignment.Stretch,
            };
            foreach (var engine in entries)
            {
                var choice = new ComboBoxItem { Content = engine.Name, Tag = engine.Id };
                choices.Items.Add(choice);
                if (engine == current) choices.SelectedItem = choice;
            }

            var dialog = new ContentDialog
            {
                XamlRoot = root, Title = "Search engine",
                Content = choices,
                PrimaryButtonText = "Save",
                SecondaryButtonText = "Manage…",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Primary,
            };
            var result = await dialog.ShowAsync();
            if (result == ContentDialogResult.Primary &&
                choices.SelectedItem is ComboBoxItem { Tag: string selected })
            {
                search.Select(selected);
            }
            else if (result == ContentDialogResult.Secondary)
            {
                await ManageSearchEngines(root);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or COMException or
            InvalidOperationException or ArgumentException)
        {
            SelectedTab?.ShowStatus("Could not change the search engine for this profile.");
        }
    }

    private async Task ManageSearchEngines(XamlRoot root)
    {
        while (Tabs.XamlRoot == root)
        {
            var choices = new ComboBox
            {
                Header = "Custom search engines",
                HorizontalAlignment = HorizontalAlignment.Stretch,
            };
            foreach (var engine in search.Entries().Select(engine => engine.Custom).OfType<BrowserSearchDraft>())
            {
                var label = engine.Keyword.Length == 0 ? engine.Name : $"{engine.Name} (@{engine.Keyword})";
                choices.Items.Add(new ComboBoxItem { Content = label, Tag = engine });
            }
            if (choices.Items.Count > 0) choices.SelectedIndex = 0;
            var dialog = new ContentDialog
            {
                XamlRoot = root, Title = "Manage search engines",
                Content = choices,
                PrimaryButtonText = "Add…",
                SecondaryButtonText = "Edit…",
                IsSecondaryButtonEnabled = choices.SelectedItem is not null,
                CloseButtonText = "Done",
            };
            choices.SelectionChanged += (_, _) => dialog.IsSecondaryButtonEnabled = choices.SelectedItem is not null;
            switch (await dialog.ShowAsync())
            {
                case ContentDialogResult.Primary:
                    await EditSearchEngine(root, null);
                    break;
                case ContentDialogResult.Secondary when choices.SelectedItem is ComboBoxItem { Tag: BrowserSearchDraft draft }:
                    await EditSearchEngine(root, draft);
                    break;
                default:
                    return;
            }
        }
    }

    private async Task EditSearchEngine(XamlRoot root, BrowserSearchDraft? original)
    {
        var id = original?.Id ?? Guid.NewGuid();
        var name = new TextBox { Header = "Name", Text = original?.Name ?? "", MaxLength = 60 };
        var keyword = new TextBox
        {
            Header = "Shortcut (optional)", Text = original?.Keyword ?? "", PlaceholderText = "wiki", MaxLength = 24,
        };
        var address = new TextBox
        {
            Header = "HTTPS search URL", Text = original?.Template ?? "",
            PlaceholderText = "https://example.com/search?q=%s", MaxLength = 2048,
        };
        var preview = new TextBlock { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        var form = new StackPanel
        {
            Spacing = 8,
            Children =
            {
                name, keyword, address,
                new TextBlock
                {
                    Text = "Put %s where the search term goes. Use @wiki query for a one-off search.",
                    TextWrapping = TextWrapping.Wrap,
                },
                preview,
            },
        };
        var dialog = new ContentDialog
        {
            XamlRoot = root,
            Title = original is null ? "Add search engine" : "Edit search engine",
            Content = new ScrollViewer { Content = form },
            PrimaryButtonText = "Save",
            SecondaryButtonText = original is null ? "" : "Remove",
            CloseButtonText = "Cancel",
        };
        BrowserSearchDraft Draft() => new(id, name.Text, keyword.Text, address.Text);

        void UpdatePreview()
        {
            var destination = BrowserSearchEngine.FromCustom(Draft())?.Search("example");
            dialog.IsPrimaryButtonEnabled = destination is not null;
            preview.Text = destination?.AbsoluteUri ??
                "Enter a name and a valid HTTPS URL with one %s in the path or a query value.";
        }

        void Commit(Action write, ContentDialogButtonClickEventArgs args)
        {
            try { write(); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
            {
                args.Cancel = true;
                preview.Text = error is ArgumentException or InvalidOperationException
                    ? error.Message : "Could not save search engines for this profile.";
            }
        }

        name.TextChanged += (_, _) => UpdatePreview();
        keyword.TextChanged += (_, _) => UpdatePreview();
        address.TextChanged += (_, _) => UpdatePreview();
        dialog.PrimaryButtonClick += (_, args) => Commit(() => search.SaveCustom(Draft(), original), args);
        if (original is not null)
            dialog.SecondaryButtonClick += (_, args) => Commit(() => search.RemoveCustom(original), args);
        UpdatePreview();
        await dialog.ShowAsync();
    }
}
