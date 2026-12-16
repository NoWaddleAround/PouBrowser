import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ExtensionShortcut: Codable, Equatable {
    #if os(macOS)
    typealias Modifiers = NSEvent.ModifierFlags
    static let option: Modifiers = .option
    #else
    typealias Modifiers = UIKeyModifierFlags
    static let option: Modifiers = .alternate
    #endif

    static let keys = "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init)
    static let modifiers: Modifiers = [.control, option, .shift, .command]

    let key: String
    private let flags: UInt
    var modifiers: Modifiers { Modifiers(rawValue: .init(truncatingIfNeeded: flags)) }

    init?(key: String?, modifiers: Modifiers) {
        guard let key = key?.lowercased(), Self.keys.contains(key) else { return nil }
        #if os(macOS)
        guard !modifiers.contains(.function) else { return nil }
        #endif
        let flags = modifiers.intersection(Self.modifiers)
        // Keep typing, common Control editing keys and VoiceOver chords available.
        guard flags.contains(.command) || flags.contains([.control, .shift]),
              !flags.contains([.control, Self.option]) else { return nil }
        self.key = key
        self.flags = UInt(truncatingIfNeeded: flags.rawValue)
    }

    var displayName: String {
        let symbols: [(Modifiers, String)] = [(.control, "⌃"), (Self.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return symbols.compactMap { modifiers.contains($0.0) ? $0.1 : nil }.joined() + key.uppercased()
    }

    var binding: KeyboardShortcut {
        let flags: [(Modifiers, EventModifiers)] = [(.command, .command), (.shift, .shift), (Self.option, .option), (.control, .control)]
        let swiftUI = flags.reduce(into: EventModifiers()) { result, pair in
            if modifiers.contains(pair.0) { result.insert(pair.1) }
        }
        return KeyboardShortcut(KeyEquivalent(Character(key)), modifiers: swiftUI)
    }

    private var isReservedForEditing: Bool {
        if modifiers == .command {
            return "abciquvxz".contains(key) || key.first?.isNumber == true
        }
        return key == "z" && modifiers == [.command, .shift]
    }

    var isReservedForMobile: Bool {
        if isReservedForEditing || ("hkm".contains(key) && modifiers == .command) { return true }
        if "34".contains(key), modifiers.subtracting(.control) == [.command, .shift] { return true }
        if key == "d", modifiers == [.command, Self.option] { return true }  // Dock on older iPadOS
        let shortcut = binding
        return BrowserMenuShortcut.allCases.contains {
            let browser = $0.binding
            return browser.key == shortcut.key && browser.modifiers == shortcut.modifiers
        }
    }

    #if os(macOS)
    @MainActor func isReserved(in menu: NSMenu?, shiftedCharacter: String? = nil) -> Bool {
        if isReservedForEditing { return true }
        if key == "q", modifiers.contains(.command), !modifiers.intersection([.shift, .control]).isEmpty { return true }
        if "3456".contains(key), modifiers.subtracting(.control) == [.command, .shift] { return true }
        if "8d".contains(key), modifiers == [.command, .option] { return true }
        if key == "f", modifiers == [.command, .control] { return true }
        guard let menu else { return true }
        return containsMatch(in: menu, shiftedCharacter: shiftedCharacter)
    }

    @MainActor private func containsMatch(in menu: NSMenu, shiftedCharacter: String?) -> Bool {
        menu.items.contains { item in
            let equivalent = item.keyEquivalent
            var menuFlags = item.keyEquivalentModifierMask.intersection(Self.modifiers)
            if equivalent != equivalent.lowercased() { menuFlags.insert(.shift) }
            if menuFlags == modifiers, equivalent.lowercased() == key { return true }
            if modifiers.contains(.shift), menuFlags == modifiers.subtracting(.shift),
               equivalent == shiftedCharacter, equivalent != key { return true }
            return item.submenu.map { containsMatch(in: $0, shiftedCharacter: shiftedCharacter) } ?? false
        }
    }
    #endif
}

// Letter and digit shortcuts in the iPad browser menus also reserve their keys in extension settings.
enum BrowserMenuShortcut: CaseIterable {
    case newTab, privateTab, reopenTab, openLocation, closeTab, savePage
    case reload, forceReload, readerMode, actualSize, printPage, find, findNext, findPrevious
    case history, mobileDownloads, bookmarks, bookmarkTab, bookmarkAllTabs, searchTabs
    case developer, inspect, console, viewSource, openPreview

    #if os(macOS)
    enum TabCommand: Equatable {
        case number(Int), adjacent(Int)
    }

    @MainActor static func tabCommand(for character: String?, modifiers: NSEvent.ModifierFlags = .command,
                                      in menu: NSMenu?) -> TabCommand? {
        guard let character, character.count == 1 else { return nil }
        let flags = modifiers.intersection(ExtensionShortcut.modifiers)
        // AppKit can encode Shift-Tab as a backtab on either side of the menu lookup.
        let key = character == "\u{19}" && flags == [.control, .shift] ? "\t" : character
        let items = menu?.item(withTitle: "Tab")?.submenu?.items
        let item: NSMenuItem?
        let command: TabCommand
        if flags == .command, let number = Int(key), (1...9).contains(number) {
            command = .number(number)
            let title = key == "9" ? L("Letzter Tab", "Last Tab") : "Tab " + key
            item = items?.first { $0.title == title && $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command }
        } else {
            let arrow = key == String(KeyEquivalent.leftArrow.character) || key == String(KeyEquivalent.rightArrow.character)
            guard (arrow && flags == [.command, .option]) ||
                    (key == "\t" && (flags == .control || flags == [.control, .shift])) else { return nil }
            let previous = key == String(KeyEquivalent.leftArrow.character) || flags.contains(.shift)
            command = .adjacent(previous ? -1 : 1)
            item = items?.first {
                var mask = $0.keyEquivalentModifierMask.intersection(ExtensionShortcut.modifiers)
                if $0.keyEquivalent == "\u{19}" { mask.insert(.shift); return key == "\t" && mask == flags }
                return $0.keyEquivalent == key && mask == flags
            }
        }
        guard let item, item.isEnabled, !item.isHidden else { return nil }
        return command
    }
    #endif

    var binding: KeyboardShortcut {
        switch self {
        case .newTab: KeyboardShortcut("t")
        case .privateTab: KeyboardShortcut("n", modifiers: [.command, .shift])
        case .reopenTab: KeyboardShortcut("t", modifiers: [.command, .shift])
        case .openLocation: KeyboardShortcut("l")
        case .closeTab: KeyboardShortcut("w")
        case .savePage: KeyboardShortcut("s")
        case .reload: KeyboardShortcut("r")
        case .forceReload: KeyboardShortcut("r", modifiers: [.command, .shift])
        case .readerMode: KeyboardShortcut("r", modifiers: [.command, .option])
        case .actualSize: KeyboardShortcut("0")
        case .printPage: KeyboardShortcut("p")
        case .find: KeyboardShortcut("f")
        case .findNext: KeyboardShortcut("g")
        case .findPrevious: KeyboardShortcut("g", modifiers: [.command, .shift])
        case .history: KeyboardShortcut("y")
        case .mobileDownloads: KeyboardShortcut("j", modifiers: [.command, .shift])
        case .bookmarks: KeyboardShortcut("b", modifiers: [.command, .option])
        case .bookmarkTab: KeyboardShortcut("d")
        case .bookmarkAllTabs: KeyboardShortcut("d", modifiers: [.command, .shift])
        case .searchTabs: KeyboardShortcut("a", modifiers: [.command, .shift])
        case .developer: KeyboardShortcut("i", modifiers: [.command, .option])
        case .inspect: KeyboardShortcut("c", modifiers: [.command, .option])
        case .console: KeyboardShortcut("j", modifiers: [.command, .option])
        case .viewSource: KeyboardShortcut("u", modifiers: [.command, .option])
        case .openPreview: KeyboardShortcut("o")
        }
    }
}
