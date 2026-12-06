using System;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private const string HttpsRequiredMessage = "An insecure HTTP page was blocked. HTTPS is required in this window.";
    private bool showingPrivacyDialog;

    private void RefreshWindowPrivacyMenu(object sender, object args) =>
        RequireHttpsItem.IsChecked = httpsMode.Enabled;

    private void ToggleHttpsMode(object sender, RoutedEventArgs args)
    {
        try
        {
            httpsMode.SetEnabled(RequireHttpsItem.IsChecked);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            RequireHttpsItem.IsChecked = httpsMode.Enabled;
            SelectedTab?.ShowStatus("Could not save this profile's HTTPS setting.");
        }
    }

    private async void OpenTrackingPrevention(object sender, RoutedEventArgs args)
    {
        var tab = SelectedTab;
        if (isPrivate || showingPrivacyDialog || tab is null || tab.Core is not { } core || Tabs.XamlRoot is not { } root) return;

        showingPrivacyDialog = true;
        try
        {
            var profileCore = core.Profile;
            var current = profileCore.PreferredTrackingPreventionLevel;
            var levels = new[]
            {
                ("Off", CoreWebView2TrackingPreventionLevel.None),
                ("Basic", CoreWebView2TrackingPreventionLevel.Basic),
                ("Balanced", CoreWebView2TrackingPreventionLevel.Balanced),
                ("Strict", CoreWebView2TrackingPreventionLevel.Strict),
            };
            var selection = new ComboBox
            {
                Header = "Tracking prevention", ItemsSource = Array.ConvertAll(levels, level => level.Item1),
                SelectedIndex = Array.FindIndex(levels, level => level.Item2 == current),
            };
            var dialog = new ContentDialog
            {
                XamlRoot = root, Title = $"Privacy — {profile.Name}",
                PrimaryButtonText = "Save", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
                IsPrimaryButtonEnabled = false,
                Content = new StackPanel
                {
                    Spacing = 8,
                    Children =
                    {
                        selection,
                        new TextBlock
                        {
                            Text = "Strict blocks more trackers and can affect how some sites work.",
                            TextWrapping = TextWrapping.Wrap,
                        },
                    },
                },
            };
            selection.SelectionChanged += (_, _) => dialog.IsPrimaryButtonEnabled = selection.SelectedIndex >= 0 &&
                levels[selection.SelectedIndex].Item2 != current;

            if (await dialog.ShowAsync() == ContentDialogResult.Primary &&
                !tab.Closed && tab.Core == core && selection.SelectedIndex >= 0)
            {
                profileCore.PreferredTrackingPreventionLevel = levels[selection.SelectedIndex].Item2;
                tab.ShowStatus("Tracking prevention updated.", InfoBarSeverity.Informational);
            }
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or UnauthorizedAccessException)
        {
            if (!tab.Closed) tab.ShowStatus("Could not read or update tracking prevention.");
        }
        finally
        {
            showingPrivacyDialog = false;
        }
    }

    private async void ClearSiteData(object sender, RoutedEventArgs args)
    {
        var tab = SelectedTab;
        if (isPrivate || showingPrivacyDialog || tab is null || tab.Core is not { } core || Tabs.XamlRoot is not { } root) return;

        showingPrivacyDialog = true;
        try
        {
            var confirmation = new ContentDialog
            {
                XamlRoot = root, Title = $"Clear site data and cache for {profile.Name}?",
                Content = "This removes cookies, website storage, and cached files for this profile. Websites may sign you out.",
                PrimaryButtonText = "Clear site data and cache", CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await confirmation.ShowAsync() != ContentDialogResult.Primary || tab.Closed || tab.Core != core) return;

            await core.Profile.ClearBrowsingDataAsync(CoreWebView2BrowsingDataKinds.AllSite | CoreWebView2BrowsingDataKinds.DiskCache);
            if (!tab.Closed) tab.ShowStatus("Site data and cache cleared.", InfoBarSeverity.Informational);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or UnauthorizedAccessException)
        {
            if (!tab.Closed) tab.ShowStatus("Could not clear site data and cache.");
        }
        finally
        {
            showingPrivacyDialog = false;
        }
    }
}
