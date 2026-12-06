using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using PouBrowser;

var directory = Directory.CreateTempSubdirectory("poubrowser-bookmarks-");
try
{
    var workPath = Path.Combine(directory.FullName, "work");
    var personalPath = Path.Combine(directory.FullName, "personal");
    var work = new BrowserBookmarks(workPath);
    var personal = new BrowserBookmarks(personalPath);
    const string page = "https://example.test/a?mode=1#section";

    Check(work.List().Count == 0, "A new profile has an empty bookmark list");
    Check(work.Add(page, "Work title"), "An HTTPS page can be bookmarked");
    Check(!work.Add("https://example.test/a?mode=1#other", "Changed"), "Fragments identify the same bookmark");
    Check(work.Add("https://example.test/a?mode=2", "Other query"), "Different queries identify separate bookmarks");
    Check(personal.List().Count == 0, "Work bookmarks are absent in the personal profile");
    Check(personal.Add(page, "Personal title"), "Another profile can save the same page independently");

    var saved = new BrowserBookmarks(workPath).List();
    Check(saved.Contains(new BrowserBookmark(page, "Work title")), "Reload preserves the original URL and title");
    work.Remove("https://example.test/a?mode=1");
    Check(work.List().Single().Title == "Other query", "Removing a bookmark leaves other entries intact");
    Check(personal.List().Single().Title == "Personal title", "Removing in Work leaves Personal intact");

    Reject(() => work.Add("file:///local/private.txt", "Local file"));
    Reject(() => work.Add("https://user:test@example.test/", "Credentials"));
    Check(work.Add("http://localhost:8765/", "A\u202EB\nC"), "HTTP can be bookmarked");
    Check(work.List().Any(bookmark => bookmark.Title == "ABC"), "Control and direction formatting are removed from titles");

    File.WriteAllText(Path.Combine(workPath, "broken.bookmark"), "bad data");
    Check(work.List().Count == 2, "Malformed records do not hide valid bookmarks");
    File.WriteAllText(Directory.EnumerateFiles(personalPath, "*.bookmark").Single(), "bad data");
    Check(personal.List().Count == 0, "A damaged matching record is omitted from the list");
    try
    {
        personal.Add(page, "New title");
        throw new InvalidOperationException("A damaged file must not be reported as a valid duplicate");
    }
    catch (InvalidDataException)
    {
        Check(personal.Remove(page) && personal.Add(page, "New title"), "A damaged record can be removed and re-added explicitly");
    }

    var competing = await Task.WhenAll(
        Task.Run(() => work.Add(page, "First")),
        Task.Run(() => new BrowserBookmarks(workPath).Add(page, "Second")));
    Check(competing.Count(added => added) == 1, "Concurrent saves write one record per page");
    Check(!Directory.EnumerateFiles(workPath, "*.tmp").Any(), "Successful or competing saves leave no temporary records");

    Check(work.Add("https://example.test/guide?a=1&b=2#section", "Grüße <script> & \"test\""),
        "A bookmark with HTML syntax can be saved");
    var exportPath = Path.Combine(directory.FullName, "bookmarks.html");
    File.WriteAllText(exportPath, "old export");
    new BrowserBookmarks(workPath).ExportHtml(exportPath);
    var html = File.ReadAllText(exportPath);
    Check(html.StartsWith("<!DOCTYPE NETSCAPE-Bookmark-file-1>", StringComparison.Ordinal), "Export uses the Netscape HTML format");
    Check(html.Contains("href=\"https://example.test/guide?a=1&amp;b=2#section\"", StringComparison.OrdinalIgnoreCase),
        "Export escapes query separators and retains the fragment");
    Check(html.Contains("&lt;script&gt; &amp; &quot;test&quot;"), "Bookmark titles are escaped as text");
    Check(!html.Contains("<script>", StringComparison.OrdinalIgnoreCase) && !html.Contains("New title"),
        "Export does not contain executable markup or another profile's title");
    var unrelatedPath = Path.Combine(directory.FullName, "keep.txt");
    File.WriteAllText(unrelatedPath, "keep");
    Reject(() => work.ExportHtml(unrelatedPath));
    Check(File.ReadAllText(unrelatedPath) == "keep", "Export refuses destinations outside the supported file type");
    Check(!Directory.EnumerateFiles(directory.FullName, "*.tmp").Any(), "Export leaves no temporary file after success");

    var file = Path.Combine(directory.FullName, "import.htm");
    File.WriteAllText(file, """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
        <DT><H3>Nested folder</H3>
        <DL><p>
        <DT><A HREF="https://example.test/a?mode=1#skip">Duplicate</A>
        <DT><A HREF='https://example.test/new?a=1&amp;b=2#saved' ADD_DATE="1">Grüße &amp; &lt;escaped&gt;</A>
        <DT><A HREF="javascript:alert(1)">Unsafe</A>
        <DT><A HREF="https://user:test@example.test/">Credentials</A>
        <!-- <DT><A HREF="https://example.test/comment">Commented</A> -->
        <script>const text = '</title><DT><A HREF="https://example.test/script">Script text</A>';</script>
        <div title='<DT><A HREF="https://example.test/attribute">Attribute text</A>'></div>
        </DL><p>
        </DL><p>
        """);
    var restored = BrowserBookmarks.ReadImport(file);
    Check(restored.Count == 2, "Only valid Netscape entries are read");
    Check(restored.All(bookmark => bookmark.FolderPath?.SequenceEqual(new[] { "Nested folder" }) == true),
        "Netscape HTML preserves the containing folder");
    File.WriteAllText(Directory.EnumerateFiles(personalPath, "*.bookmark").Single(),
        """{"Address":"https://example.test/a?mode=1#section","Title":"Legacy root bookmark"}""");
    var imported = personal.Import(restored);
    Check(imported is (1, 0, true), "Import preserves the existing matching bookmark");
    Check(personal.List().Contains(new BrowserBookmark(page, "Legacy root bookmark")),
        "Old bookmarks without a folder field keep their root location, title, and fragment");
    Check(personal.List().Any(bookmark => bookmark.Address == "https://example.test/new?a=1&b=2#saved" &&
        bookmark.Title == "Grüße & <escaped>" && bookmark.FolderPath?.SequenceEqual(new[] { "Nested folder" }) == true),
        "Import decodes entities and preserves the URL");
    Check(personal.Import(restored) is (0, 0, true), "Reimporting is safe");
    Check(!work.List().Any(bookmark => bookmark.Address.Contains("/new")), "Import stays in the destination profile");
    Check(BrowserBookmarks.ReadImport(exportPath).Count == work.List().Count, "Exported HTML round-trips");

    var beforeEdit = personal.List().Single(bookmark => bookmark.Address.Contains("/new"));
    var anotherWindow = new BrowserBookmarks(personalPath);
    Check(anotherWindow.Edit(beforeEdit, "Edited title", ["Research", "Inbox"]), "Edit an imported bookmark");
    Check(!personal.Edit(beforeEdit, "Outdated title", Array.Empty<string>()), "A stale editor cannot overwrite another window's changes");
    var edited = personal.List().Single(bookmark => bookmark.Address.Contains("/new"));
    Check(edited.Address == beforeEdit.Address && edited.Title == "Edited title" &&
        edited.FolderPath?.SequenceEqual(new[] { "Research", "Inbox" }) == true,
        "Editing changes metadata while preserving the original address");
    Check(personal.Edit(edited, "Edited title", Array.Empty<string>()) &&
        anotherWindow.List().Single(bookmark => bookmark.Address.Contains("/new")).FolderPath is null,
        "Clearing the folder path moves the bookmark to the main list");

    var chromium = Path.Combine(directory.FullName, "Bookmarks");
    File.WriteAllText(chromium, """
        {"version":1,"roots":{
          "bookmark_bar":{"name":"Bookmarks bar","type":"folder","children":[
            {"type":"folder","name":"Nested","children":[
              {"type":"url","name":"Grüße & <Literal>","url":"https://example.test/a?x=1&y=2#original"},
              {"type":"url","name":"Duplicate","url":"https://example.test/a?x=1&y=2#other"},
              {"type":"url","name":"Invalid","url":"file:///local/private.txt"},
              {"type":"url","name":"Malformed","url":123}
            ]}
          ]},
          "other":{"type":"folder","children":[{"type":"url","url":"http://localhost:8765/"}]}
        }}
        """);
    var chromiumRows = BrowserBookmarks.ReadImport(chromium);
    Check(chromiumRows.Count == 2 && chromiumRows[0].Address == "https://example.test/a?x=1&y=2#original" &&
        chromiumRows[0].Title == "Grüße & <Literal>" &&
        chromiumRows[0].FolderPath?.SequenceEqual(new[] { "Bookmarks bar", "Nested" }) == true &&
        chromiumRows[1] == new BrowserBookmark("http://localhost:8765/", "localhost"),
        "Chromium import preserves folder structure and skips duplicate and unsupported links");
    Check(personal.Import(chromiumRows) is (2, 0, true), "Chromium rows can be saved in the selected store");
    personal.ExportHtml(exportPath);
    var exportedFolders = BrowserBookmarks.ReadImport(exportPath);
    Check(exportedFolders.Single(bookmark => bookmark.Address.Contains("x=1")).FolderPath?.SequenceEqual(
        new[] { "Bookmarks bar", "Nested" }) == true, "HTML export restores nested folders from the saved profile");
    Check(personal.Add("https://example.test/emoji", "Unicode folder", [new string('a', 254) + "😀", "A & <B>"]),
        "Folder names can store Unicode and HTML punctuation");
    personal.ExportHtml(exportPath);
    Check(File.ReadAllText(exportPath).Contains("A &amp; &lt;B&gt;") &&
        BrowserBookmarks.ReadImport(exportPath).Single(bookmark => bookmark.Address.EndsWith("/emoji"))
            .FolderPath?.SequenceEqual(new[] { new string('a', 254) + "😀", "A & <B>" }) == true,
        "Export escapes the folder name and keeps complete Unicode characters");
    File.WriteAllText(chromium, """{"roots":{"bookmark_bar":{"type":"url","url":"https://example.test/"}}}""");
    RejectBookmarkFile(chromium);
    File.WriteAllText(chromium, """{"roots":""");
    RejectBookmarkFile(chromium);

    var damagedImportPath = Path.Combine(directory.FullName, "damaged-import");
    var damagedImport = new BrowserBookmarks(damagedImportPath);
    Check(damagedImport.Add(page, "Original"), "Seed a conflicting bookmark");
    File.WriteAllText(Directory.EnumerateFiles(damagedImportPath, "*.bookmark").Single(), "bad data");
    Check(damagedImport.Import(restored) is (1, 1, true), "An unreadable existing record does not stop the rest of the import");
    Check(damagedImport.List().Single().Address.Contains("/new"), "Later valid entries are saved");

    File.WriteAllText(file, "<html><a href=\"https://example.test/\">Web page</a></html>");
    RejectBookmarkFile(file);
    File.WriteAllText(file, "<!DOCTYPE NETSCAPE-Bookmark-file-1><DL><DT><H3>" + new string('a', 257) +
        "</H3><DL><DT><A HREF=\"https://example.test/\">Bookmark</A></DL></DL>");
    RejectBookmarkFile(file);
    using (var oversized = File.OpenWrite(file)) oversized.SetLength(8 * 1024 * 1024 + 1);
    RejectBookmarkFile(file);
}
finally
{
    directory.Delete(recursive: true);
}

Console.WriteLine("Browser bookmark checks passed.");

static void Check(bool condition, string description)
{
    if (!condition) throw new InvalidOperationException(description);
}

static void Reject(Action attempt)
{
    try { attempt(); }
    catch (ArgumentException) { return; }
    throw new InvalidOperationException("Expected the bookmark URL to be rejected");
}

static void RejectBookmarkFile(string file)
{
    try { BrowserBookmarks.ReadImport(file); }
    catch (InvalidDataException) { return; }
    throw new InvalidOperationException("Expected the bookmark file to be rejected");
}
