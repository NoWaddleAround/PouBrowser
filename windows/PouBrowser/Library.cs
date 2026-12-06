using System.Text.Json;
using System.Text.Json.Serialization;

namespace PouBrowser;

/// <summary>A bookmark or a history entry. For a bookmark <c>Time</c> is when it was added; for history the last visit.</summary>
sealed record Page(
    [property: JsonPropertyName("url")] string Url,
    [property: JsonPropertyName("title")] string Title,
    [property: JsonPropertyName("time")] long Time,
    [property: JsonPropertyName("visits")] int Visits = 0);

/// <summary>Bookmarks and history, newest first, as JSON rows in the same shape as Android's <c>Library.kt</c>.</summary>
sealed class Library(string folder)
{
    public List<Page> Bookmarks { get; private set; } = Read(Path.Combine(folder, "bookmarks.json"));
    public List<Page> History { get; private set; } = Read(Path.Combine(folder, "history.json"));

    static string Bare(string text)
    {
        var t = text.Trim().ToLowerInvariant();
        foreach (var prefix in new[] { "https://", "http://", "www." }) if (t.StartsWith(prefix, StringComparison.Ordinal)) t = t[prefix.Length..];
        return t;
    }

    /// <summary>Address suggestions: bookmarks first, then history by visits, then by the last visit. Never leaves the device.</summary>
    public static List<Page> Suggest(string query, IEnumerable<Page> bookmarks, IEnumerable<Page> history, int limit = 6)
    {
        var text = query.Trim().ToLowerInvariant();
        if (text.Length == 0) return [];
        var address = Bare(text);
        bool Hit(Page page) => page.Title.ToLowerInvariant().Contains(text) || Bare(page.Url).Contains(address);
        return bookmarks.Where(Hit)
            .Concat(history.Where(Hit).OrderByDescending(p => p.Visits).ThenByDescending(p => p.Time))
            .DistinctBy(p => p.Url).Take(limit).ToList();
    }

    public List<Page> Suggest(string query) => Suggest(query, Bookmarks, History);

    static string Key(Uri url) => url.GetLeftPart(UriPartial.Query);
    static long Now => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    public bool IsBookmarked(Uri url) => Bookmarks.Any(p => p.Url == Key(url));

    /// <summary>Adds the page, or removes it when it is already bookmarked. Returns whether it is bookmarked now.</summary>
    public bool ToggleBookmark(Uri url, string title)
    {
        var added = !IsBookmarked(url);
        Bookmarks = added ? [new Page(Key(url), title, Now), .. Bookmarks] : Bookmarks.Where(p => p.Url != Key(url)).ToList();
        Write("bookmarks.json", Bookmarks);
        return added;
    }

    public void Visited(Uri url, string title)
    {
        var address = Key(url);
        var old = History.Find(p => p.Url == address);
        var entry = new Page(address, title.Length > 0 ? title : old?.Title ?? "", Now, (old?.Visits ?? 0) + 1);
        History = [entry, .. History.Where(p => p.Url != address).Take(999)];
        Write("history.json", History);
    }

    /// <summary>A title that arrives after the page finished loading.</summary>
    public void Retitle(Uri url, string title)
    {
        var address = Key(url);
        if (title.Length == 0 || !History.Any(p => p.Url == address && p.Title != title)) return;
        History = History.Select(p => p.Url == address ? p with { Title = title } : p).ToList();
        Write("history.json", History);
    }

    public void ClearHistory()
    {
        History = [];
        Write("history.json", History);
    }

    static List<Page> Read(string path)
    {
        try
        {
            return (JsonSerializer.Deserialize<List<Page>>(File.ReadAllText(path)) ?? [])
                .Where(p => BrowserPolicy.WebUrl(p.Url) != null).ToList();
        }
        catch (Exception e) when (e is IOException or JsonException) { return []; }
    }

    public void RemoveBookmark(string url)
    {
        Bookmarks = Bookmarks.Where(p => p.Url != url).ToList();
        Write("bookmarks.json", Bookmarks);
    }

    /// <summary>Saves run one after another off the UI thread: every page visit writes the history.</summary>
    Task saving = Task.CompletedTask;

    /// <summary>Waits for the last saves, when the window closes.</summary>
    public void Flush() => saving.Wait(TimeSpan.FromSeconds(3));

    void Write(string name, List<Page> pages)
    {
        var json = JsonSerializer.Serialize(pages.Select(p => p with { Title = p.Title.Length > 250 ? p.Title[..250] : p.Title }));
        var path = Path.Combine(folder, name);
        saving = saving.ContinueWith(_ =>
        {
            Directory.CreateDirectory(folder);
            File.WriteAllText(path + ".next", json);
            File.Move(path + ".next", path, overwrite: true);
        }, TaskScheduler.Default);
    }
}
