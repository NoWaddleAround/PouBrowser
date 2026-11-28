using System.Text.Json;
using Microsoft.UI.Xaml;

namespace PouBrowser;

public partial class App : Application
{
    /// <summary>Lists, library, settings and the WebView2 profile: %LOCALAPPDATA%\PouBrowser.</summary>
    public static readonly string DataFolder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PouBrowser");

    public App() => InitializeComponent();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        // A link from another app (PouBrowser as the default browser) arrives as the first argument.
        var start = Environment.GetCommandLineArgs().Skip(1).FirstOrDefault();
        new MainWindow(start).Activate();
    }
}

/// <summary>The switches of the menu and the open tabs, as JSON in the data folder.</summary>
sealed class Settings
{
    public int Engine { get; set; }
    public bool DarkPages { get; set; }
    public bool RejectCookies { get; set; } = true;
    public bool HttpsOnly { get; set; } = true;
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
