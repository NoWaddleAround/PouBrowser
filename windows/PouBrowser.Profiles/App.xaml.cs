using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.Web.WebView2.Core;
using Microsoft.Windows.AppLifecycle;

namespace PouBrowser;

public partial class App : Application
{
    private static readonly string DataFolder = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PouBrowser");
    private readonly HashSet<MainWindow> windows = new();
    private readonly Dictionary<Guid, BrowserHistory> histories = new();
    private readonly Dictionary<Guid, BrowserHttpsMode> httpsModes = new();
    private readonly HashSet<Guid> extensionManagers = new();
    private Task<CoreWebView2Environment>? regularEnvironment;
    private Task<CoreWebView2Environment>? privateEnvironment;
    private readonly CancellationTokenSource launchShutdown = new();
    private Mutex? launchOwner;

    public App() => InitializeComponent();

    private readonly Lazy<Blocker> requestBlocker = new(() => new Blocker(Path.Combine(DataFolder, "filters-profiles")));

    internal Blocker RequestBlocker => requestBlocker.Value;

    internal BrowserProfiles Profiles { get; } = new(Path.Combine(DataFolder, "Profiles"));

    internal BrowserBookmarks BookmarksFor(BrowserProfile profile) =>
        new(Path.Combine(DataFolder, "Bookmarks", profile.Id.ToString("N")));

    internal BrowserSession SessionFor(BrowserProfile profile) =>
        new(Path.Combine(DataFolder, "Sessions", profile.Id.ToString("N") + ".json"));

    internal BrowserSearchSettings SearchFor(BrowserProfile profile) =>
        new(Path.Combine(DataFolder, "Search", profile.Id.ToString("N") + ".txt"));

    internal BrowserHttpsMode HttpsModeFor(BrowserProfile profile)
    {
        if (!httpsModes.TryGetValue(profile.Id, out var mode))
        {
            mode = BrowserHttpsMode.Load(Path.Combine(DataFolder, "Https", profile.Id.ToString("N") + ".enabled"));
            httpsModes.Add(profile.Id, mode);
        }
        return mode;
    }

    internal BrowserHistory HistoryFor(BrowserProfile profile)
    {
        if (!histories.TryGetValue(profile.Id, out var history))
        {
            history = new BrowserHistory(Path.Combine(DataFolder, "History", profile.Id.ToString("N") + ".json"));
            histories.Add(profile.Id, history);
        }
        return history;
    }

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        var message = new BrowserLaunchMessage(StartupAddress());
        var name = BrowserLaunchRelay.Name();
        var owner = new Mutex(initiallyOwned: false, name: "Local\\" + name);
        var recoveredLaunch = false;
        if (!BrowserLaunchRelay.TryClaim(owner))
        {
            if (await BrowserLaunchRelay.TryForwardAsync(name, message) || !BrowserLaunchRelay.TryClaim(owner, 1000))
            {
                owner.Dispose();
                Exit();
                return;
            }
            recoveredLaunch = true;
        }

        launchOwner = owner;
        _ = RefreshRequestFilterAsync();
        OpenWindow(restoreSession: true, initialAddress: message.Address, recoveredLaunch: recoveredLaunch);
        var dispatcher = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        await BrowserLaunchRelay.ListenAsync(name, (launch, cancellation) =>
        {
            var handled = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            if (!dispatcher.TryEnqueue(() =>
            {
                if (cancellation.IsCancellationRequested)
                {
                    handled.TrySetResult(false);
                    return;
                }
                try
                {
                    foreach (var window in windows)
                    {
                        if (!window.IsRegularWindowFor(BrowserProfile.Default) || !window.AcceptLaunch(launch.Address))
                            continue;
                        handled.TrySetResult(true);
                        return;
                    }
                    OpenWindow(restoreSession: true, initialAddress: launch.Address);
                    handled.TrySetResult(true);
                }
                catch (Exception error) when (error is COMException or InvalidOperationException)
                {
                    handled.TrySetResult(false);
                }
            })) handled.TrySetResult(false);
            return handled.Task.WaitAsync(cancellation);
        }, launchShutdown.Token);
    }

    private async Task RefreshRequestFilterAsync()
    {
        try
        {
            await RequestBlocker.Refresh();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            System.Diagnostics.Debug.WriteLine("Could not update the browser filter lists.");
        }
    }

    private static Uri? StartupAddress()
    {
        var arguments = Environment.GetCommandLineArgs()[1..];
        if (arguments.Length > 0 && arguments[0] == BrowserAddress.ExternalLaunchOption)
            return BrowserAddress.ExternalLaunch(arguments);

        try
        {
            var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
            if (activation is { Kind: ExtendedActivationKind.Protocol })
            {
                return activation.Data is Windows.ApplicationModel.Activation.IProtocolActivatedEventArgs protocol
                    ? BrowserAddress.ExternalWebUrl(protocol.Uri?.OriginalString) : null;
            }
        }
        catch (Exception error) when (error is COMException or UriFormatException or ArgumentException)
        {
            // Invalid activation data still allows a plain launch.
        }
        return null;
    }

    internal void OpenWindow(BrowserProfile? profile = null, bool isPrivate = false, bool restoreSession = false,
        Uri? initialAddress = null, bool recoveredLaunch = false)
    {
        var target = profile ?? BrowserProfile.Default;
        var restore = restoreSession && !isPrivate && !windows.Any(window => window.IsRegularWindowFor(target));
        var window = new MainWindow(this, target, isPrivate, restore, initialAddress, recoveredLaunch);
        windows.Add(window);
        window.Closed += (_, _) =>
        {
            windows.Remove(window);
            if (windows.Count != 0) return;
            launchShutdown.Cancel();
            launchOwner?.ReleaseMutex();
            launchOwner?.Dispose();
            launchOwner = null;
        };
        window.Activate();
    }

    internal void RefreshStartPages(BrowserProfile profile)
    {
        foreach (var window in windows) window.RefreshStartPages(profile);
    }

    internal bool TryOpenExtensionManager(BrowserProfile profile) => extensionManagers.Add(profile.Id);

    internal void CloseExtensionManager(BrowserProfile profile) => extensionManagers.Remove(profile.Id);

    internal Task<CoreWebView2Environment> GetWebEnvironmentAsync(bool isPrivate)
    {
        ref var environment = ref (isPrivate ? ref privateEnvironment : ref regularEnvironment);
        if (environment is null || environment.IsFaulted || environment.IsCanceled)
        {
            // WebView2 requires separate data folders for different environment options.
            var folder = Path.Combine(DataFolder, isPrivate ? "WebView2PrivateProfiles" : "WebView2Profiles");
            var options = new CoreWebView2EnvironmentOptions { AreBrowserExtensionsEnabled = !isPrivate };
            environment = CoreWebView2Environment.CreateWithOptionsAsync("", folder, options).AsTask();
        }
        return environment;
    }
}
