using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using PouBrowser;

var directory = Directory.CreateTempSubdirectory("poubrowser-history-");
try
{
    var file = Path.Combine(directory.FullName, "work.json");
    var work = new BrowserHistory(file);
    var personal = new BrowserHistory(Path.Combine(directory.FullName, "personal.json"));
    var first = DateTimeOffset.UtcNow.AddHours(-1);
    const string page = "https://example.test/guide?lang=en";
    const string second = "https://example.test/guide?lang=de";

    Check((await work.ListAsync()).Count == 0, "A new profile has no history");
    await work.RecordAsync(page + "#old", "Old title", first);
    await work.RecordAsync(second, "Other page", first.AddMinutes(1));
    await work.RecordAsync(page + "#new", "A\u202EB\nC", first.AddMinutes(2));
    await work.RecordAsync(page + "#stale", "Late old visit", first);
    await work.RecordAsync("https://user:test@example.test/private", "Credentials", first);
    await work.RecordAsync("file:///local/private.txt", "Local file", first);

    var reopened = await new BrowserHistory(file).ListAsync();
    Check(reopened.Select(visit => visit.Address).SequenceEqual([page + "#new", second]), "Latest fragment and separate queries survive reload");
    Check(reopened[0].Title == "ABC", "Control and direction formatting are removed from titles");
    Check((await personal.ListAsync()).Count == 0, "History is scoped to the current profile");
    await personal.RecordAsync(page, "Personal", first);

    await Task.WhenAll(
        work.RecordAsync("https://example.test/a", "A", first.AddMinutes(3)),
        new BrowserHistory(file).RecordAsync("https://example.test/b", "B", first.AddMinutes(4)));
    Check((await work.ListAsync()).Count == 4, "Concurrent stores preserve both visits");

    var pending = work.RecordAsync("https://example.test/pending", "Pending", first.AddMinutes(5));
    await work.DrainAsync();
    Check(pending.IsCompletedSuccessfully, "Waiting on the queue finishes accepted history writes");
    var pendingBeforeClear = work.RecordAsync("https://example.test/queued", "Queued", first.AddMinutes(6));
    await work.ClearAsync();
    await pendingBeforeClear;
    await new BrowserHistory(file).RecordAsync(page, "Delayed old visit", first.AddMinutes(7));
    Check((await work.ListAsync()).Count == 0, "Queued and delayed pre-clear visits stay cleared");
    File.WriteAllText(file + ".tmp", "abandoned work snapshot");
    await work.ClearAsync();
    Check(!File.Exists(file + ".tmp"), "Clearing removes an abandoned staging snapshot for the same profile");
    Check((await personal.ListAsync()).Single().Title == "Personal", "Clearing work leaves personal history intact");

    var beforeRangeClear = DateTimeOffset.UtcNow;
    var cutoff = beforeRangeClear.AddHours(-1);
    var rangeFile = Path.Combine(directory.FullName, "range.json");
    var range = new BrowserHistory(rangeFile);
    await range.RecordAsync("https://example.test/older", "Older", cutoff.AddTicks(-1));
    await range.RecordAsync("https://example.test/boundary", "Boundary", cutoff);
    var pendingRecent = range.RecordAsync("https://example.test/recent", "Recent", beforeRangeClear);
    await range.ClearAsync(cutoff);
    await pendingRecent;
    var reopenedRange = new BrowserHistory(rangeFile);
    await reopenedRange.RecordAsync("https://example.test/delayed", "Delayed", beforeRangeClear);
    Check((await reopenedRange.ListAsync()).Select(visit => visit.Title).SequenceEqual(["Older"]),
        "Range clear keeps older visits after reopening and rejects delayed pre-clear writes");
    await reopenedRange.RecordAsync("https://example.test/new", "New", DateTimeOffset.UtcNow.AddSeconds(1));
    Check((await range.ListAsync()).Select(visit => visit.Title).SequenceEqual(["New", "Older"]),
        "Range clear still permits new visits");
    await range.ClearAsync();
    Check((await reopenedRange.ListAsync()).Count == 0, "All-time clear still removes older visits");

    var closedFile = Path.Combine(directory.FullName, "closed.json");
    File.WriteAllText(closedFile, """{"ClearedAt":"0001-01-01T00:00:00+00:00","Visits":[]}""");
    var closed = new BrowserHistory(closedFile);
    await closed.RecordClosedTabAsync(page + "#old", cutoff.AddTicks(-1));
    await closed.RecordClosedTabAsync(page + "#boundary", cutoff);
    await closed.RecordClosedTabAsync(second, beforeRangeClear);
    await closed.RecordClosedTabAsync("file:///local/hidden.txt", beforeRangeClear);
    await closed.RecordClosedTabAsync("https://name:secret@example.test/", beforeRangeClear);
    Check(await personal.TakeClosedTabAsync() is null, "Reopen never uses tabs from another profile");
    Check((await new BrowserHistory(closedFile).TakeClosedTabAsync())?.AbsoluteUri == second,
        "The most recent valid tab can be reopened after restarting");
    await closed.ClearAsync(cutoff);
    await closed.RecordClosedTabAsync(second, beforeRangeClear);
    Check((await closed.TakeClosedTabAsync())?.AbsoluteUri == page + "#old",
        "Range clear removes tabs closed at or after the cutoff and rejects delayed writes");
    Check(await closed.TakeClosedTabAsync() is null, "A reopened tab is consumed once");
    await closed.RecordClosedTabAsync(second, DateTimeOffset.UtcNow.AddSeconds(1));
    await closed.ClearAsync();
    Check(await closed.TakeClosedTabAsync() is null, "All-time clear also removes closed tabs");

    var closeTime = DateTimeOffset.UtcNow.AddSeconds(1);
    var pendingClosures = Enumerable.Range(0, 21).Select(index =>
        closed.RecordClosedTabAsync($"https://example.test/closed/{index}", closeTime)).ToArray();
    await closed.DrainAsync();
    Check(pendingClosures.All(task => task.IsCompletedSuccessfully), "Draining finishes accepted tab closures");
    var concurrentReopens = await Task.WhenAll(closed.TakeClosedTabAsync(),
        new BrowserHistory(closedFile).TakeClosedTabAsync());
    Check(concurrentReopens.Select(url => url?.AbsoluteUri).ToHashSet().SetEquals(
        new[] { "https://example.test/closed/19", "https://example.test/closed/20" }),
        "Two windows consume different tabs");
    for (var index = 18; index >= 1; index--)
        Check((await closed.TakeClosedTabAsync())?.AbsoluteUri == $"https://example.test/closed/{index}",
            "Reopen follows reverse closing order");
    Check(await closed.TakeClosedTabAsync() is null, "Only twenty closed tabs are retained");

    var afterClear = DateTimeOffset.UtcNow.AddSeconds(1);
    for (var index = 0; index < 251; index++)
        await work.RecordAsync($"https://example.test/{index}", $"Visit {index}", afterClear.AddTicks(index));
    var retained = await work.ListAsync();
    Check(retained.Count == 250 && retained[0].Title == "Visit 250" && retained[^1].Title == "Visit 1",
        "Only the 250 most recent pages are retained");

    File.WriteAllText(file, "damaged history");
    try
    {
        await work.ClearAsync(DateTimeOffset.UtcNow.AddHours(-1));
        throw new InvalidOperationException("A range clear must not replace an unreadable history file");
    }
    catch (System.Text.Json.JsonException)
    {
        Check(File.ReadAllText(file) == "damaged history", "A failed range clear preserves the original file");
    }
    await work.ClearAsync();
    Check((await work.ListAsync()).Count == 0, "Explicit clearing can recover an unreadable history file");
    Check(!Directory.EnumerateFiles(directory.FullName, "*.tmp").Any(), "Snapshots leave no temporary files after successful writes");
}
finally
{
    directory.Delete(recursive: true);
}

Console.WriteLine("Browser history checks passed.");

static void Check(bool condition, string description)
{
    if (!condition) throw new InvalidOperationException(description);
}
