import SwiftUI

#if os(macOS)
import AppKit
typealias BrowserImage = NSImage

extension NSImage {
    func jpegData(compressionQuality: CGFloat) -> Data? {
        guard let image = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: compressionQuality])
    }
}
#else
import UIKit
typealias BrowserImage = UIImage
#endif

extension Image {
    init(browserImage: BrowserImage) {
        #if os(macOS)
        self.init(nsImage: browserImage)
        #else
        self.init(uiImage: browserImage)
        #endif
    }
}

extension Color {
    #if os(macOS)
    static let browserBackground = Color(nsColor: .windowBackgroundColor)
    static let browserSecondaryBackground = Color(nsColor: .underPageBackgroundColor)
    static let browserSeparator = Color(nsColor: .separatorColor)
    static let browserControlFill = Color(nsColor: .controlColor)
    #else
    static let browserBackground = Color(uiColor: .systemBackground)
    static let browserSecondaryBackground = Color(uiColor: .secondarySystemBackground)
    static let browserSeparator = Color(uiColor: .separator)
    static let browserControlFill = Color(uiColor: .tertiarySystemFill)
    #endif
}

extension View {
    @ViewBuilder func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    @ViewBuilder func browserInputWithoutCapitalization() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
        #else
        self
        #endif
    }
}

extension ToolbarItemPlacement {
    static var browserLeading: Self {
        #if os(macOS)
        .navigation
        #else
        .topBarLeading
        #endif
    }
}

@MainActor func copyToClipboard(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

#if os(macOS)
@MainActor func copyLocalLinkToClipboard(_ text: String) -> Bool {
    let item = NSPasteboardItem()
    guard item.setString(text, forType: .string),
          item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) else { return false }
    let clipboard = NSPasteboard.general
    clipboard.prepareForNewContents(with: .currentHostOnly)
    return clipboard.writeObjects([item])
}
#endif
