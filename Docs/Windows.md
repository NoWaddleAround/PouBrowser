# PouBrowser für Windows – Anleitung

## Entwicklungsbuild mit mehreren Browserprofilen

Das Projekt `windows/PouBrowser.Profiles/PouBrowser.csproj` enthält den Entwicklungsbuild mit mehreren Fenstern und benannten Profilen. Der bestehende Windows-Build mit Werbeblocker, Erweiterungen und Bild-in-Bild liegt unter `windows/PouBrowser/`. Beide Projekte und ihre Startbefehle stehen in [windows/README.md](../windows/README.md). Es nutzt WinUI 3, das Windows App SDK 2.7 und die WebView2-Runtime. Für den lokalen Build werden Windows 11, das .NET 10 SDK und die WinUI-Entwicklungstools benötigt. Der Entwicklungsbuild wird ohne MSIX erstellt. Installiere zum Starten die passende Windows App Runtime und die WebView2 Evergreen Runtime, falls sie auf dem Rechner fehlen.

```powershell
dotnet run --project .\windows\BrowserAddressTests\BrowserAddressTests.csproj
dotnet run --project .\windows\BrowserProfilesTests\BrowserProfilesTests.csproj
dotnet run --project .\windows\BrowserBookmarksTests\BrowserBookmarksTests.csproj
dotnet run --project .\windows\BrowserHistoryTests\BrowserHistoryTests.csproj
dotnet run --project .\windows\BrowserSessionTests\BrowserSessionTests.csproj
dotnet build .\windows\PouBrowser.Profiles\PouBrowser.csproj -c Debug -p:Platform=x64 -r win-x64
dotnet run --project .\windows\PouBrowser.Profiles\PouBrowser.csproj -c Debug -p:Platform=x64 -r win-x64 --no-build
```

Adress-, Profilkatalog-, Lesezeichen-, Verlaufs- und Sitzungstests laufen mit dem .NET 10 SDK auch auf macOS und Linux. Auf Windows ARM64 für die App `-p:Platform=ARM64 -r win-arm64` verwenden. Die Testläufe, der Build und die folgenden Bedienprüfungen stehen noch aus.

1. Öffne eine HTTP- und eine HTTPS-Adresse, eine Domain ohne Protokoll und eine Suchanfrage. Prüfe Zurück, Vor, Neuladen und die Adresse nach einer HTTP-Weiterleitung.
2. Öffne zwei Tabs und ein zweites Fenster. Wechsle zwischen Tabs und prüfe, ob Adresse, Titel und Navigationsverlauf jeweils erhalten bleiben. Schließe einen Tab während des Ladens und danach den letzten Tab.
3. Öffne `http://localhost:8765/clicks.html` über `Scripts/popup-test/serve.py`. Ein angeklickter HTTP(S)-Link mit neuem Ziel soll in einem Tab erscheinen. Prüfe unter `/index.html` die Aktion **3 App-Schema** und einen Link zu einem registrierten externen Protokoll. Das externe Programm soll geschlossen bleiben. Prüfe auch eine Adresse mit eingebetteten Zugangsdaten.
4. Prüfe, dass ein fehlgeschlagener Seitenaufruf im betroffenen Tab angezeigt wird. Öffne im Fenstermenü **Developer tools** und prüfe im DOM-Inspektor, dass er den beim Öffnen ausgewählten Tab zeigt. Nutze `/console.html`, `/performance.html` und `/storage.html` für Konsole, Netzwerk, Performance und Website-Speicher. Öffne zwei Tabs mit verschiedenen Testseiten und prüfe die Zuordnung auch beim Wechsel und Schließen der Tabs. Wiederhole die Prüfung im privaten Fenster mit Testdaten. [Microsoft zu den WebView2-Entwicklertools](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2?view=webview2-winrt-1.0.3967.48#opendevtoolswindow)
5. Öffne `/popup-flow.html`. Ohne Eingabe darf kein zusätzlicher Tab erscheinen. Klicke **Open an authentication popup**. Der Popup-Tab soll sich nach der Rückmeldung schließen und die Ursprungsseite soll **Popup reported back to its opener** anzeigen. Klicke anschließend **Submit POST in a new tab**. Der Zieltab soll **Original POST body received** anzeigen. **Try an external popup** soll weder einen Tab noch eine Systemabfrage öffnen. Prüfe das Schließen von Opener, Popup und gesamtem Fenster während der Initialisierung. Echte Anmelde- und Zahlungsanbieter müssen separat geprüft werden. [Microsoft zur Popup-Übergabe](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2newwindowrequestedeventargs?view=webview2-winrt-1.0.4022.49)
6. Öffne `/profile-storage.html` in einem regulären Fenster und setze **Set regular marker**. Öffne über den Pfeil neben **New window** ein privates Fenster. Dessen Titel muss **PouBrowser (Private)** anzeigen. Lade dieselbe Adresse und erwarte zwei fehlende Marker. Setze **Set private marker** und öffne von dort **Open in another tab**. Beide Marker müssen `private` anzeigen. Prüfe dasselbe in einem zweiten privaten Fenster, während das erste offen ist. Klicke im regulären Fenster erneut auf **Read markers**. Beide Marker müssen weiterhin `regular` anzeigen. Schließe alle privaten Fenster, öffne ein neues und erwarte erneut zwei fehlende Marker. Starte die App neu und prüfe den erhaltenen regulären Marker. Wiederhole den Popup-Test im privaten Fenster. [Microsoft zum WebView2-Profilmodell](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/multi-profile-support)
7. Erlaube unter `/permissions.html` den Standortzugriff in einem regulären Fenster. Prüfe zuerst, dass WebView2 die Freigabe in einem frischen regulären Tab übernimmt und Windows den Zugriff erlaubt. Lade dieselbe Adresse privat. Die erste Anfrage muss erneut fragen. Verweigere sie und prüfe im regulären Fenster, dass die Freigabe weiter gilt. Schließe alle privaten Fenster und prüfe, dass ein neues privates Fenster erneut fragt. [Microsoft zum Speichern von Berechtigungsentscheidungen](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2permissionrequestedeventargs?view=webview2-winrt-1.0.4022.49)
8. Erstelle über **New window → Create browser profile…** ein Profil **Work** und ein Profil **Personal**. Setze über `/profile-storage.html` den Marker `regular` in **Default**, `work` in **Work** und `personal` in **Personal**. Öffne jedes Profil erneut über **Open browser profile…**, klicke **Read markers** und prüfe die erhaltenen Werte. Wiederhole die Prüfung nach einem Neustart. Prüfe in einem neuen Fenster des aktuellen Profils und über **Open in another tab**, dass derselbe Marker gelesen wird. Öffne je ein privates Fenster aus **Work** und **Personal** und prüfe die Trennung untereinander und von ihren regulären Fenstern. Der Katalog speichert den gewählten Profilnamen auch dann, wenn ein Profil aus einem privaten Fenster erstellt wird.
9. Öffne im Profil **Work** eine Testseite mit Query und Sprungmarke. Wähle **Bookmarks → Bookmark this page**. Speichere dieselbe Adresse mit anderer Sprungmarke und prüfe, dass es einen Eintrag gibt. Klicke **Bookmarks**, wähle den Eintrag und öffne ihn mit **Open in new tab**. Prüfe die ursprüngliche Query und Sprungmarke. Öffne die Lesezeichen nach einem App-Neustart und aus einem zweiten Fenster von **Work** erneut. Die Liste in **Personal** muss getrennt bleiben. Ein ausdrücklich gesetztes Lesezeichen aus einem privaten Fenster bleibt im zugehörigen Profil erhalten. Prüfe abschließend **Remove** und kontrolliere erneut beide Profile. Ordnerpfade aus importierten Dateien erscheinen in der Liste. Ordnerverwaltung und automatischer Sync stehen separat aus.
10. Besuche im Profil **Work** zwei Seiten, eine davon über `/hop` aus `Scripts/popup-test/serve.py`. Öffne **History** und prüfe den jüngsten Besuch und das endgültige Weiterleitungsziel. Besuche eine nicht vorhandene Seite sowie in einem privaten Fenster eine eindeutige Testadresse. Diese beiden Adressen sollen in **Work** fehlen. Prüfe die getrennte Liste in **Personal**, das Öffnen als neuer Tab und die Wiederherstellung nach App-Neustart. Schließe beim Neustarttest das letzte reguläre Fenster unmittelbar nach abgeschlossener Navigation. Teste **Clear history…** mit Abbruch sowie mit **Last hour**, **Last 24 hours**, **Last 7 days** und **All time**. Nutze ein Testprofil mit Besuchen vor und nach den Zeitgrenzen. Pro Adresse zählt der jüngste gespeicherte Besuch. Prüfe nach einem Neustart, dass ältere Besuche bei zeitbegrenztem Löschen erhalten bleiben, **Personal** seine Einträge behält und **Work** erneut Besuche aufzeichnet. Windows bewahrt pro Profil bis zu 250 zuletzt besuchte Seiten auf. Verlaufsimport steht separat aus. Von Webseiten erzeugte Tabs werden im PouBrowser-Verlauf ausgelassen. [Microsoft zu WebView2-Navigationsereignissen](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2navigationcompletedeventargs?view=webview2-winrt-1.0.3967.48)
11. Starte über `http://localhost:8765/download-range.bin` einen langsamen Download. Öffne die Downloadliste über den Abwärtspfeil und prüfe, dass sie vor dem aktiven Tab erscheint, auch nach einem Tabwechsel. Prüfe die Adressleiste und die Download-Schaltfläche in einem schmalen Fenster. Prüfe Abbrechen, Pause und Fortsetzen in der nativen Liste und vergleiche die fertige Datei mit der vollständigen Antwort. Wiederhole mit `?replace=1` und prüfe das Verhalten beim Schließen des Ursprungstabs. Prüfe die Liste aus einem zweiten Fenster desselben Profils und nach einem Neustart. **Downloads → Change download folder…** setzt den Standardordner für das reguläre Profil. Wähle unterschiedliche Ordner in **Work** und **Personal** und prüfe die nächsten Downloads und beide Ordner nach Neustart. Prüfe einen privaten Download, schließe alle privaten Fenster und vergleiche die Downloadlisten und die absichtlich gespeicherte Datei. Die Windows-Laufzeitprüfung muss klären, welche Transferaktionen der Dialog anbietet, wie lange private Einträge sichtbar bleiben und wie die Laufzeit HTTPS-Downgrades und gefährliche Dateien behandelt. [Microsoft zur Downloadliste](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2?view=webview2-winrt-1.0.3967.48#opendefaultdownloaddialog) · [Microsoft zum Downloadordner](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2profile?view=webview2-winrt-1.0.2420.47#defaultdownloadfolderpath)
12. Öffne `http://localhost:8765/permissions.html` und öffne das Verbindungssymbol neben der Adressleiste und wähle **Site permissions…**. Wähle einen einzelnen Eintrag für Kamera, Mikrofon oder Standort und speichere **Allow**, **Block** oder **Use browser default**. Prüfe die genaue Origin im Dialog sowie den Effekt in einem zweiten Fenster desselben Profils und nach einem Neustart. Vergleiche `localhost` mit `127.0.0.1` und einem zweiten Profil. Starte für den Portvergleich `python -m http.server 8766 --bind 127.0.0.1 --directory Scripts/popup-test` und verwende denselben Hostnamen auf beiden Ports. Prüfe die kombinierte Kamera-/Mikrofonanfrage, eingebettete Frames und eine verweigerte Windows-Systemfreigabe. Teste Abbrechen. Klicke **Navigate in 3 seconds**, öffne sofort den Dialog und versuche nach der Navigation zu speichern. Die veraltete Auswahl darf sich danach nicht speichern lassen, auch wenn der Host gleich blieb. Der Editor ist für reguläre Fenster auf HTTPS und HTTP-Loopback verfügbar. Private Anfragen und ein Widerruf während aktiver Aufnahme brauchen die Windows-Laufzeitprüfung. [Microsoft zu Website-Regeln in WebView2](https://learn.microsoft.com/en-ie/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2profile?view=webview2-winrt-1.0.4129.50#setpermissionstateasync)

13. Öffne in **Work** das Fenstermenü und wähle **Privacy → Tracking prevention…**. Prüfe **Balanced** in einem frischen Profil. Wähle **Strict**, öffne ein zweites Fenster von **Work** und prüfe die Auswahl erneut, auch nach Neustart. **Personal** soll seine Einstellung behalten. Prüfe die tatsächliche Wirkung mit einer Testseite, die einen von der installierten WebView2-Laufzeit erkannten Tracker lädt. [Microsoft zu Tracking-Schutzstufen](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2trackingpreventionlevel)
14. Setze in **Work** und **Personal** unterschiedliche Marker in `/profile-storage.html` und erzeuge über `/storage.html` Cache-Einträge und Service Worker. Wähle in **Work** **Privacy → Clear site data and cache…**. Brich zuerst ab und lies die Marker erneut. Bestätige anschließend das Löschen. Lade die Testseiten in beiden Profilen neu. Cookies, Local Storage, Cache Storage und Worker-Registrierungen sollen in **Work** fehlen und in **Personal** weiter vorhanden sein. Prüfe auch den HTTP-Cache mit `/performance.html` und kontrolliere in **Work** Lesezeichen, Verlauf, Downloadliste sowie die Tracking-Schutzstufe. Die beiden Aktionen im Datenschutzmenü stehen in regulären Fenstern zur Verfügung. [Microsoft zu löschbaren Website-Daten](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2browsingdatakinds)

15. Öffne `/dom-search.html` und wähle im Fenstermenü **Find on page…**. Suche nach `late search target`, wechsle zwischen Treffern und prüfe das Scrollen zum Treffer außerhalb des sichtbaren Bereichs. Prüfe eine Anfrage ohne Treffer, das Schließen der Suchleiste und einen Tabwechsel direkt nach dem Aufruf. Wiederhole den Test im privaten Fenster. [Microsoft zur nativen Seitensuche](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2find?view=webview2-winrt-1.0.3967.48)

16. Speichere in **Work** und **Personal** unterschiedliche Lesezeichen. Exportiere in **Work** über das Lesezeichenmenü **Export bookmarks…**. Brich den Dateidialog einmal ab und exportiere danach in eine HTML-Datei. Prüfe, dass ein Export auf eine bestehende Datei eine Windows-Bestätigung verlangt. Importiere die Datei in ein separates PouBrowser-Testprofil auf macOS, iOS oder Android. Nur die Lesezeichen aus **Work** sollen erscheinen. Prüfe einen Titel mit Umlaut und HTML-Sonderzeichen sowie eine URL mit mehreren Query-Parametern und Sprungmarke. Der Windows-Export schreibt Stamm-Lesezeichen und Ordner im Netscape-HTML-Format.

17. Exportiere Lesezeichen in Brave, Chrome oder PouBrowser als Netscape-HTML. Wähle unter Windows im gewünschten Profil **Import bookmarks…**. Prüfe Zielprofil, Linkanzahl und Abbrechen im Bestätigungsdialog. Bestätige den Import, öffne die Liste und prüfe Titel, Query und Sprungmarke. Prüfe die Pfade verschachtelter Ordner in der Liste. Exportiere die Lesezeichen erneut als HTML und prüfe die Ordnerstruktur in einem anderen Profil oder Browser. Ein erneuter Import soll keine Dubletten anlegen. Prüfe, dass ein vorhandener Eintrag seinen Titel behält und die Listen anderer Profile unverändert bleiben. Die Eingabedatei muss UTF-8 sein und höchstens 8 MiB sowie 50.000 unterschiedliche gültige Links enthalten.

18. Beende Brave oder Chrome und wähle unter **Import bookmarks…** die Datei `Bookmarks` aus dem gewünschten Browserprofil. Die Datei hat üblicherweise keine Endung. Prüfe Lesezeichen aus Leiste, weiteren Ordnern und Unterordnern sowie die getrennte Übernahme in **Work** und **Personal**. Die Liste zeigt die Ordnerpfade neben den Links. Wiederhole den Import und erwarte keine neuen Einträge. Prüfe auch eine unvollständige JSON-Datei. Der Import darf bestehende Lesezeichen bei einem ungültigen Dateiformat nicht ändern. Für Chromium gelten dieselben Größen- und Linkgrenzen wie für HTML. Der Import weist Dateien mit mehr als 32 benannten Ebenen oder Namen über 256 UTF-16-Codeeinheiten ab. Leere Ordner erscheinen erst, wenn sie einen übernommenen Link enthalten. Bei gleicher Adresse zählt der erste Eintrag. Bereits vorhandene Lesezeichen behalten Titel und Ordnerpfad.

19. Öffne in **Work** und **Personal** jeweils einen neuen Tab. Gib im Suchfeld eine URL ein und drücke die Eingabetaste. Öffne einen weiteren Tab und starte mit **Go** eine Suche. Beide Aktionen sollen im aktuellen Tab bleiben. In einem Profil ohne Lesezeichen sollen die letzten Besuche erscheinen. Öffne dort zwei Starttabs in verschiedenen Fenstern und lösche den Verlauf über **Last hour**. Beide Starttabs sollen nur die älteren Besuche zeigen. Nach **All time** soll die Liste in beiden Fenstern leer sein. Andere Profile behalten ihre Einträge. Lege ein Lesezeichen ab und öffne einen neuen Tab. Klicke den Lesezeichen-Schnellzugriff und prüfe das vollständige Ziel. Vergleiche die Schnellzugriffe in beiden Profilen und prüfe, dass ein privater neuer Tab nur das Suchfeld zeigt. Öffne einen Link aus einem Popup und einen Link aus dem Verlauf. Beide müssen direkt laden. Prüfe die Tastaturbedienung und ein schmales Fenster.

20. Öffne in **Default**, **Work** und **Personal** unterschiedliche reguläre Tabs. Wähle jeweils einen mittleren Tab, inklusive eines leeren Starttabs. Öffne in **Work** zusätzlich ein Anmelde-Popup und parallel ein privates Fenster. Schließe die Fenster regulär und starte PouBrowser neu. **Default** öffnet die zuletzt geschlossene reguläre Fensterbelegung. **Open browser profile…** lädt die Belegung von **Work** oder **Personal**, wenn in derselben App-Instanz für dieses Profil kein reguläres Fenster offen ist. Prüfe Reihenfolge, Auswahl, leere Tabs sowie Adressen mit Query und Sprungmarke. Private Seiten und von Webseiten erzeugte Tabs, einschließlich Popups und Links mit neuem Ziel, werden bei der Sitzungswiederherstellung ausgelassen. **New window** startet mit einem frischen Tab. Öffne mehrere gespeicherte Tabs, schließe das Fenster erneut ohne jeden Tab auszuwählen und prüfe, dass auch die noch nicht geladenen Tabs erhalten bleiben. Die Sitzungsdatei hat Platz für bis zu 1.024 Tabs und 32 MiB. Bei Überschreitung bleibt die vorherige Sitzung erhalten.

21. Schließe in **Work** zwei reguläre Tabs mit unterschiedlichen Adressen, Query und Sprungmarke. Wähle im Fenstermenü **Reopen closed tab** und danach **Strg+Umschalt+T**. Die beiden Seiten sollen in umgekehrter Schließreihenfolge erscheinen. Prüfe die Tastenkombination bei Fokus in der Adressleiste und in einer Webseite, auch bei zwei schnellen Aufrufen. Jede Betätigung soll genau einen Tab wieder öffnen. Wiederhole in einem zweiten Fenster von **Work** und nach dem Neustart. **Personal** darf keine geschlossenen Tabs aus **Work** öffnen. Leere Starttabs, private Tabs und Popups erscheinen nicht in der Liste. Lösche den Verlauf über **Last hour** beziehungsweise **All time** und prüfe, dass sich passende Tabs danach nicht mehr öffnen lassen. PouBrowser speichert bis zu 20 geschlossene Web-Tabs pro Profil.

22. Wähle in **Work** unter **Search engine…** einen anderen Anbieter als DuckDuckGo. Brich mit **Cancel** ab und prüfe, dass die Suche weiter DuckDuckGo verwendet. Wiederhole die Auswahl mit **Save**. Suche mit Sonderzeichen in der Adressleiste und auf der Startseite. Beide Suchfelder sollen den ausgewählten Anbieter verwenden. Gib auch eine vollständige Webadresse ein. Sie soll direkt laden. Prüfe dieselbe Wahl in einem zweiten Fenster von **Work** und nach einem Neustart. **Personal** muss seinen bisherigen Anbieter behalten. Ein privates Fenster nutzt die Einstellung des zugehörigen Profils. Die Auswahl ist nur im regulären Fenster verfügbar.

23. Füge in **Work** über **Search engine… → Manage… → Add…** einen Anbieter mit `https://example.test/search?lang=de&q=%s` und dem Kürzel `wiki` hinzu. Prüfe die Zielvorschau und die einmalige Suche mit `@wiki Straße & a/b`. Wähle den Anbieter anschließend als Standard. Prüfe einen zweiten Tab, ein zweites Fenster, den Neustart und das Profil **Personal**. Bearbeite die Adresse zu `https://example.test/search/%s` und prüfe kodierte Schrägstriche sowie die Ablehnung von `@wiki ..`. HTTP, Platzhalter im Host und doppelte Namen oder Kürzel müssen abgelehnt werden. Entferne den aktiven eigenen Anbieter und prüfe DuckDuckGo als neuen Standard. Die Verwaltung ist in privaten Fenstern ausgeblendet.

24. Starte den Entwicklungsbuild mit `dotnet run --project .\windows\PouBrowser.Profiles\PouBrowser.csproj -c Debug -p:Platform=x64 -r win-x64 -- --open-url "https://example.org/?a=1&b=2#section"`. Der Link soll im regulären Standardprofil mit beiden Parametern und Sprungmarke im ausgewählten Tab erscheinen. Die gespeicherten Tabs sollen in ihrer bisherigen Reihenfolge davor stehen. Starte denselben Befehl erneut, während PouBrowser läuft. Der Link soll genau einmal in einem vorhandenen regulären Fenster des Standardprofils erscheinen. Der Prozess des zweiten Starts soll sich beenden. Wiederhole bei minimiertem Browser und während eine andere App im Vordergrund ist. Ist nur ein privates oder ein anderes Profilfenster offen, soll PouBrowser ein reguläres Fenster des Standardprofils öffnen. Prüfe einen HTTP-Link, einen Start ohne Argumente, einen Link mit Zugangsdaten, ein Fremdprotokoll, zusätzliche Argumente und einen Link unmittelbar beim Schließen des letzten Fensters. Bei ungültiger Aktivierung darf keine Suchanfrage entstehen. Die Weiterleitung nutzt die aktuelle Windows-Desktopsitzung und dieselbe Berechtigungsstufe.

25. Öffne `http://localhost:8765/tab-audio.html` in zwei Tabs. Wähle unterschiedliche Töne und starte beide. Beide Tabs sollen ein Lautsprechersymbol anzeigen. Öffne auf dem Hintergrundtab das Kontextmenü und wähle **Mute tab**. Der andere Ton muss hörbar bleiben. Im stummgeschalteten Tab soll die Wiedergabezeit weiterlaufen und das Symbol auf stumm wechseln. Wähle **Unmute tab** über die Kontextmenütaste am fokussierten Tab und prüfe den Ton. Prüfe auch das Stoppen der Testtöne, Navigation im stummgeschalteten Tab, Schließen und erneutes Öffnen sowie ein privates Fenster. Ein neu erstellter Tab startet ohne Stummschaltung. [WebView2-Audiostatus](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2?view=webview2-winrt-1.0.4022.49#ismuted)

26. Prüfe **Strg+L** zum Markieren der Adresse, **Strg+T** zum Öffnen und **Strg+W** zum Schließen eines Tabs. Der letzte Tab wird beim Schließen durch einen neuen Starttab ersetzt. **Strg+Tab** und **Strg+Umschalt+Tab** wechseln zyklisch durch die Tabs. **Strg+N** öffnet ein Fenster im aktuellen Profil und behält den Privatmodus bei. **Strg+Umschalt+N** öffnet ein privates Fenster. **Strg+F** öffnet die Seitensuche des aktiven Tabs. Wiederhole mit Fokus in der Adressleiste, in der Tab-Leiste, auf der Webseite und in einem Website-Eingabefeld. Jede Tastenkombination soll genau eine Aktion auslösen. Prüfe **Strg+Umschalt+T** separat. [Brave-Tastenkürzel](https://support.brave.app/hc/en-us/articles/360032272171-What-keyboard-shortcuts-can-I-use-in-Brave) · [WinUI-Tastenkürzel](https://learn.microsoft.com/en-us/windows/apps/develop/input/keyboard-accelerators)

27. Öffne eine Testseite mit `?utm_source=fixture&x=a%2Bb&fbclid=fixture#abschnitt`. Wähle im Kontextmenü des Tabs **Copy clean page link** und füge den Link in einen Texteditor ein. Er soll `?x=a%2Bb#abschnitt` enthalten, während die Adresse im Tab unverändert bleibt. Wiederhole mit doppelten Parametern, einem Hintergrundtab, einem privaten Tab und per Kontextmenütaste. Prüfe, dass die App keine Einträge im Windows-Zwischenablageverlauf oder in der geräteübergreifenden Synchronisierung erzeugt. Anmeldepfade und Links mit bekannten Token- oder Signaturparametern werden unverändert kopiert. Für Startseiten und Anmelde-Popups steht der Befehl nicht zur Verfügung. [Brave zum bereinigten Kopieren](https://support.brave.app/hc/de/articles/9982188779405-Was-bedeutet-bereinigten-Link-kopieren) · [Windows-Zwischenablage](https://learn.microsoft.com/en-us/uwp/api/windows.applicationmodel.datatransfer.clipboard.setcontentwithoptions?view=winrt-28000)

28. Öffne in einem frischen Profil `/popup-flow.html` und schließe den Popup-Test mit der Rückmeldung an die Ausgangsseite ab. Sende danach das POST-Formular ab. Im PouBrowser-Verlauf soll die Ausgangsseite erscheinen. Die Adressen `/popup-flow.html?child` und `/popup-flow-post` sollen weder im Verlauf noch unter **Reopen closed tab** oder in den Schnellzugriffen erscheinen. Prüfe danach `/clicks.html`. Öffne einen Link mit neuem Ziel einmal per Klick und danach per Rechtsklick mit **Open in new PouBrowser tab**. Nur der über das Kontextmenü geöffnete Tab soll im Verlauf und in der Sitzung erscheinen. Im privaten Fenster muss auch dieser Tab privat bleiben. Prüfe Tastaturbedienung sowie das Fehlen des Befehls bei Fremdprotokollen, Links mit Zugangsdaten und aus Popups heraus. Die Abnahme betrifft PouBrowsers Verlauf und Sitzungsdateien. [WebView2-Kontextmenüs](https://learn.microsoft.com/en-us/microsoft-edge/webview2/how-to/context-menus)

29. Öffne eine HTTP-Testseite und danach eine gültige HTTPS-Seite. Prüfe Verbindungssymbol, Tooltip und die angezeigte Website samt Sonderport. Öffne anschließend einen HTTPS-Testserver mit einem selbstsignierten, nicht vertrauenswürdigen Zertifikat. PouBrowser soll den Fehler mit dem betroffenen Host zeigen und die Verbindung ablehnen. Prüfe einen Zertifikatsfehler nach einer HTTPS-Weiterleitung und einen mit ungültigem Zertifikat geladenen Unterframe. Der Unterframe darf den Verbindungsstatus der Hauptseite nicht ändern. Prüfe schnelle Navigationen, Tabwechsel, private Tabs und einen Wechsel beim Öffnen der Website-Berechtigungen. Bei privaten Tabs und Zertifikatsfehlern darf der Dialog keine Website-Berechtigungen zur Bearbeitung anbieten. [WebView2-Zertifikatsprüfung](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2servercertificateerroraction?view=webview2-winrt-1.0.3967.48)

30. Öffne in **Work** reguläre Tabs mit Query und Sprungmarke sowie ein Anmelde-Popup. Wähle **New window → Tab shares → Export tabs in this window…**. Der Export soll nur reguläre Webadressen dieses Fensters enthalten. Lege die Datei mit dem vorgeschlagenen Namen `PouBrowser-Tabs-<UUID>.json` in den eingerichteten Sync-Ordner auf macOS, iOS oder Android. Öffne sie dort über die Tab-Freigaben. Wähle in Windows unter **Open tab share…** eine Datei aus dem Sync-Ordner eines anderen Geräts. Prüfe die Vorschau, brich ab und bestätige anschließend in einem zweiten Versuch. Die bereinigten Links sollen in **Work** in der Reihenfolge der Datei öffnen. Prüfe ein privates Fenster, eine Datei mit Fremdprotokoll, doppelte Ziele und die Grenzen von 512 KiB, 100 Links und 2.048 UTF-8-Bytes pro URL. Jede von Windows exportierte Datei ist eine eigene Momentaufnahme.

31. Wähle in **Bookmarks** ein importiertes Lesezeichen und danach **Edit selected bookmark…**. Ändere Titel und Pfad. Jede Zeile im Pfadfeld steht für eine Ordnerebene. Prüfe Abbrechen, Speichern und Verschieben in die Hauptliste mit leerem Pfad. Zieladresse, Query und Sprungmarke müssen erhalten bleiben. Öffne denselben Eintrag in zwei Fenstern. Nach dem Speichern im ersten Fenster soll der veraltete Editor im zweiten Fenster keine Änderung überschreiben. Prüfe die Startseiten desselben Profils nach Bearbeiten, Importieren, Hinzufügen und Entfernen. Andere Profile und private Startseiten dürfen keine fremden Lesezeichen anzeigen.

32. Öffne zwei unterschiedliche Testseiten. Wähle im Fenstermenü **Print…** und prüfe, dass die WebView2-Druckvorschau den aktiven Tab zeigt. Wiederhole mit **Strg+P** bei Fokus in der Adressleiste und in der Webseite. Über **Save page as PDF…** speichere denselben Tab und prüfe Text und Layout im PDF. Teste Abbrechen, einen unbeschreibbaren Zielordner und eine vorhandene Testdatei. Ändere die Testdatei in einem zweiten Fenster während des Renderns. Prüfe Navigation, Tabwechsel mit Rückkehr zum Ausgangstab und Schließen während Dateiauswahl oder Rendern. Ohne gültigen Seitenkontext darf die Zieldatei nicht geändert werden. Prüfe den direkten Export zusätzlich in einem privaten Tab. Auf Startseiten, nach Zertifikatsfehlern und in Anmelde-Popups sind die Menüeinträge deaktiviert. [Drucken und PDF mit WebView2](https://learn.microsoft.com/en-us/microsoft-edge/webview2/how-to/print)


33. Beende den Profil-Build in einem Windows-Testkonto. Lege in `%LOCALAPPDATA%\PouBrowser\filters-profiles\adguard-base-0.txt` die Testregel `||127.0.0.1^$image` ab. Starte `Scripts/popup-test/serve.py` und öffne `http://127.0.0.1:8765/clicks.html`. Die Seite soll laden, das Testbild soll im Netzwerk-Tab der Entwicklertools mit `403 Blocked by PouBrowser` erscheinen. Deaktiviere **Block ads and trackers in this tab** im Fenstermenü. Im Netzwerk-Tab darf die Umschaltung keine Navigation auslösen. Lade dann manuell neu. Das Bild soll erscheinen. Wiederhole die Prüfung in einem neuen Tab, einem benannten Profil und einem privaten Fenster. Prüfe, dass frische Tabs geschützt starten. Die Umschaltung gilt für künftige Anfragen im aktiven Tab. Dokumentnavigation sowie Anfragen mit eigenem Shared- oder Service-Worker-Kontext bleiben vom Filter ausgenommen. WebView2 ordnet Anfragen dedizierter Worker und das Startskript eines Shared Workers dem Dokument zu. Wiederhole danach den Popup- und POST-Test aus Schritt 5.

34. Lege in einem Windows-Testkonto die Host-Zuordnung `127.0.0.1 insecure.poubrowser.test` an. Starte `Scripts/popup-test/serve.py` und öffne `http://127.0.0.1:8765/https-mode.html`. Prüfe zuerst bei ausgeschaltetem **Require HTTPS for pages**, dass Link, Popup, Weiterleitung, Frame und POST den Server erreichen. Schalte den Modus in **Work** ein und wiederhole alle fünf Schritte vom Testdokument aus. Die Seite auf der Loopback-Adresse muss weiterhin laden. Das Serverlog darf bei aktivem Modus nur die ursprüngliche Loopback-Anfrage für die Weiterleitung zeigen, keine nachgelagerten HTTP-Anfragen an die Testdomain. Für den Frame ist eine lokale `403 HTTPS required`-Antwort zu erwarten. Öffne anschließend eine gültige öffentliche Testseite über ihre HTTP-Adresse und prüfe das HTTPS-Ziel samt Pfad und Query. Prüfe dieselbe Adressänderung über ein Lesezeichen. Schalte den Modus im Profil **Default** ein und prüfe einen externen Browserstart bei laufender und bei geschlossener App. Stelle danach die vorherige Einstellung von **Default** wieder her. Ein Zertifikatsfehler darf keinen zweiten Versuch über HTTP auslösen. Prüfe **Work** in einem zweiten Fenster und nach Neustart sowie **Personal** mit unabhängiger Einstellung. Das private Fenster übernimmt den Startwert von **Work**. Änderungen dort gelten für dieses Fenster bis zum Schließen. Entferne den Testeintrag aus der Hosts-Datei nach der Abnahme. [Abbrechen einer WebView2-Navigation](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2navigationstartingeventargs?view=webview2-winrt-1.0.4022.49#cancel)

35. Öffne in **Work** das Fenstermenü **Extensions…**. Wähle **Load folder…** und den Ordner `Scripts/extension-test`. Brich zuerst im Bestätigungsdialog ab. Die Liste soll leer bleiben und die Testseite ohne grünen Balken laden. Bestätige im zweiten Versuch. Prüfe den Eintrag **PouBrowser Test** und den Balken auf `http://127.0.0.1:8765/clicks.html`. Öffne dieselbe Seite in einem zweiten Fenster von **Work**, in **Personal** und in einem privaten Fenster aus **Work**. Der Balken darf nur in regulären **Work**-Fenstern erscheinen. Prüfe Aktivieren, Deaktivieren und Entfernen, jeweils mit erneutem Laden der Testseite und einem Neustart. Prüfe die Ablehnung eines Ordners ohne Manifest, eines UNC-Pfads, eines eingebundenen Netzlaufwerks und eines verknüpften Ordners. Schließe in einem weiteren Versuch den Ursprungstab während des Ordnerdialogs. Das Profil darf dabei unverändert bleiben. Nach dem Entfernen bleibt der Quellordner bestehen. Wiederhole die Tests zu privatem Speicher, Berechtigungen und Popups aus den Schritten 5 bis 8 mit der getrennten privaten WebView2-Umgebung. Store-Installationen, Erweiterungs-Popups und Tastenkürzel benötigen weitere Arbeit. [WebView2-Erweiterungen pro Profil](https://learn.microsoft.com/en-us/microsoft-edge/webview2/reference/winrt/microsoft_web_webview2_core/corewebview2profile?view=webview2-winrt-1.0.3405.78#addbrowserextensionasync)

Für Schritt 35 ließen sich die gepinnten NuGet-Abhängigkeiten auflösen. Der gesamte C#-Code des Profil-Builds wurde auf macOS gegen die WinUI- und WebView2-Referenzen mit temporären XAML-Felddeklarationen kompiliert. Der native Build stoppt auf macOS an `XamlCompiler.exe`. Die Erweiterungs- und Profilisolation müssen unter Windows geprüft werden.

### Standardbrowser für Weblinks prüfen

Führe die Prüfung unter Windows 11 mit einem Testbenutzer und einer gebauten `PouBrowser.exe` an einem festen lokalen Pfad aus. Prüfe x64 und ARM64 jeweils mit passender Windows App Runtime und WebView2 Evergreen Runtime.

```powershell
$browser = 'C:\Apps\PouBrowser\PouBrowser.exe'
.\windows\Register-PouBrowser.ps1 -Executable $browser -WhatIf
.\windows\Register-PouBrowser.ps1 -Executable $browser
Start-Process 'ms-settings:defaultapps?registeredAppUser=PouBrowser'
```

1. Nach `-WhatIf` darf sich die Liste der Standard-Apps nicht ändern. Nach der Registrierung muss Windows PouBrowser für **HTTP** und **HTTPS** anbieten. Der bisherige Browser bleibt gewählt, bis du die Zuordnung in Windows ausdrücklich änderst.
2. Wähle PouBrowser für beide Protokolle. Öffne einen HTTP- und einen HTTPS-Link aus einer anderen App, einmal bei geschlossenem und einmal bei geöffnetem PouBrowser. Prüfe Ziel, Query, Sprungmarke und das reguläre Standardprofil. Eine laufende private Ansicht darf sich dabei nicht ändern.
3. Registriere denselben Build erneut. Lege dann eine zweite Kopie an und registriere deren Pfad. Der Rückbau mit dem alten Pfad muss die neuere Registrierung erhalten. Wähle anschließend den bisherigen Browser wieder in Windows. Entferne die PouBrowser-Zuordnung mit exakt dem zuletzt registrierten Pfad.

```powershell
$replacement = 'C:\Apps\PouBrowser-Next\PouBrowser.exe'
.\windows\Register-PouBrowser.ps1 -Executable $replacement
.\windows\Register-PouBrowser.ps1 -Executable $browser -Action Unregister # Erwartet eine Ablehnung
# Den bisherigen Browser wieder in Windows wählen
.\windows\Register-PouBrowser.ps1 -Executable $replacement -Action Unregister
```

Die Registrierung gilt für den ungepackten Entwicklungsbuild und nur für Weblinks. Installationspaket, Signatur und lokale HTML-Dateien stehen separat aus. [Microsoft zur Browserregistrierung](https://learn.microsoft.com/en-us/windows/win32/shell/default-programs#becoming-the-default-browser) · [Microsoft zur Standard-App-Auswahl](https://learn.microsoft.com/en-us/windows/apps/develop/launch/launch-default-apps-settings)

Stand: 28.11.2026. Diese Anleitung beschreibt, wie eine Windows-Version von PouBrowser entsteht, die so arbeitet wie die Android-App.

## 1. Wo der Code liegt

| Teil | Ordner | Sprache |
|---|---|---|
| iPhone, iPad, Mac | `ios/` (Xcode-Projekt `Ruhe.xcodeproj`, Code in `ios/Ruhe/`) | Swift, SwiftUI, WKWebView |
| Android | `android/` (Gradle, Code in `android/app/src/main/java/com/nowaddlearound/poubrowser/`) | Kotlin, Android WebView |
| Windows | `windows/PouBrowser/`, `windows/PouBrowser.Profiles/` | C#, WinUI 3, WebView2 |
| Gemeinsame Seiten-Skripte | `ios/Ruhe/Resources/` (Android lädt diesen Ordner mit) | JavaScript |
| Hilfsskripte | `Scripts/` | Python, Swift, Shell |

Das Git-Repository ist `https://github.com/NoWaddleAround/PouBrowser` (Lizenz GPL-3.0, `LICENSE`).

## 2. Welcher Weg

**WinUI 3 + WebView2, in C# (.NET).**

- WebView2 ist die Chromium-Engine von Microsoft Edge. Android-WebView ist ebenfalls Chromium. Deshalb ist die **Android-App die Vorlage**: Regeln, Werbeblocker und Skripte lassen sich fast 1:1 übertragen.
- Auf Windows 10 und 11 ist die WebView2-Laufzeit schon installiert. Sie aktualisiert sich selbst, wie Edge.
- WinUI 3 ist Microsofts aktuelle Oberfläche (Fluent Design). Die App lässt sich als MSIX in den Microsoft Store bringen.

Andere Wege, kurz:
- **Tauri** (Rust, auch WebView2): wird nur dann leichter, wenn man Rust schon kann.
- **Electron**: liefert ein eigenes Chromium mit. Die App wird groß (über 100 MB) und muss jedes Chromium-Update selbst ausliefern.

## 3. Was man braucht

- **Einen Windows-11-PC.** Auf diesem Mac (Apple Silicon) geht auch eine VM: Parallels Desktop oder UTM mit Windows 11 ARM. WinUI 3 läuft auf ARM64 und auf x64.
- **Visual Studio 2022 Community oder neuer** (kostenlos) mit diesen Workloads:
  - „.NET-Desktopentwicklung“
  - „WinUI-Anwendungsentwicklung“ (enthält das Windows App SDK)
- **Git**, um das Repository zu klonen.

## 4. Projekt anlegen

1. Repository klonen.
2. In Visual Studio ein neues Projekt anlegen: **„Leere App, gepackt (WinUI 3 in Desktop)“**, Name `PouBrowser`, Ordner `windows/` neben `ios/` und `android/`.
3. NuGet-Paket **`Microsoft.Web.WebView2`** in der neuesten stabilen Version hinzufügen. `Microsoft.WindowsAppSDK` bringt die Vorlage schon mit.
4. Die gemeinsamen Skripte einbinden, ohne sie zu kopieren. In `windows/PouBrowser/PouBrowser.csproj`:

```xml
<ItemGroup>
  <Content Include="..\..\ios\Ruhe\Resources\*.js;..\..\ios\Ruhe\Resources\*.json;..\..\ios\Ruhe\Resources\licenses.txt"
           Link="Resources\%(Filename)%(Extension)" CopyToOutputDirectory="PreserveNewest" />
</ItemGroup>
```

Damit hat Windows dieselben Dateien wie iOS und Android:
- `privacy.js` (Ping, Fingerprint-Rauschen, Zwischenablage)
- `autoconsent.js` (Cookie-Banner)
- `media.js` (Video-Werkzeuge, Medien-Langdruck)
- `readability.js` (Lesemodus)
- `darkreader.js` (dunkle Seiten)
- `scriptlets.corelibs.json`, `extended-css.min.js` (Filterregeln mit Skripten)

## 5. Android → WebView2: was wohin gehört

| Android (`BrowserSession.kt` u. a.) | WebView2 (`CoreWebView2`) |
|---|---|
| `shouldOverrideUrlLoading` (Navigation erlauben/sperren) | `NavigationStarting` (`e.Cancel`, `e.IsUserInitiated`, `e.IsRedirected`); für Frames `FrameNavigationStarting` |
| `onCreateWindow` (Popups) | `NewWindowRequested`: `e.Handled = true` sperrt, `e.NewWindow` macht einen Tab daraus |
| `shouldInterceptRequest` (Werbeblocker) | `AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All)` + `WebResourceRequested` → `e.Response = env.CreateWebResourceResponse(null, 403, "Blocked", "")` |
| `WebViewCompat.addDocumentStartJavaScript` | `AddScriptToExecuteOnDocumentCreatedAsync(script)` (läuft auch in iframes) |
| `WebMessageListener` (`pouPrivacy`, `pouMedia` …) | Seite: `chrome.webview.postMessage(...)`; App: `WebMessageReceived`, für iframes `FrameCreated` → `frame.WebMessageReceived` |
| `onReceivedHttpAuthRequest` | `BasicAuthenticationRequested` (`e.Response.UserName/Password`, `e.Cancel`) |
| `onReceivedSslError` | `ServerCertificateErrorDetected` (`e.Action = AlwaysAllow` oder `Cancel`) |
| Private Tabs (eigenes Profil) | `env.CreateCoreWebView2ControllerOptions()` mit `IsInPrivateModeEnabled = true` |
| Downloads | `DownloadStarting` |
| Kamera, Mikrofon, Standort | `PermissionRequested` |
| Langdruck-/Rechtsklick-Menü | `ContextMenuRequested` |
| Tab stummschalten | `IsMuted`, `IsDocumentPlayingAudio` |
| „Seite reagiert nicht“, Absturz | `ProcessFailed` (`RenderProcessUnresponsive`, `RenderProcessExited`) |
| `evaluateJavascript` | `ExecuteScriptAsync` (nur Hauptframe), für einen iframe `CoreWebView2Frame.ExecuteScriptAsync` |

**Wichtiger Unterschied:** `AddScriptToExecuteOnDocumentCreatedAsync` kennt keine Ursprungs-Liste wie Android (`setOf(origin)`). Seitenbezogene Skripte (Filterregeln pro Seite) setzt man deshalb wie unter iOS:
- in `NavigationStarting` des Hauptframes das alte Skript mit `RemoveScriptToExecuteOnDocumentCreated(id)` entfernen und das neue hinzufügen;
- in iframes prüft das Skript `location.hostname` selbst.

## 6. Grundgerüst (C#)

```csharp
using Microsoft.Web.WebView2.Core;

// In MainWindow, nachdem das WebView2-Steuerelement "Web" geladen ist:
await Web.EnsureCoreWebView2Async();
var core = Web.CoreWebView2;
var env = core.Environment;

// Keine Passwörter oder Formulare von Edge speichern lassen: PouBrowser hat seine eigene Verwaltung.
core.Settings.IsPasswordAutosaveEnabled = false;
core.Settings.IsGeneralAutofillEnabled = false;

// Gemeinsame Skripte. pouKey ist pro App-Start zufällig und für Seiten unsichtbar (siehe privacy.js).
string key = Guid.NewGuid().ToString();
string Wrap(string file) =>
    "(() => { const pouKey = \"" + key + "\";\n" +
    "const pouTell = (kind, text) => { try { chrome.webview.postMessage(kind + '\\n' + text); } catch (e) {} };\n" +
    File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Resources", file)) + "\n})();";
await core.AddScriptToExecuteOnDocumentCreatedAsync(Wrap("privacy.js"));
await core.AddScriptToExecuteOnDocumentCreatedAsync(Wrap("autoconsent.js"));
await core.AddScriptToExecuteOnDocumentCreatedAsync(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Resources", "media.js")));

// Nachrichten der Seite (Zwischenablage, Cookie-Banner).
core.WebMessageReceived += (_, e) => {
    var parts = e.TryGetWebMessageAsString().Split('\n', 2);
    // parts[0] == "clipboard" → Hinweis mit "Original kopieren"; "cookies" → "Cookie-Banner abgelehnt"
};

// Popups: nur mit Klick, und dann als eigener Tab (wie Android onCreateWindow).
core.NewWindowRequested += (_, e) => {
    e.Handled = true;
    if (e.IsUserInitiated) { /* neuen Tab mit e.Uri öffnen */ }
};

// Werbeblocker: jede Anfrage, auch aus iframes.
core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All, CoreWebView2WebResourceRequestSourceKinds.All);
core.WebResourceRequested += (_, e) => {
    // if (filterEngine.Blocks(e.Request.Uri, pageHost, e.ResourceContext))
    //     e.Response = env.CreateWebResourceResponse(null, 403, "Blocked", "");
};

core.Navigate("https://example.com/");
```

## 7. Reihenfolge der Arbeit

Jeder Schritt ergibt eine benutzbare App. Die Vorlage steht jeweils in Klammern.

1. **Fenster, Tabs, Adressleiste**: Suche oder Adresse, Zurück/Vor, Neu laden, Tabs öffnen/schließen. (`BrowserPolicy.destination`, `searchUrl`; Oberfläche wie Mac: `ios/Ruhe/ContentView.swift`)
2. **Navigationsregeln und Popups**: keine Sprünge in fremde Apps, Popups nur nach Klick, ⌘-/Mittelklick → Tab im Hintergrund (unter Windows Strg-Klick). (`BrowserPolicy.allowsNavigation`, `sameTarget`, `onCreateWindow`)
3. **Werbeblocker**: `FilterEngine.kt` (785 Zeilen) nach C# übertragen. Der Code ist reines Kotlin ohne Android-Teile, die Übertragung ist also fast Zeile für Zeile. Die Filterlisten und ihr Laden stehen in `TrackerBlocker.kt` (`FilterList(...)`) und `FilterSources.kt`. Die Unit-Tests in `android/app/src/test/` gleich mit übertragen.
4. **Seitenskripte**: Filterstile pro Seite (`TrackerBlocker.planScripts`), Scriptlets, `privacy.js`, `autoconsent.js`, `media.js`, dunkle Seiten.
5. **Datenschutz-Regeln**:
   - Tracking-Parameter entfernen und Weiterleitungen auflösen (`BrowserPolicy.cleanUrl`, `unbounced`).
   - Nur HTTPS (`BrowserPolicy.httpsFirst`, `isLocal`).
   - Login-Fenster und Zertifikat-Warnung.
6. **Bibliothek**:
   - Lesezeichen, Verlauf und Passwörter (`Library.kt`).
   - Sync im selben JSON-Format wie iOS/Android (`Sync.kt`), damit alle Geräte dieselben Dateien lesen.
7. **Rest**:
   - Lesemodus mit Vorlesen: `readability.js`; die Stimme kommt unter Windows von `Windows.Media.SpeechSynthesis`.
   - Downloads, Entwicklertools (WebView2 hat mit `OpenDevToolsWindow()` echte DevTools), Bild-in-Bild (Chromium kann das selbst).

## 8. Prüfen

- **WebRTC**: Die Testseite mit ICE-Kandidaten öffnen. Erscheint die echte LAN-IP statt `….local`, das `RTC_SCRIPT` aus `BrowserSession.kt` mit einbinden (Android brauchte es).
- **Fingerprint**: Die Seite zweimal laden (gleicher Wert), dann unter anderer Adresse öffnen (anderer Wert).
- **Werbeblocker**: dieselben Seiten wie auf Android vergleichen, Zähler „blockiert“ gegenprüfen.
- **Testseiten**: Die Seiten in `Scripts/popup-test` lassen sich wiederverwenden.

## 9. Verteilen

- **MSIX-Paket** aus Visual Studio: Projekt › Packen und veröffentlichen.
- **Microsoft Store**: Konto im Microsoft Partner Center anlegen, App einreichen. Für einen Browser verlangt der Store eine eigene Datenschutzerklärung (die der iOS/Android-App passt).
- **Ohne Store**: Eine unsignierte `.exe` oder MSIX löst die SmartScreen-Warnung aus. Ein Code-Signing-Zertifikat verhindert das.
- **Standardbrowser**: Der ungepackte Build registriert Weblinks über `Register-PouBrowser.ps1`. Das spätere Installationspaket muss Zuordnungen beim Installieren und Entfernen verwalten. `.htm` und `.html` erst anmelden, wenn der Browser lokale Dateien sicher öffnen kann.
