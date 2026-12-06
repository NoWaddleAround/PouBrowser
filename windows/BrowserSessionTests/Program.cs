using System;
using System.IO;
using System.Linq;
using System.Text.Json;
using PouBrowser;

var directory = Directory.CreateTempSubdirectory("poubrowser-session-");
try
{
    var file = Path.Combine(directory.FullName, "work.json");
    var work = new BrowserSession(file);
    var personal = new BrowserSession(Path.Combine(directory.FullName, "personal.json"));
    var first = "https://example.test/a?one=1&two=" + new string('x', 5000) + "#section";
    const string selected = "http://example.test/selected";

    Check(work.Load() is null, "A new profile has no saved session");
    work.Save(new BrowserSessionSnapshot(new[] { first, null, selected }, 2));
    var restored = new BrowserSession(file).Load()!;
    Check(restored.Tabs.SequenceEqual(new[] { first, null, selected }) && restored.Selected == 2,
        "Address, tab order, blank tabs, and selection survive reopening");
    Check(personal.Load() is null, "Personal does not open Work tabs");
    const string literalHost = "https://loopback:8443/path";
    personal.Save(new BrowserSessionSnapshot(new[] { literalHost }, 0));
    Check(personal.Load()!.Tabs.Single() == literalHost, "A session keeps a validated literal hostname");

    personal.Save(new BrowserSessionSnapshot(new string?[] { null }, 0));
    work.Save(new BrowserSessionSnapshot(
        new[] { "https://user:test@example.test/private", "file:///local/private.txt", first }, 99));
    restored = work.Load()!;
    Check(restored.Tabs.SequenceEqual(new[] { null, null, first }) && restored.Selected == 2,
        "Invalid destinations become blank and a stale selection is bounded");
    Check(personal.Load()!.Tabs.SequenceEqual(new string?[] { null }),
        "Replacing Work leaves the Personal session intact");
    Check(!Directory.EnumerateFiles(directory.FullName, "*.tmp").Any(), "Saved snapshots leave no temporary files");

    try
    {
        work.Save(new BrowserSessionSnapshot(new string?[1025], 0));
        throw new InvalidOperationException("An oversized session must be rejected");
    }
    catch (InvalidDataException)
    {
        Check(work.Load()!.Tabs.SequenceEqual(restored.Tabs), "An oversized session preserves the previous snapshot");
    }

    File.WriteAllText(file, """{"Tabs":["javascript:alert(1)","https://example.test/"],"Selected":-3}""");
    restored = work.Load()!;
    Check(restored.Tabs.SequenceEqual(new[] { null, "https://example.test/" }) && restored.Selected == 0,
        "Loaded snapshots also validate addresses and selections");

    File.WriteAllText(file, "{invalid");
    Check(work.Load() is null, "An invalid snapshot falls back to a new tab");

    var share = Path.Combine(directory.FullName, "PouBrowser-Tabs-a19c4f23-d128-4c9f-b917-b26e26f191fe.json");
    File.WriteAllText(share, """{"format":1,"tabs":["https://example.com/guide?token=secret#details","https://EXAMPLE.com:443/guide","http://example.org","https://example.org/100%"]}""");
    var shared = SharedTabFile.Read(share);
    Check(shared.Select(url => url.OriginalString)
        .SequenceEqual(new[] { "https://example.com/guide", "http://example.org/", "https://example.org/100%25" }),
        "Read Android and Apple shares with query, fragment and duplicate removed");
    const string otherLiteralHost = "https://localhost:8443/path";
    SharedTabFile.Write(share, new[]
    {
        "https://example.com/guide?secret=hidden#page", "https://EXAMPLE.com:443/guide",
        "file:///private.txt", literalHost, otherLiteralHost,
    });
    Check(!File.ReadAllText(share).Contains("hidden") &&
        SharedTabFile.Read(share).Select(url => url.OriginalString)
            .SequenceEqual(new[] { "https://example.com/guide", literalHost, otherLiteralHost }),
        "Export sanitized links while keeping literal hostnames");
    var punctuationLinks = Enumerable.Range(0, 105).Select(index => "https://example.org/" + index + "/" + new string('+', 2000));
    Check(SharedTabFile.Write(share, punctuationLinks) == 100 && SharedTabFile.Read(share).Count == 100,
        "Export 100 long valid links without expansion beyond the shared file limit");
    foreach (var invalid in new[]
    {
        """{"format":true,"tabs":[]}""", """{"format":1,"format":2,"tabs":[]}""",
        """{"format":1,"tabs":["http://@example.org/",4]}""",
        """{"format":1,"tabs":["https://example.org/\u202Epage"]}""",
        """{"format":1,"tabs":["https://example.org/","javascript:alert(1)"]}""",
        new string(' ', 512 * 1024 + 1),
    })
    {
        File.WriteAllText(share, invalid);
        try
        {
            SharedTabFile.Read(share);
            throw new InvalidOperationException("Invalid share accepted");
        }
        catch (Exception error) when (error is InvalidDataException or JsonException) {}
    }
}
finally
{
    directory.Delete(recursive: true);
}

Console.WriteLine("Browser session checks passed.");

static void Check(bool condition, string description)
{
    if (!condition) throw new InvalidOperationException(description);
}
