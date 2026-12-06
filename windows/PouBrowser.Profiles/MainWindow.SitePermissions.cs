using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private sealed record SitePermissionDocument(string Origin);
    private sealed record SiteConnectionDocument(Uri Address, string? CertificateIssue);
    private bool editingSitePermissions;
    private bool showingSiteInfo;

    private static string? CertificateIssue(CoreWebView2WebErrorStatus status) => status switch
    {
        CoreWebView2WebErrorStatus.CertificateCommonNameIsIncorrect => "The certificate does not match the website name.",
        CoreWebView2WebErrorStatus.CertificateExpired => "The website certificate has expired.",
        CoreWebView2WebErrorStatus.CertificateRevoked => "The website certificate has been revoked.",
        CoreWebView2WebErrorStatus.CertificateIsInvalid => "WebView2 could not verify the website certificate.",
        CoreWebView2WebErrorStatus.ClientCertificateContainsErrors => "WebView2 could not use the client certificate.",
        _ => null,
    };

    private void RefreshSiteInfo()
    {
        var connection = SelectedTab?.ConnectionDocument;
        var label = connection switch
        {
            { CertificateIssue: not null } => "Certificate error",
            { Address.Scheme: "http" } => "Unencrypted connection",
            { Address.Scheme: "https" } => "HTTPS connection",
            _ => "Site information",
        };
        SiteInfoIcon.Symbol = connection switch
        {
            { CertificateIssue: not null } or { Address.Scheme: "http" } => Symbol.Important,
            _ => Symbol.Globe,
        };
        SiteInfoButton.IsEnabled = connection is not null;
        AutomationProperties.SetName(SiteInfoButton, label);
        ToolTipService.SetToolTip(SiteInfoButton, label);
    }

    private async void OpenSiteInfo(object sender, RoutedEventArgs args)
    {
        if (showingSiteInfo || editingSitePermissions || SelectedTab is not { ConnectionDocument: { } connection } tab ||
            Tabs.XamlRoot is not { } root) return;

        showingSiteInfo = true;
        try
        {
            var problem = connection.CertificateIssue;
            var encrypted = connection.Address.Scheme == "https";
            var dialog = new ContentDialog
            {
                XamlRoot = root,
                Title = problem is not null ? "Certificate error" : encrypted ? "HTTPS connection" : "Unencrypted connection",
                CloseButtonText = "Close",
                PrimaryButtonText = !isPrivate && tab.PermissionDocument is not null ? "Site permissions…" : "",
                DefaultButton = ContentDialogButton.Close,
                Content = new StackPanel
                {
                    Spacing = 8,
                    Children =
                    {
                        new TextBlock { Text = connection.Address.GetLeftPart(UriPartial.Authority), TextWrapping = TextWrapping.Wrap },
                        new TextBlock
                        {
                            Text = problem ?? (encrypted ? "The page uses an HTTPS address." :
                                "Other parties on the network may read or change this connection."),
                            TextWrapping = TextWrapping.Wrap,
                        },
                    },
                },
            };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary &&
                SelectedTab == tab && ReferenceEquals(tab.ConnectionDocument, connection))
                await OpenSitePermissionsAsync();
        }
        catch (Exception error) when (error is COMException or InvalidOperationException)
        {
            if (!tab.Closed) tab.ShowStatus("Could not display site information.");
        }
        finally
        {
            showingSiteInfo = false;
        }
    }

    private async Task OpenSitePermissionsAsync()
    {
        var tab = SelectedTab;
        if (isPrivate || editingSitePermissions || tab is null || tab.Core is not { } core ||
            tab.PermissionDocument is not { } document) return;

        bool IsCurrent() => SelectedTab == tab && !tab.Closed && tab.Core == core &&
            ReferenceEquals(tab.PermissionDocument, document) && BrowserAddress.PermissionOrigin(core.Source) == document.Origin;

        editingSitePermissions = true;
        try
        {
            if (!IsCurrent()) return;

            var profilePermissions = new Dictionary<CoreWebView2PermissionKind, CoreWebView2PermissionState>();
            foreach (var setting in await core.Profile.GetNonDefaultPermissionSettingsAsync())
            {
                if (BrowserAddress.PermissionOrigin(setting.PermissionOrigin) == document.Origin)
                    profilePermissions[setting.PermissionKind] = setting.PermissionState;
            }
            if (!IsCurrent() || Tabs.XamlRoot is not { } root) return;

            var kinds = new[]
            {
                ("Camera", CoreWebView2PermissionKind.Camera),
                ("Microphone", CoreWebView2PermissionKind.Microphone),
                ("Location", CoreWebView2PermissionKind.Geolocation),
            };
            var states = new[]
            {
                ("Use browser default", CoreWebView2PermissionState.Default),
                ("Allow", CoreWebView2PermissionState.Allow),
                ("Block", CoreWebView2PermissionState.Deny),
            };
            var kind = new ComboBox { Header = "Permission", ItemsSource = Array.ConvertAll(kinds, item => item.Item1) };
            var state = new ComboBox { Header = "Setting", ItemsSource = Array.ConvertAll(states, item => item.Item1) };
            var dialog = new ContentDialog
            {
                XamlRoot = root, Title = "Site permissions", PrimaryButtonText = "Save", CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close, IsPrimaryButtonEnabled = false,
                Content = new StackPanel
                {
                    Spacing = 8,
                    Children = { new TextBlock { Text = document.Origin, TextWrapping = TextWrapping.Wrap }, kind, state },
                },
            };

            CoreWebView2PermissionState SavedState() => kind.SelectedIndex >= 0
                ? profilePermissions.GetValueOrDefault(kinds[kind.SelectedIndex].Item2, CoreWebView2PermissionState.Default)
                : CoreWebView2PermissionState.Default;

            state.SelectionChanged += (_, _) => dialog.IsPrimaryButtonEnabled = kind.SelectedIndex >= 0 &&
                state.SelectedIndex >= 0 && states[state.SelectedIndex].Item2 != SavedState();
            kind.SelectionChanged += (_, _) =>
            {
                var index = Array.FindIndex(states, option => option.Item2 == SavedState());
                state.SelectedIndex = index < 0 ? 0 : index;
                dialog.IsPrimaryButtonEnabled = false;
            };
            kind.SelectedIndex = 0;

            if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
            if (!IsCurrent())
            {
                SelectedTab?.ShowStatus("The page changed. Site permissions were not changed.");
                return;
            }
            if (kind.SelectedIndex < 0 || state.SelectedIndex < 0) return;

            var value = states[state.SelectedIndex].Item2;
            await core.Profile.SetPermissionStateAsync(kinds[kind.SelectedIndex].Item2, document.Origin, value);
            if (IsCurrent())
                tab.ShowStatus(value == CoreWebView2PermissionState.Allow ? "Permission saved." :
                    "Permission saved. Close tabs with active access to end the current session.", InfoBarSeverity.Informational);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or UnauthorizedAccessException or ArgumentException)
        {
            if (!tab.Closed && SelectedTab == tab) tab.ShowStatus("Could not read or save this site's permissions.");
        }
        finally
        {
            editingSitePermissions = false;
        }
    }
}
