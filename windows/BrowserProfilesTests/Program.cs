using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using PouBrowser;

var directory = Directory.CreateTempSubdirectory("poubrowser-profiles-");
try
{
    var profiles = new BrowserProfiles(directory.FullName);
    Check(profiles.List().SequenceEqual([BrowserProfile.Default]), "Default profile is available on first launch");
    Check(BrowserProfile.Default.WebViewProfileName(false) is null, "Existing default WebView profile is retained");
    Check(BrowserProfile.Default.WebViewProfileName(true) == "PouBrowserPrivate", "Existing private profile is retained");

    var work = profiles.Create("  Work  ");
    var personal = profiles.Create("Privat");
    Check(work.Name == "Work", "Name is trimmed");
    Check(work.WebViewProfileName(false) != work.WebViewProfileName(true), "Work has a separate private profile");
    Check(work.WebViewProfileName(false) != personal.WebViewProfileName(false), "Named regular profiles are distinct");
    Check(work.WebViewProfileName(true) != personal.WebViewProfileName(true), "Named private profiles are distinct");

    Reject<InvalidOperationException>(() => profiles.Create("work"));
    Reject<ArgumentException>(() => profiles.Create("DEFAULT"));
    Reject<ArgumentException>(() => profiles.Create("A\u202EB"));
    Reject<ArgumentException>(() => profiles.Create(new string('a', 65)));

    File.WriteAllText(Path.Combine(directory.FullName, Guid.NewGuid().ToString("N") + ".profile"), "Corrupt");
    var reopened = new BrowserProfiles(directory.FullName).List();
    Check(reopened.SequenceEqual([BrowserProfile.Default, personal, work]), "Profiles survive reloading and malformed records are ignored");

    var competing = await Task.WhenAll(
        Task.Run(() => TryCreate(new BrowserProfiles(directory.FullName), "Shared")),
        Task.Run(() => TryCreate(new BrowserProfiles(directory.FullName), "shared")));
    Check(competing.Count(success => success) == 1, "Concurrent creators cannot claim the same profile name");
    Check(profiles.List().Count(profile => profile.Name.Equals("Shared", StringComparison.OrdinalIgnoreCase)) == 1,
        "Exactly one concurrent profile can be reopened");
    Check(!Directory.EnumerateFiles(directory.FullName, "*.tmp").Any(), "Creation leaves no temporary records");

    foreach (var record in directory.EnumerateFiles("*.profile")) record.Delete();
    var recreated = profiles.Create("Work");
    Check(recreated.WebViewProfileName(false) != work.WebViewProfileName(false), "Recreating a missing record gets a new storage identity");
}
finally
{
    directory.Delete(recursive: true);
}

Console.WriteLine("Browser profile catalog checks passed.");

static void Check(bool condition, string description)
{
    if (!condition) throw new InvalidOperationException(description);
}

static void Reject<T>(Action attempt) where T : Exception
{
    try { attempt(); }
    catch (T) { return; }
    throw new InvalidOperationException($"Expected {typeof(T).Name}");
}

static bool TryCreate(BrowserProfiles profiles, string name)
{
    try { profiles.Create(name); return true; }
    catch (InvalidOperationException) { return false; }
}
