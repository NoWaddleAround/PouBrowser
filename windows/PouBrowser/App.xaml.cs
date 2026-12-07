using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace PouBrowser;

public partial class App : Application
{
    /// <summary>Lists, library, settings and the WebView2 profile: %LOCALAPPDATA%\PouBrowser.</summary>
    /// <remarks>POUBROWSER_DATA points a test run elsewhere, with its own instance, so it leaves the user's browser alone.</remarks>
    public static readonly string DataFolder = Environment.GetEnvironmentVariable("POUBROWSER_DATA") is { Length: > 0 } test ? test
        : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PouBrowser");

    public App() => InitializeComponent();

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        // One PouBrowser at a time: two would overwrite each other's tabs, history and settings. A second start
        // (a link from another app, PouBrowser as the default browser) hands its address to the running one.
        var main = AppInstance.FindOrRegisterForKey("PouBrowser|" + DataFolder.ToLowerInvariant());
        if (!main.IsCurrent)
        {
            await main.RedirectActivationToAsync(AppInstance.GetCurrent().GetActivatedEventArgs());
            Exit();
            return;
        }
        var window = new MainWindow(Environment.GetCommandLineArgs().Skip(1).FirstOrDefault());
        main.Activated += (_, e) =>
        {
            var line = e.Data is Windows.ApplicationModel.Activation.ILaunchActivatedEventArgs launch ? launch.Arguments : "";
            window.DispatcherQueue.TryEnqueue(() => window.Reopened(line));
        };
        window.Activate();
    }
}

/// <summary>The switches of the menu and the open tabs, as JSON in the data folder.</summary>
sealed class Settings
{
    public int Engine { get; set; }
    public bool DarkPages { get; set; }
    public bool RejectCookies { get; set; } = true;
    public bool HttpsOnly { get; set; } = true;
    /// <summary>Takes effect at the next start: the browser process gets it once.</summary>
    public bool HardwareAcceleration { get; set; } = true;
    public bool BookmarkBar { get; set; } = true;
    /// <summary>The picture-in-picture window stays in front of other windows.</summary>
    public bool PipOnTop { get; set; } = true;
    public HashSet<string> PinnedExtensions { get; set; } = [];
    /// <summary>Extension ID → its unpacked folder.</summary>
    public Dictionary<string, string> ExtensionFolders { get; set; } = [];
    public HashSet<string> LocalExtensionFolders { get; set; } = [];
    /// <summary>Sites where the ad blocker and the privacy scripts are off.</summary>
    public HashSet<string> UnfilteredSites { get; set; } = [];
    /// <summary>Sites the user chose to load without HTTPS.</summary>
    public HashSet<string> HttpSites { get; set; } = [];
    public List<string> Tabs { get; set; } = [];

    static string File => Path.Combine(App.DataFolder, "settings.json");

    public static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(System.IO.File.ReadAllText(File)) ?? new(); }
        catch (Exception e) when (e is IOException or JsonException) { return new(); }
    }

    public void Save()
    {
        Directory.CreateDirectory(App.DataFolder);
        System.IO.File.WriteAllText(File + ".next", JsonSerializer.Serialize(this));
        System.IO.File.Move(File + ".next", File, overwrite: true);
    }
}
