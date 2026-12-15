import SwiftUI
import UniformTypeIdentifiers

/// An empty tab: favourites (bookmarks, or the most visited pages) as tiles.
struct StartPage: View, Equatable {
    let library: Library
    let status: String
    let isPrivate: Bool
    let open: (URL) -> Void
    let search: (String) -> Void
    let openInNewTab: (URL) -> Void
    #if os(macOS)
    var activeTabID: UUID?
    #endif
    @State private var input = ""
    @State private var editsShortcuts = false
    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    #endif

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        #if os(macOS)
        lhs.library === rhs.library && lhs.status == rhs.status && lhs.isPrivate == rhs.isPrivate && lhs.activeTabID == rhs.activeTabID
        #else
        lhs.library === rhs.library && lhs.status == rhs.status && lhs.isPrivate == rhs.isPrivate
        #endif
    }

    var body: some View {
        ScrollView {
            #if os(macOS)
            VStack { startContent }
            #else
            startContent
            #endif
        }
        .background(Color.browserBackground)
        #if os(macOS)
        .onChange(of: activeTabID) {
            input = ""
            editsShortcuts = false
        }
        #endif
        .sheet(isPresented: $editsShortcuts) { StartPageShortcuts(library: library) }
        .onChange(of: library.showsStartPageShortcuts) { _, isVisible in
            if !isVisible { editsShortcuts = false }
        }
    }

    @ViewBuilder private var startContent: some View {
        VStack(spacing: 18) {
            Image(systemName: isPrivate ? "eye.slash.fill" : "globe")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(isPrivate ? Color.purple : Color.accentColor)
                .accessibilityHidden(true)
            Text(isPrivate ? L("Privater Tab", "Private Tab") : "PouBrowser")
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(L("Adresse oder Suche", "Address or search"), text: $input)
                    .textFieldStyle(.plain)
                    .onSubmit { search(input) }
                Button(L("Öffnen", "Open"), systemImage: "arrow.right") { search(input) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(12)
            .background(Color.browserControlFill, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.browserSeparator) }
            .frame(maxWidth: 480)
        }
        .padding(.horizontal, 24)
        .padding(.top, 56)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        if !isPrivate, library.showsStartPageShortcuts {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text(L("Schnellzugriff", "Shortcuts")).font(.headline)
                    Spacer()
                    Button(L("Bearbeiten", "Edit"), systemImage: "slider.horizontal.3") { editsShortcuts = true }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80, maximum: 100), spacing: 12)], spacing: 20) {
                    ForEach(library.startPageShortcuts.map(\.entry), id: \.self) { entry in
                        #if os(macOS)
                        let darkIcon = colorScheme == .dark && library.isDarkIcon(for: entry.url)
                        #else
                        let darkIcon = false
                        #endif
                        Button { open(entry.url) } label: { Tile(entry: entry, icon: library.icon(for: entry.url), darkIcon: darkIcon) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(L("In neuem Tab öffnen", "Open in New Tab"), systemImage: "plus.square") { openInNewTab(entry.url) }
                                Button(L("Adresse kopieren", "Copy Address"), systemImage: "link") {
                                    copyToClipboard(entry.url.absoluteString)
                                }
                            }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        #if os(macOS)
        if isPrivate {
            VStack(spacing: 8) {
                Text(L("Besuchte Seiten, Cookies und Suchanfragen werden nach dem Schließen verworfen.",
                       "Visited pages, cookies, and searches are discarded when closed."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 8) {
                    MacKeycap("⌘T")
                    MacKeycap("⌘⇧N")
                    MacKeycap("⌘W")
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
        #endif
        Label(status, systemImage: "shield.lefthalf.filled")
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
    }

    private struct Tile: View {
        let entry: Library.Entry
        let icon: BrowserImage?
        var darkIcon = false

        var body: some View {
            VStack(spacing: 8) {
                Group {
                    if let icon {
                        Image(browserImage: icon).resizable().scaledToFit().frame(width: 28, height: 28)
                            .padding(darkIcon ? 3 : 0)
                            .background(darkIcon ? Color.white.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
                    } else {
                        Text(entry.site.prefix(1).uppercased()).font(.title2.weight(.semibold)).foregroundStyle(.white)
                    }
                }
                .frame(width: 56, height: 56)
                .background(icon == nil ? Self.colour(for: entry.site) : Color.browserControlFill, in: .rect(cornerRadius: 12))
                Text(entry.title)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.title)
            .accessibilityAddTraits(.isButton)
        }

        /// The same site always gets the same colour (`hashValue` changes with every launch).
        static func colour(for site: String) -> Color {
            let sum = site.unicodeScalars.reduce(0) { $0 + Int($1.value) }
            return Color(hue: Double(sum % 360) / 360, saturation: 0.55, brightness: 0.7)
        }
    }
}

private struct StartPageShortcuts: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""

    private var links: [Library.Shortcut] { library.startPageShortcuts }
    private var validAddress: URL? {
        guard links.count < 24, let url = BrowserLink.address(address), !links.contains(where: { $0.entry.url == url }) else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            List {
                Section(L("Neuer Schnellzugriff", "New Shortcut")) {
                    TextField(L("Name (optional)", "Name (optional)"), text: $name)
                    TextField(L("Website", "Website"), text: $address).browserInputWithoutCapitalization()
                    Button(L("Hinzufügen", "Add")) {
                        if let url = validAddress {
                            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            let entry = Library.Entry(url: url, title: title.isEmpty ? url.host ?? "" : title, date: .now)
                            library.quickLinks = links + [.init(entry: entry, fromHistory: false)]
                            name = ""
                            address = ""
                        }
                    }
                    .disabled(validAddress == nil)
                }
                Section(L("Angezeigte Seiten", "Shown Websites")) {
                    ForEach(Array(links.enumerated()), id: \.offset) { index, shortcut in
                        let entry = shortcut.entry
                        HStack(spacing: 12) {
                            VStack(alignment: .leading) {
                                TabTitle(title: entry.title)
                                Text(entry.site).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Button(L("Nach oben", "Move Up"), systemImage: "arrow.up") { move(index, by: -1) }
                                .disabled(index == 0)
                            Button(L("Nach unten", "Move Down"), systemImage: "arrow.down") { move(index, by: 1) }
                                .disabled(index == links.count - 1)
                            Button(L("Ausblenden", "Hide"), systemImage: "eye.slash") {
                                library.quickLinks = links.enumerated().filter { $0.offset != index }.map(\.element)
                            }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                    if library.quickLinks != nil {
                        Button(L("Automatische Auswahl verwenden", "Use Automatic Shortcuts")) { library.quickLinks = nil }
                    }
                }
            }
            .navigationTitle(L("Startseiten-Schnellzugriff", "Start Page Shortcuts"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 450, minHeight: 420)
        #endif
    }

    private func move(_ index: Int, by offset: Int) {
        var reordered = links
        guard reordered.indices.contains(index), reordered.indices.contains(index + offset) else { return }
        reordered.swapAt(index, index + offset)
        library.quickLinks = reordered
    }
}

/// Matches from bookmarks and history while the address is typed.
struct SuggestionList: View {
    let entries: [Library.Entry]
    let library: Library
    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    var selected: URL?
    var openTabs: Set<URL> = []
    var calculation: String? = nil
    var copyCalculation: ((String) -> Void)? = nil
    #endif
    let open: (URL) -> Void

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            if let calculation {
                Button { copyCalculation?(calculation) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "equal.square")
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                            .accessibilityHidden(true)
                        Text("= \(calculation)")
                            .font(.body.weight(.medium).monospacedDigit())
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(L("Kopieren", "Copy")).font(.caption).foregroundStyle(.secondary)
                        MacKeycap("↩")
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 32)
                    .background(selected == nil ? Color.accentColor.opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if !entries.isEmpty { Divider().padding(.horizontal, 8).padding(.vertical, 2) }
            }
            #endif
            ForEach(entries, id: \.self) { entry in
                Button { open(entry.url) } label: {
                    HStack(spacing: 12) {
                        Group {
                            #if os(macOS)
                            if let icon = library.icon(for: entry.url) {
                                let dark = colorScheme == .dark && library.isDarkIcon(for: entry.url)
                                Image(browserImage: icon).resizable().scaledToFit().frame(width: 16, height: 16)
                                    .padding(dark ? 1.5 : 0)
                                    .background(dark ? Color.white.opacity(0.12) : .clear, in: .rect(cornerRadius: 4))
                            } else {
                                Image(systemName: symbol(for: entry.url))
                            }
                            #else
                            Image(systemName: symbol(for: entry.url))
                            #endif
                        }
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                            #if os(macOS)
                            .accessibilityHidden(true)
                            #endif
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).lineLimit(1)
                            Text(Library.bare(entry.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        #if os(macOS)
                        if openTabs.contains(entry.url) {
                            Text(L("Zu Tab wechseln", "Switch to Tab")).font(.caption).foregroundStyle(.secondary)
                        }
                        if entry.url == selected {
                            MacKeycap("↩")
                        }
                        #endif
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: 32)
                    #if os(macOS)
                    .background(entry.url == selected ? Color.accentColor.opacity(0.18) : .clear, in: .rect(cornerRadius: 8))
                    #endif
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .accessibilityValue(entry.url == selected ? L("Ausgewählt", "Selected") : "")
                #endif
                if entry != entries.last { Divider().padding(.leading, 44) }
            }
        }
        #if os(macOS)
        .padding(4)
        #endif
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .frame(maxWidth: 640)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func symbol(for url: URL) -> String {
        #if os(macOS)
        if openTabs.contains(url) { return "rectangle.on.rectangle" }
        #endif
        return library.isBookmarked(url) ? "star.fill" : "clock"
    }
}

#if os(macOS)
/// Subtle SF Mono keyboard-shortcut badge used sparingly as PouBrowser's visual signature.
struct MacKeycap: View {
    let label: String

    init(_ label: String) { self.label = label }

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
#endif

/// Bookmarks and history, with a filter. Tap opens in the current tab; swipe or right-click removes.
struct LibraryView: View {
    enum Page { case bookmarks, history, importFile }
    let session: Session
    var page = Page.bookmarks
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var showsHistory = false
    @State private var confirmsClearHistory = false
    @State private var historyRange = HistoryRange.hour
    @State private var filter = ""
    @State private var imports = false
    private enum ImportSource {
        case bookmarks, bookmarkFolder, historyFile, historyFolder

        var allowedTypes: [UTType] {
            self == .bookmarkFolder || self == .historyFolder ? [.folder] : [.html, .data]
        }

        var isHistory: Bool { self == .historyFile || self == .historyFolder }
    }
    @State private var importSource = ImportSource.bookmarks
    @State private var explainsHistoryImport = false
    @State private var historyImport: Task<Void, Never>?
    @State private var exports = false
    @State private var exportDocument: BookmarksDocument?
    @State private var report: String?
    @State private var folder: [String] = []
    @State private var editing: BookmarkSelection?
    @State private var editingFolder: BookmarkFolderSelection?
    @State private var deletingFolder: (path: [String], snapshot: BookmarkCollection)?

    private struct BookmarkSelection: Identifiable {
        let entry: Library.Entry
        var id: URL { entry.url }
    }

    private var library: Library { session.library }
    private var canChangeProfileLibrary: Bool { session.hasVisibleRegularTab }
    private var needle: String { filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private var childFolders: [String] {
        guard !showsHistory, needle.isEmpty else { return [] }
        return library.bookmarkFolders(in: folder)
    }

    private var rows: [Library.Entry] {
        #if os(macOS)
        guard !showsHistory || canChangeProfileLibrary else { return [] }
        #endif
        let all = showsHistory ? library.history : library.bookmarks
        if needle.isEmpty { return showsHistory ? all : all.filter { $0.folderPath == folder } }
        return all.filter { $0.matchesLibrarySearch(needle) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !showsHistory, needle.isEmpty, !folder.isEmpty {
                    Button { folder.removeLast() } label: {
                        Label(L("Übergeordneter Ordner", "Parent Folder"), systemImage: "arrow.turn.up.left")
                    }
                    Text(folder.joined(separator: " › ")).font(.caption).foregroundStyle(.secondary)
                    if rows.isEmpty && childFolders.isEmpty {
                        Text(L("Dieser Ordner ist leer.", "This folder is empty.")).foregroundStyle(.secondary)
                    }
                }
                ForEach(childFolders, id: \.self) { name in
                    let parent = folder
                    let path = parent + [name]
                    let snapshot = library.bookmarkCollection
                    Button { folder = path } label: { Label(name, systemImage: "folder") }
                        .tint(.primary)
                        .contextMenu {
                            Button(L("Umbenennen oder verschieben …", "Rename or Move …"), systemImage: "pencil") {
                                editingFolder = .init(path: path, parent: parent, snapshot: snapshot)
                            }
                            Button(L("Ordner löschen …", "Delete Folder …"), systemImage: "trash", role: .destructive) {
                                deletingFolder = (path, snapshot)
                            }
                        }
                }
                ForEach(rows, id: \.self) { entry in
                    Button {
                        open(entry.url)
                        dismiss()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title).lineLimit(1)
                                Text(showsHistory ? entry.site + " · " + entry.date.formatted(.relative(presentation: .named)) : Library.bare(entry.url))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if !showsHistory, !needle.isEmpty, !entry.folderPath.isEmpty {
                                    Text(entry.folderPath.joined(separator: " › "))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        } icon: {
                            Image(systemName: showsHistory ? "clock" : "star")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .tint(.primary)
                    .contextMenu {
                        if !showsHistory {
                            Button(L("Bearbeiten …", "Edit …"), systemImage: "pencil") { editing = .init(entry: entry) }
                        }
                        Button(L("Entfernen", "Remove"), systemImage: "trash", role: .destructive) { remove(entry) }
                    }
                }
                .onDelete { offsets in
                    let shown = rows
                    offsets.map { shown[$0] }.forEach(remove)
                }
            }
            .overlay {
                if rows.isEmpty && childFolders.isEmpty && (showsHistory || folder.isEmpty || !needle.isEmpty) {
                    ContentUnavailableView(
                        !needle.isEmpty ? L("Keine Treffer", "No Results")
                            : showsHistory ? L("Kein Verlauf", "No history") : L("Keine Lesezeichen", "No bookmarks"),
                        systemImage: showsHistory ? "clock" : "star",
                        description: Text(showsHistory ? "" : L("Mit dem Stern speichert man die offene Seite.", "The star saves the open page."))
                    )
                }
            }
            .searchable(text: $filter, prompt: L("Suchen", "Search"))
            .inlineNavigationTitle()
            #if os(macOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                if canChangeProfileLibrary {
                    libraryModePicker
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(.bar)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    Divider()
                    HStack {
                        if showsHistory { historyActions } else { bookmarkActions }
                        Spacer()
                    }
                    .padding(12)
                }
                .background(.bar)
            }
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .principal) { libraryModePicker }
                #endif
                ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } }
                #if os(iOS)
                ToolbarItem(placement: .browserLeading) {
                    if showsHistory { historyActions } else { bookmarkActions }
                }
                #endif
            }
            .onAppear {
                showsHistory = page == .history
                imports = page == .importFile
            }
            .onDisappear { historyImport?.cancel() }
            .onChange(of: canChangeProfileLibrary) {
                if !canChangeProfileLibrary {
                    historyImport?.cancel()
                    #if os(macOS)
                    showsHistory = false
                    #endif
                }
            }
            .onChange(of: library.bookmarkCollection.folders) {
                while !library.hasBookmarkFolder(folder) { folder.removeLast() }
            }
            .fileImporter(isPresented: $imports, allowedContentTypes: importSource.allowedTypes) { result in
                let source = importSource
                guard case .success(let file) = result else {
                    if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                        report = source.isHistory
                            ? L("Die History-Datei ließ sich nicht öffnen.", "Could not open the History file.")
                            : L("Die Lesezeichenquelle ließ sich nicht öffnen.", "Could not open the bookmark source.")
                    }
                    return
                }
                if source.isHistory {
                    importHistory(file, source: source)
                } else {
                    importBookmarks(file, source: source)
                }
            }
            .fileExporter(isPresented: $exports, document: exportDocument,
                          contentType: .html, defaultFilename: "PouBrowser-Lesezeichen.html") { _ in exportDocument = nil }
            .sheet(item: $editing) { selection in
                BookmarkEditView(library: library, entry: selection.entry)
            }
            .sheet(item: $editingFolder) { selection in
                BookmarkFolderEditView(library: library, selection: selection)
            }
            .confirmationDialog(L("Verlauf importieren", "Import History"), isPresented: $explainsHistoryImport, titleVisibility: .visible) {
                #if os(macOS)
                Button(L("Browser-Profilordner wählen …", "Choose Browser Profile Folder …")) {
                    guard canChangeProfileLibrary else { return }
                    importSource = .historyFolder
                    imports = true
                }
                #endif
                Button(L("History-Datei wählen …", "Choose History File …")) {
                    guard canChangeProfileLibrary else { return }
                    importSource = .historyFile
                    imports = true
                }
            } message: {
                #if os(macOS)
                Text(L("Beende Brave oder Chrome. Wähle den gewünschten Profilordner (etwa „Default“ oder „Profile 1“) oder seine Datei „History“. PouBrowser liest bis 64 MiB ein und behält bis zu 1.000 Seiten.",
                       "Quit Brave or Chrome. Choose the profile folder (such as Default or Profile 1) or its History file. PouBrowser reads up to 64 MiB and keeps up to 1,000 pages."))
                #else
                Text(L("Beende Brave oder Chrome und wähle die Datei „History“ des gewünschten Profils. PouBrowser liest Dateien bis 64 MiB ein und behält höchstens die 1.000 neuesten Seiten im Verlauf.",
                       "Quit Brave or Chrome and choose the History file for the profile you want. PouBrowser accepts files up to 64 MiB and keeps up to the 1,000 most recent pages in history."))
                #endif
            }
            .sheet(isPresented: $confirmsClearHistory) { historyRemoval }
            .confirmationDialog(L("Ordner und Inhalt löschen?", "Delete Folder and Contents?"),
                                isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }),
                                titleVisibility: .visible, presenting: deletingFolder) { choice in
                Button(L("Ordner und Inhalt löschen", "Delete Folder and Contents"), role: .destructive) {
                    if library.bookmarkCollection !== choice.snapshot {
                        report = L("Die Lesezeichen wurden inzwischen geändert. Wähle den Ordner erneut aus.",
                                   "Bookmarks changed while the dialog was open. Select the folder again.")
                    } else if !library.removeBookmarkFolder(choice.path) {
                        report = L("Ordner konnte nicht gelöscht werden.", "Could not delete the folder.")
                    }
                }
            } message: { choice in
                Text(choice.path.joined(separator: " › "))
            }
            .alert(report ?? "", isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil } })) {
                Button("OK") {}
            }
        }
        #if os(macOS)
        .frame(minWidth: 450, minHeight: 420)
        #endif
    }

    private var historyRemoval: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Verlauf löschen", "Clear History")).font(.headline)
            Picker(L("Zeitraum", "Time range"), selection: $historyRange) {
                ForEach(HistoryRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Text(L("Löscht Verlaufsadressen nach letztem Besuch und geschlossene Tabs nach Schließzeit. Ältere Einträge ohne Schließzeit fallen unter „Gesamter Zeitraum“.",
                   "Removes history by last visit and closed tabs by closing time. Older tabs without a closing time are cleared with All time."))
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Abbrechen", "Cancel"), role: .cancel) { confirmsClearHistory = false }
                Button(L("Löschen", "Clear"), role: .destructive) {
                    confirmsClearHistory = false
                    guard canChangeProfileLibrary else { return }
                    if !session.profile.clearHistory(historyRange) {
                        report = L("Der Verlauf konnte nicht vollständig gelöscht werden.", "History could not be fully cleared.")
                    }
                }
                .disabled(!canChangeProfileLibrary)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 440)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private var libraryModePicker: some View {
        Picker(L("Ansicht", "View"), selection: $showsHistory) {
            Text(L("Lesezeichen", "Bookmarks")).tag(false)
            Text(L("Verlauf", "History")).tag(true)
        }
        .pickerStyle(.segmented)
        .fixedSize()
    }

    private var bookmarkActions: some View {
        Menu {
            Button(L("Neuer Ordner …", "New Folder …"), systemImage: "folder.badge.plus") {
                editingFolder = .init(path: nil, parent: folder, snapshot: library.bookmarkCollection)
            }
            Divider()
            Button(L("Lesezeichen aus Datei importieren …", "Import Bookmarks from File …"), systemImage: "square.and.arrow.down") {
                importSource = .bookmarks
                imports = true
            }
            #if os(macOS)
            Button(L("Aus Brave- oder Chrome-Profilordner importieren …", "Import from Brave or Chrome Profile Folder …"),
                   systemImage: "folder") {
                importSource = .bookmarkFolder
                imports = true
            }
            .disabled(!canChangeProfileLibrary)
            #endif
            Button(L("Als HTML-Datei exportieren …", "Export as HTML file …"), systemImage: "square.and.arrow.up") {
                exportDocument = BookmarksDocument(text: BookmarkFile.html(library.bookmarks, folders: library.bookmarkCollection.folders))
                exports = true
            }
            .disabled(library.bookmarks.isEmpty && library.bookmarkCollection.folders.isEmpty)
        } label: {
            Label(L("Lesezeichen verwalten", "Manage Bookmarks"), systemImage: "ellipsis.circle")
        }
        .fixedSize()
    }

    private func importBookmarks(_ file: URL, source: ImportSource) {
        guard source != .bookmarkFolder || canChangeProfileLibrary else { return }
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let found: BookmarkCollection?
        if source == .bookmarkFolder {
            found = BookmarkFile.chromiumProfileFolder(file)
        } else if file.lastPathComponent == "Bookmarks" || file.pathExtension.lowercased() == "json" {
            found = BookmarkFile.chromiumFile(file)
        } else {
            found = BookmarkFile.read(file).flatMap { String(data: $0, encoding: .utf8) }.map(BookmarkFile.parse)
        }
        guard let found else {
            report = source == .bookmarkFolder
                ? L("Im gewählten Profilordner ließ sich die Datei „Bookmarks“ nicht lesen.", "Could not read the Bookmarks file in the selected profile folder.")
                : L("Die Lesezeichendatei ließ sich nicht lesen.", "The bookmark file could not be read.")
            return
        }
        let before = library.bookmarkCollection.folders.count
        guard let added = library.importBookmarks(found.entries, folders: found.folders) else {
            report = L("Die Lesezeichen konnten nicht gespeichert werden.", "The bookmarks could not be saved.")
            return
        }
        let folders = library.bookmarkCollection.folders.count - before
        report = L("\(added) Lesezeichen und \(folders) Ordner importiert.", "Imported \(added) bookmarks and \(folders) folders.")
    }

    @ViewBuilder private var historyActions: some View {
        if historyImport != nil {
            ProgressView().accessibilityLabel(L("Verlauf wird eingelesen", "Reading browsing history"))
        } else {
            Menu {
                Button(L("Verlauf aus Brave oder Chrome importieren …", "Import History from Brave or Chrome …"),
                       systemImage: "square.and.arrow.down") { explainsHistoryImport = true }
                    .disabled(!canChangeProfileLibrary)
                Button(L("Verlauf löschen …", "Clear History …"), systemImage: "trash", role: .destructive) {
                    historyRange = .hour
                    confirmsClearHistory = true
                }
                .disabled(!canChangeProfileLibrary || (library.history.isEmpty && session.profile.closedTabs.entries.isEmpty))
            } label: {
                Label(L("Verlauf verwalten", "Manage History"), systemImage: "ellipsis.circle")
            }
            .fixedSize()
        }
    }

    private func importHistory(_ file: URL, source: ImportSource) {
        guard historyImport == nil, canChangeProfileLibrary else { return }
        let deletionGeneration = library.historyDeletionGeneration
        let existing = Set(library.history.map { Library.key($0.url) })
        let excluded = session.blockedSites.union(session.forgetSites)
        let reader = Task.detached {
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            func includes(_ url: URL) -> Bool {
                !existing.contains(Library.key(url)) && Browser.site(url).map { !excluded.contains($0) } == true
            }
            #if os(macOS)
            if source == .historyFolder { return try ChromiumHistory.read(profileFolder: file, including: includes) }
            #endif
            return try ChromiumHistory.read(file, including: includes)
        }
        historyImport = Task {
            defer { historyImport = nil }
            do {
                let entries = try await withTaskCancellationHandler {
                    try await reader.value
                } onCancel: { reader.cancel() }
                guard !Task.isCancelled, canChangeProfileLibrary, library.historyDeletionGeneration == deletionGeneration else { return }
                guard let count = library.importHistory(entries.filter { session.allowsRetainingAddress($0.url) }) else {
                    report = L("Der Verlauf konnte nicht gespeichert werden.", "The history could not be saved.")
                    return
                }
                report = count == 0 ? L("Keine neuen Seiten im Verlauf.", "No new pages in history.")
                                    : L("\(count) Seiten zum Verlauf hinzugefügt.", "Added \(count) pages to history.")
            } catch {
                guard !Task.isCancelled, canChangeProfileLibrary, library.historyDeletionGeneration == deletionGeneration else { return }
                report = L("Die History-Datei ließ sich nicht lesen. Wähle eine Datei aus einem beendeten Browser.",
                           "Could not read the History file. Choose a file from a browser that has been closed.")
            }
        }
    }

    private func remove(_ entry: Library.Entry) {
        if showsHistory {
            #if os(macOS)
            guard canChangeProfileLibrary else { return }
            if !library.removeHistory(entry) {
                report = L("Der Eintrag konnte nicht vollständig gelöscht werden.", "The entry could not be fully removed.")
            }
            #else
            library.removeHistory(entry)
            #endif
        } else {
            library.removeBookmark(entry)
        }
    }
}

private struct BookmarkFolderSelection: Identifiable {
    let id = UUID()
    let path: [String]?
    let parent: [String]
    let snapshot: BookmarkCollection
}

private struct BookmarkFolderEditView: View {
    let library: Library
    let selection: BookmarkFolderSelection
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var parent: [String]
    @State private var invalid = false

    init(library: Library, selection: BookmarkFolderSelection) {
        self.library = library
        self.selection = selection
        _name = State(initialValue: selection.path?.last ?? "")
        _parent = State(initialValue: selection.parent)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(L("Ordnername", "Folder Name"), text: $name)
                Picker(L("Übergeordneter Ordner", "Parent Folder"), selection: $parent) {
                    Text(L("Lesezeichen", "Bookmarks")).tag([String]())
                    ForEach(library.bookmarkCollection.folders.filter { path in
                        selection.path.map { !path.starts(with: $0) } ?? true
                    }, id: \.self) { path in
                        Text(path.joined(separator: " › ")).tag(path)
                    }
                }
                if invalid {
                    Text(L("Ordner konnte nicht gespeichert werden. Prüfe Namen und Ziel.", "Could not save folder. Check the name and destination."))
                        .foregroundStyle(.secondary)
                }
                if library.bookmarkCollection !== selection.snapshot {
                    Text(L("Die Lesezeichen wurden inzwischen geändert. Öffne das Fenster erneut.",
                           "Bookmarks changed while the dialog was open. Reopen this window."))
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .navigationTitle(selection.path == nil ? L("Neuer Ordner", "New Folder") : L("Ordner bearbeiten", "Edit Folder"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Sichern", "Save")) {
                        guard library.bookmarkCollection === selection.snapshot else { return }
                        let saved: Bool
                        if let source = selection.path { saved = library.moveBookmarkFolder(source, to: parent, named: name) }
                        else { saved = library.createBookmarkFolder(named: name, in: parent) }
                        if saved { dismiss() } else { invalid = true }
                    }
                    .disabled(library.bookmarkCollection !== selection.snapshot || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 180)
        #endif
    }
}

private struct BookmarkEditView: View {
    let library: Library
    let entry: Library.Entry
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var address: String
    @State private var folder: String
    @State private var invalid = false

    init(library: Library, entry: Library.Entry) {
        self.library = library
        self.entry = entry
        _name = State(initialValue: entry.title)
        _address = State(initialValue: entry.url.absoluteString)
        _folder = State(initialValue: entry.folderPath.joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(L("Titel", "Title"), text: $name)
                TextField(L("Webadresse", "Web Address"), text: $address).browserInputWithoutCapitalization()
                Section(L("Ordner (eine Ebene pro Zeile)", "Folder (one level per line)")) {
                    TextEditor(text: $folder).frame(minHeight: 76)
                        .accessibilityLabel(L("Ordner", "Folder"))
                }
            }
            .formStyle(.grouped)
            .navigationTitle(L("Lesezeichen bearbeiten", "Edit Bookmark"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Abbrechen", "Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Sichern", "Save")) {
                        if library.editBookmark(entry, address: address, title: name, folder: folder.components(separatedBy: .newlines)) {
                            dismiss()
                        } else {
                            invalid = true
                        }
                    }
                }
            }
            .alert(L("Lesezeichen konnte nicht gespeichert werden. Prüfe die Adresse und mögliche Duplikate.",
                     "Could not save bookmark. Check the address and possible duplicates."), isPresented: $invalid) {
                Button("OK") {}
            }
        }
        #if os(macOS)
        .frame(minWidth: 450, minHeight: 330)
        #endif
    }
}

/// Site exceptions and blocked sites. Swipe or right-click removes an entry.
struct SiteListsView: View {
    let session: Session
    var inSettings = false
    @Environment(\.dismiss) private var dismiss
    @State private var newScriptlessSite = ""
    @State private var newBlockedSite = ""
    @State private var newPopupSite = ""

    var body: some View {
        if inSettings {
            lists
        } else {
            NavigationStack {
                lists
                    .navigationTitle(L("Ausnahmen und Sperrliste", "Exceptions and block list"))
                    .inlineNavigationTitle()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button(L("Fertig", "Done")) { dismiss() } }
                    }
            }
        }
    }

    private var lists: some View {
        List {
            SitePermissionSettings(session: session).id(ObjectIdentifier(session.profile))
            Section {
                ForEach(session.scriptlessSites.sorted(), id: \.self) { site in
                    row(site) { session.setScripts(allowed: true, on: site) }
                }
                if session.scriptlessSites.isEmpty { none }
                siteInput($newScriptlessSite, buttonTitle: L("Hinzufügen", "Add")) { site in
                    session.setScripts(allowed: false, on: site)
                }
            } header: {
                Text(L("Seiten ohne JavaScript", "Sites without JavaScript"))
            } footer: {
                Text(L("Entfernen schaltet JavaScript dort wieder ein.", "Removing an entry turns JavaScript back on there."))
            }
            Section {
                ForEach(session.popupSites.sorted(), id: \.self) { site in
                    row(site) { session.setPopups(allowed: false, on: site) }
                }
                if session.popupSites.isEmpty { none }
                siteInput($newPopupSite, buttonTitle: L("Hinzufügen", "Add")) { site in
                    session.setPopups(allowed: true, on: site)
                }
            } header: {
                Text(L("Popups erlaubt auf", "Popups allowed on"))
            } footer: {
                #if os(macOS)
                Text(L("Direkte Anmeldefenster für Apple und PayPal sind nach einem Klick erlaubt. Gib hier die Website ein, auf der du die Anmeldung startest, falls sie ein leeres Fenster öffnet. Google OAuth startet im Standardbrowser.",
                       "Direct sign-in popups for Apple and PayPal are allowed after a click. Add the site where you start sign-in if it opens a blank window first. Google OAuth starts in your default browser."))
                #else
                Text(L("Direkte Anmeldefenster für Apple und PayPal sind nach einem Tipp erlaubt. Für leere Startfenster kannst du die Website hier freigeben. Google OAuth öffnet sich auf Wunsch in der Safari-Ansicht.",
                       "Direct Apple and PayPal sign-in popups are allowed after a tap. Add the website if it opens a blank window first. Google OAuth can open in the Safari view."))
                #endif
            }
            Section {
                ForEach(session.unfilteredSites.sorted(), id: \.self) { site in
                    row(site) { session.setFiltering(allowed: true, on: site) }
                }
                if session.unfilteredSites.isEmpty { none }
            } header: {
                Text(L("Werbeblocker aus auf", "Ad blocker off on"))
            } footer: {
                Text(L("Entfernen schaltet den Werbeblocker dort wieder ein.", "Removing an entry turns the ad blocker back on there."))
            }
            Section {
                ForEach(session.blockedSites.sorted(), id: \.self) { site in
                    row(site) { session.setBlocked(false, site: site) }
                }
                if session.blockedSites.isEmpty { none }
                siteInput($newBlockedSite, buttonTitle: L("Sperren", "Block")) { site in
                    session.setBlocked(true, site: site)
                }
            } header: {
                Text(L("Gesperrte Seiten", "Blocked sites"))
            } footer: {
                Text(L("Seiten, Popups, Weiterleitungen und eingebettete Inhalte von dort laden nicht.",
                       "Pages, popups, redirects and embedded content from there do not load."))
            }
        }
    }

    private var none: some View {
        Text(L("Keine", "None")).foregroundStyle(.secondary)
    }

    private func row(_ site: String, remove: @escaping () -> Void) -> some View {
        Text(site)
            .swipeActions { Button(L("Entfernen", "Remove"), systemImage: "trash", role: .destructive, action: remove) }
            .contextMenu { Button(L("Entfernen", "Remove"), systemImage: "trash", role: .destructive, action: remove) }
    }

    /// "https://www.Example.com/x" and "example.com" both mean "example.com".
    private func site(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              !trimmed.contains("\\"),
              let url = URL(string: trimmed.contains("://") ? trimmed : "https://" + trimmed),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil,
              let site = Browser.site(url), !site.isEmpty else { return nil }
        return site
    }

    private func siteInput(_ text: Binding<String>, buttonTitle: String, save: @escaping (String) -> Void) -> some View {
        let add = {
            guard let site = site(from: text.wrappedValue) else { return }
            save(site)
            text.wrappedValue = ""
        }
        return HStack {
            TextField(L("Domain oder URL", "Domain or URL"), text: text)
                .browserInputWithoutCapitalization()
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.URL)
                #endif
                .onSubmit(add)
            Button(buttonTitle, action: add)
                .disabled(site(from: text.wrappedValue) == nil)
        }
    }
}
