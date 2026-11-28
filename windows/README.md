# PouBrowser für Windows

WinUI 3 + WebView2 in C#, nach der Anleitung in `../Docs/Windows.md`. Vorlage ist die Android-App: `BrowserPolicy.cs` und `FilterEngine.cs` sind Übertragungen der Kotlin-Dateien, die Seitenskripte kommen ungeteilt aus `../ios/Ruhe/Resources` und `../android/app/src/main/assets/browser.js`.

Braucht das .NET-SDK 10 und Windows 10/11 (WebView2 ist dort schon installiert). Visual Studio ist nicht nötig:

```sh
dotnet run --project PouBrowser
dotnet run --project PouBrowser.Tests
```

Eine einzelne `.exe` zum Weitergeben (ca. 90 MB, .NET und Windows App SDK eingebaut) landet in `publish/`:

```sh
dotnet publish PouBrowser -c Release -r win-x64 --self-contained -o publish -p:PublishSingleFile=true -p:EnableMsixTooling=true -p:IncludeNativeLibrariesForSelfExtract=true -p:IncludeAllContentForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=none
```

Für ARM64-PCs `-r win-arm64`. Der erste Start dauert ein paar Sekunden länger, weil die Datei sich nach `%TEMP%\.net` entpackt. Ohne Code-Signing-Zertifikat zeigt Windows SmartScreen eine Warnung („Weitere Informationen“ › „Trotzdem ausführen“).

Die App läuft als normale `.exe` mit eingebautem Windows App SDK (`WindowsPackageType=None`). Daten, Filterlisten und das WebView2-Profil liegen in `%LOCALAPPDATA%\PouBrowser`.

Schon da:
- Tabs, private Tabs (InPrivate-Profil), Adressleiste mit Suche und Vorschlägen aus Lesezeichen und Verlauf, Tabs werden beim Neustart wiederhergestellt.
- Navigationsregeln wie auf Android: Sprünge auf fremde Seiten nur nach Klick auf genau diesen Link (`browser.js` meldet ihn), keine Sprünge in fremde Apps, `.ics` blockiert, Popups ohne Klick blockiert, Strg-Klick öffnet einen Tab im Hintergrund.
- Werbeblocker mit denselben Listen (AdGuard in der Windows-Ausgabe, EasyPrivacy, uBlock), Filterstile, Scriptlets und Extended CSS pro Seite und pro iframe, Zähler und Schalter pro Seite neben der Adressleiste.
- `privacy.js`, `autoconsent.js` (Cookie-Banner), Dark Reader, Tracking-Parameter und Umleitungslinks werden entfernt, Nur HTTPS mit Rückfall, Archiv-Angebot bei toten Seiten, Login-Fenster, Zertifikat-Warnung, Nachfrage vor Downloads.
- Edge-Entwicklertools (F12), Vollbild für Videos, Tab stumm.

Noch nicht übertragen: Lesemodus und Vorlesen, Video-Werkzeuge (`media.js`), Passwörter, Sync, Lesezeichen-Import/-Export, Element ausblenden, MSIX-Paket. Bis es eine eigene Passwortverwaltung gibt, speichert WebView2 Passwörter und Formulare selbst.
