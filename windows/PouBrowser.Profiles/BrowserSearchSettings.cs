using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;

namespace PouBrowser;

internal sealed record BrowserSearchDraft(Guid Id, string Name, string Keyword, string Template);

internal sealed record BrowserSearchEngine(
    string Id, string Name, string SearchPrefix, string SearchSuffix = "",
    BrowserSearchDraft? Custom = null, Uri? TemplateOrigin = null)
{
    private const string Marker = "poubrowser-search-placeholder";

    internal static BrowserSearchEngine? FromCustom(BrowserSearchDraft draft)
    {
        var name = draft.Name?.Trim();
        var keyword = draft.Keyword?.Trim().ToLowerInvariant();
        var template = draft.Template?.Trim();
        if (draft.Id == Guid.Empty || name is not { Length: > 0 and <= 60 } ||
            name.Any(c => char.IsControl(c) || char.GetUnicodeCategory(c) == UnicodeCategory.Format) ||
            keyword is not { Length: <= 24 } || keyword.Any(c => !char.IsAsciiLetterOrDigit(c) && c is not ('-' or '_')) ||
            template is not { Length: <= 2048 } || !template.StartsWith("https://", StringComparison.OrdinalIgnoreCase) ||
            template.Any(c => char.IsWhiteSpace(c) || char.IsControl(c) || c == '\\')) return null;

        var placeholder = template.IndexOf("%s", StringComparison.Ordinal);
        if (placeholder < 0 || template.IndexOf("%s", placeholder + 2, StringComparison.Ordinal) >= 0) return null;
        var marker = Marker;
        while (template.Contains(marker, StringComparison.OrdinalIgnoreCase)) marker += "-";
        var sample = template[..placeholder] + marker + template[(placeholder + 2)..];
        if (!ValidEscapes(sample) || HasDotSegment(sample) || BrowserAddress.WebUrl(sample) is not { Scheme: "https" } url)
            return null;

        var pieces = url.AbsoluteUri.Split(marker, StringSplitOptions.None);
        if (pieces.Length != 2 || !(url.AbsolutePath.Contains(marker, StringComparison.Ordinal) ||
            url.Query.Split('&').Any(pair => ContainsQueryMarker(pair, marker)))) return null;

        var custom = new BrowserSearchDraft(draft.Id, name, keyword, template);
        return new BrowserSearchEngine(custom.Id.ToString("D"), name, pieces[0], pieces[1], custom, url);
    }

    internal Uri? Search(string query)
    {
        if (TemplateOrigin is null) return BrowserAddress.SearchUrl(SearchPrefix, query);
        var address = SearchPrefix + Uri.EscapeDataString(query) + SearchSuffix;
        if (HasDotSegment(address) || BrowserAddress.WebUrl(address) is not { Scheme: "https" } destination ||
            !destination.Authority.Equals(TemplateOrigin.Authority, StringComparison.OrdinalIgnoreCase)) return null;
        return destination;
    }

    private static bool ContainsQueryMarker(string pair, string marker)
    {
        var separator = pair.IndexOf('=');
        return separator >= 0 && pair[(separator + 1)..].Contains(marker, StringComparison.Ordinal);
    }

    private static bool HasDotSegment(string address)
    {
        var authority = address.IndexOf("://", StringComparison.Ordinal) + 3;
        var start = address.IndexOfAny(new[] { '/', '?', '#' }, authority);
        if (start < 0 || address[start] != '/') return false;
        var end = address.IndexOfAny(new[] { '?', '#' }, start);
        var path = end < 0 ? address[start..] : address[start..end];
        return path.Split('/').Any(segment => segment.Replace("%2e", ".", StringComparison.OrdinalIgnoreCase) is "." or "..");
    }

    private static bool ValidEscapes(string value)
    {
        for (var index = value.IndexOf('%'); index >= 0; index = value.IndexOf('%', index + 3))
        {
            if (index + 2 >= value.Length || !Uri.IsHexDigit(value[index + 1]) || !Uri.IsHexDigit(value[index + 2]))
                return false;
        }
        return true;
    }
}

internal sealed class BrowserSearchSettings(string file)
{
    private const int MaxCustom = 32;
    private const int MaxFileBytes = 512 * 1024;
    private readonly string mutexName = "PouBrowserSearch-" + Convert.ToHexString(
        SHA256.HashData(Encoding.UTF8.GetBytes(Path.GetFullPath(file).ToUpperInvariant())));
    private static readonly IReadOnlyList<BrowserSearchEngine> Builtins = Array.AsReadOnly(new BrowserSearchEngine[]
    {
        new("duckduckgo", "DuckDuckGo", BrowserAddress.DefaultSearchPrefix),
        new("google", "Google", "https://www.google.com/search?q="),
        new("brave", "Brave Search", "https://search.brave.com/search?q="),
        new("startpage", "Startpage", "https://www.startpage.com/sp/search?query="),
        new("ecosia", "Ecosia", "https://www.ecosia.org/search?q="),
        new("bing", "Bing", "https://www.bing.com/search?q="),
    });

    internal (IReadOnlyList<BrowserSearchEngine> Entries, BrowserSearchEngine Selected) ReadOptions()
    {
        var entries = Builtins.ToList();
        string? selected = null;
        try
        {
            using var input = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            if (input.Length > MaxFileBytes) return (entries, entries[0]);
            using var reader = new StreamReader(input);
            var contents = reader.ReadToEnd();
            if (!contents.StartsWith('{')) selected = contents;
            else if (JsonSerializer.Deserialize<StoredSettings>(contents) is { } saved)
            {
                selected = saved.Selection;
                if (saved.Custom is { } custom)
                {
                    foreach (var draft in custom.Take(MaxCustom))
                    {
                        if (draft is not null && BrowserSearchEngine.FromCustom(draft) is { } engine &&
                            !entries.Any(other => other.Id == engine.Id || Conflicts(other, engine)))
                            entries.Add(engine);
                    }
                }
            }
        }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException or JsonException)
        {
            return (entries, entries[0]);
        }
        return (entries, Find(entries, selected) ?? entries[0]);
    }

    internal BrowserSearchEngine Read() => ReadOptions().Selected;
    internal IReadOnlyList<BrowserSearchEngine> Entries() => ReadOptions().Entries;
    internal Uri? Search(string query) => Read().Search(query);

    internal Uri? Destination(string input)
    {
        var text = input.Trim();
        if (text.StartsWith('@'))
        {
            var end = 1;
            while (end < text.Length && !char.IsWhiteSpace(text[end])) end++;
            if (end > 1 && end < text.Length)
            {
                if (text.Any(char.IsControl)) return null;
                var (entries, selected) = ReadOptions();
                var shortcut = text[1..end];
                var target = entries.FirstOrDefault(engine =>
                    string.Equals(engine.Custom?.Keyword, shortcut, StringComparison.OrdinalIgnoreCase));
                if (target is not null) return target.Search(text[end..].Trim());
                return BrowserAddress.Destination(text, selected.Search);
            }
        }
        return BrowserAddress.Destination(input, Search);
    }

    internal void Select(string id) => Update((entries, _) =>
        (entries, Find(entries, id) ?? throw new ArgumentException("Choose a supported search engine.", nameof(id))));

    internal void SaveCustom(BrowserSearchDraft draft, BrowserSearchDraft? original)
    {
        var engine = BrowserSearchEngine.FromCustom(draft) ?? throw new ArgumentException("Enter a valid HTTPS search URL.", nameof(draft));
        Update((entries, selected) =>
        {
            var updated = entries.ToList();
            var index = updated.FindIndex(other => other.Id == engine.Id);
            if ((index < 0 ? null : updated[index].Custom) != original || (index >= 0 && original is null))
                throw new InvalidOperationException("This search engine changed in another window. Reopen it to edit.");
            if (updated.Any(other => other.Id != engine.Id && Conflicts(other, engine)))
                throw new ArgumentException("Use a unique search engine name and shortcut.", nameof(draft));
            if (index >= 0) updated[index] = engine;
            else if (updated.Count - Builtins.Count < MaxCustom) updated.Add(engine);
            else throw new ArgumentException("This profile can store up to 32 custom search engines.", nameof(draft));
            return (updated, selected.Id == engine.Id ? engine : selected);
        });
    }

    internal void RemoveCustom(BrowserSearchDraft original) => Update((entries, selected) =>
    {
        var id = original.Id.ToString("D");
        if (Find(entries, id)?.Custom != original)
            throw new InvalidOperationException("This search engine changed in another window. Reopen it to edit.");
        return (entries.Where(engine => engine.Id != id).ToArray(), selected.Id == id ? Builtins[0] : selected);
    });

    private void Update(Func<IReadOnlyList<BrowserSearchEngine>, BrowserSearchEngine,
        (IReadOnlyList<BrowserSearchEngine> Entries, BrowserSearchEngine Selected)> edit)
    {
        using var mutex = new Mutex(initiallyOwned: false, name: mutexName);
        try
        {
            if (!mutex.WaitOne(TimeSpan.FromSeconds(2))) throw new IOException("The search settings are busy.");
        }
        catch (AbandonedMutexException)
        {
            // The previous writer left either the old snapshot or a complete replacement.
        }
        try
        {
            var current = ReadOptions();
            var updated = edit(current.Entries, current.Selected);
            Write(new StoredSettings(updated.Selected.Id, updated.Entries.Select(engine => engine.Custom)
                .OfType<BrowserSearchDraft>().ToArray()));
        }
        finally { mutex.ReleaseMutex(); }
    }

    private void Write(StoredSettings settings)
    {
        var directory = Path.GetDirectoryName(Path.GetFullPath(file))!;
        Directory.CreateDirectory(directory);
        var temporary = Path.Combine(directory, Guid.NewGuid().ToString("N") + ".tmp");
        var ownsTemporary = false;
        try
        {
            using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                ownsTemporary = true;
                JsonSerializer.Serialize(output, settings);
            }
            File.Move(temporary, file, overwrite: true);
            ownsTemporary = false;
        }
        finally
        {
            if (ownsTemporary) File.Delete(temporary);
        }
    }

    private static BrowserSearchEngine? Find(IEnumerable<BrowserSearchEngine> entries, string? id) =>
        entries.FirstOrDefault(engine => engine.Id == id);

    private static bool Conflicts(BrowserSearchEngine other, BrowserSearchEngine candidate) =>
        other.Name.Equals(candidate.Name, StringComparison.OrdinalIgnoreCase) ||
        (candidate.Custom is { Keyword.Length: > 0 } custom && other.Custom?.Keyword == custom.Keyword);

    private sealed record StoredSettings(string? Selection, BrowserSearchDraft?[]? Custom);
}
