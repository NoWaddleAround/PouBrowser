import AppKit

@main
struct TestExtensionShortcuts {
    @MainActor static func main() throws {
        let shortcut = ExtensionShortcut(key: "Y", modifiers: [.command, .shift, .capsLock])!
        assert(shortcut == ExtensionShortcut(key: "y", modifiers: [.command, .shift]))
        assert(shortcut != ExtensionShortcut(key: "y", modifiers: [.command]))
        assert(ExtensionShortcut(key: "y", modifiers: [.shift]) == nil)
        assert(ExtensionShortcut(key: "y", modifiers: [.control, .option]) == nil)
        assert(ExtensionShortcut(key: "y", modifiers: [.command, .function]) == nil)
        assert(ExtensionShortcut(key: "secret", modifiers: [.command]) == nil)

        let menu = NSMenu()
        let submenu = NSMenu()
        let item = NSMenuItem(title: "Browser command", action: nil, keyEquivalent: "Y")
        submenu.addItem(item)
        let parent = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        menu.addItem(parent)
        assert(shortcut.isReserved(in: menu))
        assert(!ExtensionShortcut(key: "y", modifiers: [.command])!.isReserved(in: menu))
        assert(ExtensionShortcut(key: "x", modifiers: [.command])!.isReserved(in: NSMenu()))
        assert(ExtensionShortcut(key: "3", modifiers: [.command, .shift, .control])!.isReserved(in: NSMenu()))
        assert(ExtensionShortcut(key: "q", modifiers: [.command, .control])!.isReserved(in: NSMenu()))
        submenu.addItem(NSMenuItem(title: "Zoom", action: nil, keyEquivalent: "+"))
        let shiftedDigit = ExtensionShortcut(key: "7", modifiers: [.command, .shift])!
        assert(shiftedDigit.isReserved(in: menu, shiftedCharacter: "+"))

        assert(BrowserMenuShortcut.openLocation.binding.key.character == "l")
        assert(ExtensionShortcut(key: "l", modifiers: .command)!.isReservedForMobile)
        assert(ExtensionShortcut(key: "j", modifiers: [.command, .shift])!.isReservedForMobile)
        assert(ExtensionShortcut(key: "b", modifiers: [.command, .option])!.isReservedForMobile)
        assert(ExtensionShortcut(key: "3", modifiers: [.command, .shift])!.isReservedForMobile)
        assert(ExtensionShortcut(key: "o", modifiers: .command)!.isReservedForMobile)
        assert(ExtensionShortcut(key: "d", modifiers: [.command, .option])!.isReservedForMobile)
        assert(!shortcut.isReservedForMobile)

        let encoded = try PropertyListEncoder().encode(shortcut)
        let restored = try PropertyListDecoder().decode(ExtensionShortcut.self, from: encoded)
        assert(restored == shortcut)
        let previousMacAssignment = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>key</key><string>y</string><key>flags</key><integer>1179648</integer></dict></plist>
            """.utf8)
        let migrated = try PropertyListDecoder().decode(ExtensionShortcut.self, from: previousMacAssignment)
        assert(migrated == shortcut)
        print("Extension shortcut modifiers, native conflicts and persistence passed")
    }
}
