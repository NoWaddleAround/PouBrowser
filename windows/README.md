# PouBrowser für Windows

Die beiden Windows-Projekte lassen sich separat bauen. Führe die Befehle in diesem Verzeichnis aus.

| Projekt | Start | Schwerpunkt |
|---|---|---|
| `PouBrowser/PouBrowser.csproj` | `dotnet run --project PouBrowser` | Werbeblocker, Chrome-Erweiterungen, Bild-in-Bild |
| `PouBrowser.Profiles/PouBrowser.csproj` | `dotnet run --project PouBrowser.Profiles/PouBrowser.csproj -p:Platform=x64 -r win-x64` | Benannte Profile, mehrere Fenster, Berechtigungen, Lesezeichenimport und Tab-Freigaben |

Der Profil-Build legt seinen WebView2-Speicher in `%LOCALAPPDATA%\PouBrowser\WebView2Profiles` ab. Private Fenster verwenden `%LOCALAPPDATA%\PouBrowser\WebView2PrivateProfiles` mit deaktivierten Erweiterungen. Der bestehende Build verwendet weiterhin `%LOCALAPPDATA%\PouBrowser\WebView2`. Beide erzeugen eine eigene `PouBrowser.exe`. Die Anleitung zur Standardbrowser-Registrierung in [Docs/Windows.md](../Docs/Windows.md) gilt für die EXE aus `PouBrowser.Profiles`.

## Build mit Werbeblocker und Erweiterungen

WinUI 3 + WebView2 in C#, nach der Anleitung in `../Docs/Windows.md`. Vorlage ist die Android-App: `BrowserPolicy.cs` und `FilterEngine.cs` sind Übertragungen der Kotlin-Dateien, die Seitenskripte kommen ungeteilt aus `../ios/Ruhe/Resources` und `../android/app/src/main/assets/browser.js`.

Braucht das .NET-SDK 10 und Windows 10/11 (WebView2 ist dort schon installiert). Visual Studio ist nicht nötig:

```sh
dotnet run --project PouBrowser
dotnet run --project PouBrowser.Tests
```

Eine einzelne `.exe` zum Weitergeben (ca. 110 MB, .NET und Windows App SDK eingebaut) landet in `publish/`:

```sh
dotnet publish PouBrowser -c Release -r win-x64 --self-contained -o publish -p:PublishSingleFile=true -p:EnableMsixTooling=true -p:IncludeNativeLibrariesForSelfExtract=true -p:IncludeAllContentForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:PublishReadyToRun=true -p:DebugType=none
```

Für ARM64-PCs `-r win-arm64`. Der erste Start dauert ein paar Sekunden länger, weil die Datei sich nach `%TEMP%\.net` entpackt. Ohne Code-Signing-Zertifikat zeigt Windows SmartScreen eine Warnung („Weitere Informationen“ › „Trotzdem ausführen“).

Die App läuft als normale `.exe` mit eingebautem Windows App SDK (`WindowsPackageType=None`). Daten, Filterlisten und das WebView2-Profil liegen in `%LOCALAPPDATA%\PouBrowser`.

Schon da:
- Tabs, private Tabs (InPrivate-Profil), Adressleiste mit Suche und Vorschlägen aus Lesezeichen und Verlauf, Tabs werden beim Neustart wiederhergestellt.
- Navigationsregeln wie auf Android: Sprünge auf fremde Seiten nur nach Klick auf genau diesen Link (`browser.js` meldet ihn), keine Sprünge in fremde Apps, `.ics` blockiert, Popups ohne Klick blockiert, Strg-Klick öffnet einen Tab im Hintergrund.
- Werbeblocker mit denselben Listen (AdGuard in der Windows-Ausgabe, EasyPrivacy, uBlock), Filterstile, Scriptlets und Extended CSS pro Seite und pro iframe, Zähler und Schalter pro Seite neben der Adressleiste.
- `privacy.js`, `autoconsent.js` (Cookie-Banner), Dark Reader, Tracking-Parameter und Umleitungslinks werden entfernt, Nur HTTPS mit Rückfall, Archiv-Angebot bei toten Seiten, Login-Fenster, Zertifikat-Warnung, Nachfrage vor Downloads.
- Lesezeichenleiste (Strg+Umschalt+B; Strg- oder Mittelklick öffnet einen neuen Tab, Rechtsklick entfernt).
- Chrome-Erweiterungen: Auf einer Seite im Chrome Web Store bietet PouBrowser „Hinzufügen“ an, lädt das Paket von Google, entpackt es nach `%LOCALAPPDATA%\PouBrowser\Extensions` und lädt es ins Profil. Angepinnte Erweiterungen bekommen oben rechts einen Knopf mit ihrem Fenster; das Puzzle-Menü pinnt an, schaltet ab, öffnet Optionen und entfernt. WebView2 kann nicht jede Chrome-Schnittstelle, manche Erweiterungen laufen deshalb nur teilweise. Private Tabs laufen ohne Erweiterungen.
- Edge-Entwicklertools (F12), Vollbild für Videos, Tab stumm.

Schnell und sparsam:
- Wiederhergestellte Tabs laden erst, wenn man sie anklickt. Tabs im Hintergrund melden WebView2 wenig Speicherbedarf und schlafen nach 5 Minuten (nicht, wenn sie Ton abspielen).
- Der Werbeblocker prüft die Regex-Regeln der Listen in einem Durchlauf (NonBacktracking) statt einzeln, Edges eigener Tracking-Schutz ist aus (die Listen decken ihn ab), Verlauf wird im Hintergrund gespeichert. ReadyToRun-Code startet ohne JIT.
- Hardwarebeschleunigung ist an (Chromium nutzt die Grafikkarte zum Zeichnen und für Videos). Im Menü abschaltbar, gilt nach Neustart: dann sieht Bildschirmübertragung (Discord) auch Videos, die die Grafikkarte sonst verbirgt.

Noch nicht übertragen: Lesemodus und Vorlesen, Video-Werkzeuge (`media.js`), Passwörter, Sync, Lesezeichen-Import/-Export, Element ausblenden, MSIX-Paket. Bis es eine eigene Passwortverwaltung gibt, speichert WebView2 Passwörter und Formulare selbst.
