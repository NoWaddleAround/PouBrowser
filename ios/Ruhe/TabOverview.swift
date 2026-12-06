import SwiftUI

#if os(iOS)
struct TabOverview: View {
    let session: Session
    let onNewTab: (Bool, Browser?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var privateMode: Bool
    @State private var groupFilter: UUID?
    @State private var isSelecting = false
    @State private var selected = Set<Browser>()
    @State private var groupName = ""
    @State private var editingGroup: GroupEdit?

    private enum GroupEdit {
        case create([Browser])
        case rename(UUID)

        var title: String {
            switch self {
            case .create: L("Neue Tabgruppe", "New Tab Group")
            case .rename: L("Tabgruppe umbenennen", "Rename Tab Group")
            }
        }
    }

    init(session: Session, onNewTab: @escaping (Bool, Browser?) -> Void) {
        self.session = session
        self.onNewTab = onNewTab
        _privateMode = State(initialValue: session.current.isPrivate)
        _groupFilter = State(initialValue: session.current.groupID)
    }

    private var visibleTabs: [Browser] {
        let tabs = session.tabs.filter { tab in
            tab.isPrivate == privateMode && (privateMode || groupFilter == nil || tab.groupID == groupFilter)
        }
        return TabSearchView.matches(tabs, search, groups: session.tabGroups)
    }

    private var groupAnchor: Browser? {
        guard !privateMode, let groupFilter else { return nil }
        return session.tabs.last { $0.groupID == groupFilter }
    }

    var body: some View {
        let visible = visibleTabs
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVGrid(columns: [column], alignment: .leading, spacing: 14) {
                        ForEach(visible, id: \.self) { tab in
                            let previous = session.adjacentTab(to: tab, by: -1, among: visible)
                            let next = session.adjacentTab(to: tab, by: 1, among: visible)
                            TabCard(tab: tab, isCurrent: isSelecting ? selected.contains(tab) : tab === session.current,
                                    isSelecting: isSelecting,
                                    groupName: session.tabGroups.first { $0.id == tab.groupID }?.name) {
                                if isSelecting {
                                    if !selected.insert(tab).inserted { selected.remove(tab) }
                                } else {
                                    session.select(tab)
                                    dismiss()
                                }
                            } onClose: {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                    session.close(tab)
                                }
                            }
                            .overlay(alignment: .topLeading) {
                                if !isSelecting, session.canPin(tab) || previous != nil || next != nil {
                                    Menu {
                                        orderActions(for: tab, previous: previous, next: next)
                                        if session.canGroup(tab) {
                                            Menu(L("Tabgruppe", "Tab Group"), systemImage: "square.stack") {
                                                groupActions(for: [tab])
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis").font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .frame(width: 28, height: 28)
                                            .background(.regularMaterial, in: .circle)
                                            .frame(width: 44, height: 44)
                                            .contentShape(.rect)
                                    }
                                    .accessibilityLabel(L("Tabaktionen für „\(tab.label)“", "Tab actions for “\(tab.label)”"))
                                }
                            }
                            .contextMenu {
                                if !isSelecting {
                                    Button(L("Tabs auswählen", "Select Tabs"), systemImage: "checkmark.circle") {
                                        selected = [tab]
                                        isSelecting = true
                                    }
                                    if let address = BrowserLink.webURL(tab.address) {
                                        Button(L("Tab duplizieren", "Duplicate Tab"), systemImage: "plus.square.on.square") {
                                            session.openInNewTab(address, inBackground: true, from: tab)
                                        }
                                        Button(L("Adresse kopieren", "Copy Address"), systemImage: "link") {
                                            copyToClipboard(address.absoluteString)
                                        }
                                    }
                                    orderActions(for: tab, previous: previous, next: next)
                                    if session.canGroup(tab) {
                                        Menu(L("Tabgruppe", "Tab Group"), systemImage: "square.stack") {
                                            groupActions(for: [tab])
                                        }
                                    }
                                    Button(L("Tab schließen", "Close Tab"), systemImage: "xmark", role: .destructive) {
                                        session.close(tab)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .onAppear {
                    if let current = session.current { scroll.scrollTo(current, anchor: .center) }
                }
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle("Tabs")
                .searchable(text: $search, prompt: L("Tabs suchen", "Search tabs"))
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker(L("Tabtyp", "Tab Type"), selection: $privateMode) {
                            Text(L("Normal", "Regular")).tag(false)
                            Text(L("Privat", "Private")).tag(true)
                        }
                        .pickerStyle(.segmented)
                        if !privateMode, !session.tabGroups.isEmpty { groupPicker }
                    }
                    .padding(12)
                    .background(.bar)
                }
                .onChange(of: privateMode) { endSelection() }
                .onChange(of: groupFilter) { endSelection() }
                .onChange(of: session.tabs) { _, tabs in selected.formIntersection(tabs) }
                .onChange(of: session.tabGroups.map(\.id)) { _, ids in
                    if let groupFilter, !ids.contains(groupFilter) { self.groupFilter = nil }
                }
                .toolbar {
                    if !privateMode, !isSelecting, !session.closedTabs.isEmpty {
                        ToolbarItem(placement: .cancellationAction) {
                            Menu {
                                ForEach(session.closedTabs.reversed()) { entry in
                                    Button(entry.label) {
                                        if session.reopenClosedTab(id: entry.id) { dismiss() }
                                    }
                                }
                            } label: {
                                Label(L("Kürzlich geschlossen", "Recently Closed"), systemImage: "arrow.uturn.backward")
                            }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isSelecting ? L("Auswahl beenden", "Done Selecting") : L("Fertig", "Done")) {
                            if isSelecting {
                                endSelection()
                            } else {
                                dismiss()
                            }
                        }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 8) {
                        if isSelecting {
                            let selection = session.tabs.filter(selected.contains)
                            let groupable = selection.filter(session.canGroup)
                            if !groupable.isEmpty {
                                Menu {
                                    groupActions(for: groupable)
                                } label: {
                                    Label(L("Tabgruppe", "Tab Group"), systemImage: "square.stack")
                                }
                            }
                            Button(role: .destructive) {
                                for tab in selection { session.close(tab) }
                                endSelection()
                            } label: {
                                Label(L("\(selection.count) Tabs schließen", "Close \(selection.count) Tabs"), systemImage: "xmark")
                            }
                            .disabled(selection.isEmpty)
                        } else {
                            Button {
                                onNewTab(privateMode, groupAnchor)
                                dismiss()
                            } label: {
                                Label(privateMode ? L("Neuer privater Tab", "New private tab") : L("Neuer Tab", "New tab"), systemImage: "plus")
                            }
                        }
                    }
                    .font(.body.weight(.semibold))
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .frame(maxWidth: .infinity)
                    .padding(10)
                    .background(.bar)
                }
                .overlay {
                    if visible.isEmpty, !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView.search(text: search)
                            .allowsHitTesting(false)
                    }
                }
                .alert(editingGroup?.title ?? L("Tabgruppe", "Tab Group"), isPresented: Binding(
                    get: { editingGroup != nil },
                    set: { if !$0 { editingGroup = nil } }
                )) {
                    TextField(L("Gruppenname", "Group Name"), text: $groupName)
                    Button(L("Speichern", "Save"), action: saveGroupName)
                        .disabled(BrowserTabGroup.validatedName(groupName) == nil)
                    Button(L("Abbrechen", "Cancel"), role: .cancel) {}
                }
            }
        }
    }

    private var column: GridItem {
        GridItem(textSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 144, maximum: 270), spacing: 14)
    }

    @ViewBuilder private func orderActions(for tab: Browser, previous: Browser?, next: Browser?) -> some View {
        if session.canPin(tab) {
            Button(tab.isPinned ? L("Tab loslösen", "Unpin Tab") : L("Tab anpinnen", "Pin Tab"),
                   systemImage: tab.isPinned ? "pin.slash" : "pin") {
                session.setPinned(tab, !tab.isPinned)
                if tab.isPinned { groupFilter = nil }
            }
        }
        if let previous {
            Button(L("Nach vorne verschieben", "Move Earlier"), systemImage: "arrow.up") {
                _ = session.moveTab(tab, toward: previous)
            }
        }
        if let next {
            Button(L("Nach hinten verschieben", "Move Later"), systemImage: "arrow.down") {
                _ = session.moveTab(tab, toward: next)
            }
        }
    }

    private var groupPicker: some View {
        Menu {
            Picker(L("Tabgruppe", "Tab Group"), selection: $groupFilter) {
                Text(L("Alle Tabs", "All Tabs")).tag(nil as UUID?)
                ForEach(session.tabGroups) { group in Text(group.name).tag(Optional(group.id)) }
            }
            if let group = session.tabGroups.first(where: { $0.id == groupFilter }) {
                Button(L("Umbenennen …", "Rename …"), systemImage: "pencil") {
                    groupName = group.name
                    editingGroup = .rename(group.id)
                }
                Button(L("Gruppe auflösen", "Ungroup Tabs"), systemImage: "square.stack") { session.ungroup(group.id) }
            }
        } label: {
            let name = session.tabGroups.first { $0.id == groupFilter }?.name
            Label(name ?? L("Alle Tabs", "All Tabs"), systemImage: "square.stack")
                .lineLimit(1)
                .frame(minHeight: 44)
        }
        .accessibilityHint(L("Tabgruppe wählen oder verwalten", "Choose or manage a tab group"))
    }

    @ViewBuilder private func groupActions(for tabs: [Browser]) -> some View {
        Button(L("Neue Gruppe …", "New Group …"), systemImage: "plus") {
            groupName = ""
            editingGroup = .create(tabs)
        }
        ForEach(session.tabGroups.filter { group in tabs.contains { $0.groupID != group.id } }) { group in
            Button(group.name) {
                session.assignGroup(group.id, to: tabs)
                endSelection()
            }
        }
        if tabs.contains(where: { $0.groupID != nil }) {
            Button(L("Aus Gruppe entfernen", "Remove from Group")) {
                session.assignGroup(nil, to: tabs)
                endSelection()
            }
        }
    }

    private func saveGroupName() {
        switch editingGroup {
        case .create(let tabs):
            session.createGroup(with: tabs, name: groupName)
            endSelection()
        case .rename(let id):
            session.renameGroup(id, to: groupName)
        case nil:
            break
        }
    }

    private func endSelection() {
        isSelecting = false
        selected.removeAll()
    }
}

private struct TabCard: View {
    let tab: Browser
    let isCurrent: Bool
    let isSelecting: Bool
    let groupName: String?
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 0) {
                pagePreview
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            if tab.isPrivate {
                                Image(systemName: "eye.slash")
                                    .font(.caption)
                                    .foregroundStyle(.purple)
                                    .accessibilityLabel(L("Privater Tab", "Private tab"))
                            }
                            if tab.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel(L("Angepinnt", "Pinned"))
                            }
                            TabTitle(title: tab.label, maxLines: 2)
                                .font(.subheadline.weight(.semibold))
                        }
                        if let host = tab.address?.host, host != tab.label {
                            Text(host)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let groupName {
                            Label(groupName, systemImage: "square.stack")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if isCurrent {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .padding(12)
                .frame(minHeight: 56)
            }
            .foregroundStyle(.primary)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if !isSelecting { Button(role: .destructive, action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .frame(width: 28, height: 28)
                    .background(.regularMaterial, in: .circle)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("„\(tab.label)“ schließen", "Close “\(tab.label)”"))
            }
        }
        .clipShape(.rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(isCurrent ? Color.accentColor : Color(uiColor: .separator), lineWidth: isCurrent ? 2 : 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var pagePreview: some View {
        Color(uiColor: .tertiarySystemFill)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                if let image = tab.previewImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: tab.isPrivate ? "eye.slash" : tab.address == nil ? "shield.lefthalf.filled" : "globe")
                        .font(.largeTitle.weight(.light))
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}
#endif
