using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace PouBrowser;

internal sealed record BrowserVisit(string Address, string Title, DateTimeOffset VisitedAt);

internal sealed class BrowserHistory(string file)
{
    private const int MaxEntries = 250;
    private const int MaxClosedTabs = 20;
    private const int MaxAddressLength = 4096;
    private const int MaxFileBytes = 8 * 1024 * 1024;
    private readonly object queueGate = new();
    private readonly string mutexName = "PouBrowserHistory-" + Convert.ToHexString(
        SHA256.HashData(Encoding.UTF8.GetBytes(Path.GetFullPath(file).ToUpperInvariant())));
    private Task pending = Task.CompletedTask;

    internal Task<IReadOnlyList<BrowserVisit>> ListAsync() => Enqueue<IReadOnlyList<BrowserVisit>>(() => Read().Visits);

    internal Task DrainAsync()
    {
        lock (queueGate) return pending;
    }

    internal Task RecordAsync(string address, string? title, DateTimeOffset visitedAt)
    {
        if (HistoryUrl(address) is not { } url) return Task.CompletedTask;
        var visit = new BrowserVisit(url.AbsoluteUri, SafeTitle(title, url), visitedAt);
        return Enqueue(() =>
        {
            var state = Read();
            if (visit.VisitedAt <= state.ClearedAt) return false;
            var key = Key(url);
            var previous = state.Visits.FindIndex(existing => Key(new Uri(existing.Address)) == key);
            if (previous >= 0)
            {
                if (state.Visits[previous].VisitedAt > visit.VisitedAt) return false;
                state.Visits.RemoveAt(previous);
            }
            state.Visits.Add(visit);
            state.Visits.Sort((left, right) => right.VisitedAt.CompareTo(left.VisitedAt));
            if (state.Visits.Count > MaxEntries) state.Visits.RemoveAt(MaxEntries);
            Write(state);
            return true;
        });
    }

    internal Task RecordClosedTabAsync(string? address, DateTimeOffset closedAt)
    {
        if (address is null || HistoryUrl(address) is not { } url) return Task.CompletedTask;
        var tab = new BrowserClosedTab(url.AbsoluteUri, closedAt);
        return Enqueue(() =>
        {
            var state = Read();
            if (tab.ClosedAt <= state.ClearedAt) return false;
            var closedTabs = state.ClosedTabs.Prepend(tab).OrderByDescending(entry => entry.ClosedAt)
                .Take(MaxClosedTabs).ToList();
            Write(state with { ClosedTabs = closedTabs });
            return true;
        });
    }

    internal Task<Uri?> TakeClosedTabAsync() => Enqueue<Uri?>(() =>
    {
        var state = Read();
        if (state.ClosedTabs.Count == 0) return null;
        var tab = state.ClosedTabs[0];
        state.ClosedTabs.RemoveAt(0);
        Write(state);
        return new Uri(tab.Address);
    });

    internal Task ClearAsync(DateTimeOffset? since = null)
    {
        var requestedAt = DateTimeOffset.UtcNow;
        return Enqueue(() =>
        {
            if (since is null)
            {
                Write(new HistoryState(requestedAt, new(), new()));
                return true;
            }

            var state = Read();
            state.Visits.RemoveAll(visit => visit.VisitedAt >= since.Value);
            state.ClosedTabs.RemoveAll(tab => tab.ClosedAt >= since.Value);
            Write(state with { ClearedAt = requestedAt > state.ClearedAt ? requestedAt : state.ClearedAt });
            return true;
        });
    }

    private Task<T> Enqueue<T>(Func<T> operation)
    {
        lock (queueGate)
        {
            var next = pending.ContinueWith(_ => WithFileLock(operation), CancellationToken.None,
                TaskContinuationOptions.None, TaskScheduler.Default);
            pending = next;
            return next;
        }
    }

    private T WithFileLock<T>(Func<T> operation)
    {
        using var mutex = new Mutex(initiallyOwned: false, name: mutexName);
        try
        {
            if (!mutex.WaitOne(TimeSpan.FromSeconds(2))) throw new IOException("The history store is busy.");
        }
        catch (AbandonedMutexException)
        {
            // A previous process exited. Published snapshots are atomic.
        }

        try { return operation(); }
        finally { mutex.ReleaseMutex(); }
    }

    private HistoryState Read()
    {
        if (!File.Exists(file)) return new HistoryState(DateTimeOffset.MinValue, new(), new());
        using var input = File.OpenRead(file);
        if (input.Length > MaxFileBytes) throw new InvalidDataException("The history file is too large.");
        var saved = JsonSerializer.Deserialize<HistoryState>(input);
        if (saved?.Visits is null) throw new InvalidDataException("The history file is invalid.");

        var visits = new List<BrowserVisit>();
        var known = new HashSet<string>(StringComparer.Ordinal);
        foreach (var visit in saved.Visits.OrderByDescending(row => row?.VisitedAt))
        {
            // ClearedAt rejects delayed writes. Older retained rows still belong in a partial snapshot.
            if (visit?.Address is null ||
                HistoryUrl(visit.Address) is not { } url || !known.Add(Key(url))) continue;
            visits.Add(new BrowserVisit(url.AbsoluteUri, SafeTitle(visit.Title, url), visit.VisitedAt));
            if (visits.Count == MaxEntries) break;
        }
        var closedTabs = new List<BrowserClosedTab>();
        if (saved.ClosedTabs is { } storedTabs)
        {
            foreach (var tab in storedTabs.OrderByDescending(row => row?.ClosedAt))
            {
                if (tab?.Address is null || HistoryUrl(tab.Address) is not { } url) continue;
                closedTabs.Add(new BrowserClosedTab(url.AbsoluteUri, tab.ClosedAt));
                if (closedTabs.Count == MaxClosedTabs) break;
            }
        }
        return new HistoryState(saved.ClearedAt, visits, closedTabs);
    }

    private void Write(HistoryState state)
    {
        var directory = Path.GetDirectoryName(Path.GetFullPath(file))!;
        Directory.CreateDirectory(directory);
        var temporary = file + ".tmp";
        // The per-profile lock lets us remove a snapshot abandoned during an earlier write.
        File.Delete(temporary);
        var ownsTemporary = false;
        try
        {
            using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                ownsTemporary = true;
                JsonSerializer.Serialize(output, state);
            }
            File.Move(temporary, file, overwrite: true);
            ownsTemporary = false;
        }
        finally
        {
            if (ownsTemporary) File.Delete(temporary);
        }
    }

    private static Uri? HistoryUrl(string address)
    {
        if (address.Length > MaxAddressLength) return null;
        var url = BrowserAddress.WebUrl(address);
        return url is not null && url.AbsoluteUri.Length <= MaxAddressLength ? url : null;
    }

    private static string Key(Uri url) => url.GetComponents(UriComponents.HttpRequestUrl, UriFormat.UriEscaped);

    private static string SafeTitle(string? title, Uri address)
    {
        if (string.IsNullOrWhiteSpace(title)) return address.Host;
        var plain = new string(title.Where(character =>
            !char.IsControl(character) && char.GetUnicodeCategory(character) != UnicodeCategory.Format)
            .Take(250).ToArray()).Trim();
        return plain.Length == 0 ? address.Host : plain;
    }

    private sealed record BrowserClosedTab(string Address, DateTimeOffset ClosedAt);
    private sealed record HistoryState(DateTimeOffset ClearedAt, List<BrowserVisit> Visits, List<BrowserClosedTab> ClosedTabs);
}
