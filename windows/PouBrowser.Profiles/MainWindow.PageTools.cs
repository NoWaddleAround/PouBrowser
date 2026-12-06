using System;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Input;
using Microsoft.Web.WebView2.Core;
using Windows.System;

namespace PouBrowser;

public sealed partial class MainWindow
{
    private void AddOpenLinkCommand(BrowserTab tab, CoreWebView2 core, CoreWebView2ContextMenuRequestedEventArgs args)
    {
        if (tab.Closed || tab.IsPopup || SelectedTab != tab || closingForHistory) return;
        try
        {
            var target = args.ContextMenuTarget;
            if (!target.HasLinkUri || BrowserAddress.ExternalWebUrl(target.LinkUri) is not { } address) return;
            var source = core.Source;
            var open = core.Environment.CreateContextMenuItem("Open in new PouBrowser tab", null,
                CoreWebView2ContextMenuItemKind.Command);
            open.CustomItemSelected += (_, _) => DispatcherQueue.TryEnqueue(() =>
            {
                if (tab.Closed || SelectedTab != tab || tab.Core != core || closingForHistory) return;
                try
                {
                    if (core.Source == source) AddTab(initialAddress: address);
                }
                catch (Exception error) when (error is COMException or InvalidOperationException)
                {
                    if (!tab.Closed) tab.ShowStatus("Could not open the link in a new tab.");
                }
            });
            args.MenuItems.Insert(0, open);
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or NotSupportedException)
        {
            // Keep the native menu if the current WebView2 runtime cannot add the command.
        }
    }

    private async void BrowserShortcutInvoked(KeyboardAccelerator shortcut, KeyboardAcceleratorInvokedEventArgs args)
    {
        args.Handled = true;
        if (closingForHistory) return;

        var shift = (shortcut.Modifiers & VirtualKeyModifiers.Shift) != 0;
        switch (shortcut.Key)
        {
            case VirtualKey.L:
                if (Address.Focus(FocusState.Programmatic)) Address.SelectAll();
                break;
            case VirtualKey.T:
                AddTab();
                break;
            case VirtualKey.W:
                if (SelectedTab is { } tab) CloseTab(tab);
                break;
            case VirtualKey.Tab:
                var count = Tabs.TabItems.Count;
                var index = Tabs.SelectedIndex;
                if (count > 1)
                    Tabs.SelectedIndex = index < 0 ? (shift ? count - 1 : 0) : (index + (shift ? count - 1 : 1)) % count;
                break;
            case VirtualKey.N:
                app.OpenWindow(profile, isPrivate || shift);
                break;
            case VirtualKey.F:
                await FindOnPageAsync();
                break;
            case VirtualKey.P:
                PrintPage();
                break;
        }
    }

    private async void FindOnPage(object sender, RoutedEventArgs args) => await FindOnPageAsync();

    private async Task FindOnPageAsync()
    {
        var tab = SelectedTab;
        if (tab is null || tab.Closed || tab.Core is not { } core) return;

        try
        {
            var find = core.Find;
            await find.StartAsync(core.Environment.CreateFindOptions());
            if (!tab.Closed && SelectedTab != tab) find.Stop();
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or NotSupportedException)
        {
            if (!tab.Closed) tab.ShowStatus("Could not open find on page.");
        }
    }

    private void OpenDeveloperTools(object sender, RoutedEventArgs args)
    {
        var tab = SelectedTab;
        if (tab is null || tab.Closed || tab.Core is not { } core) return;

        try
        {
            core.OpenDevToolsWindow();
        }
        catch (Exception error) when (error is COMException or InvalidOperationException)
        {
            tab.ShowStatus("Could not open developer tools.");
        }
    }
}
