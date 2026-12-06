import SwiftUI

struct TabTitle: View {
    let title: String
    var maxLines = 1

    var body: some View {
        Text(title.split(whereSeparator: \.isNewline).joined(separator: " "))
            .lineLimit(maxLines)
            .truncationMode(.tail)
            .accessibilityLabel(title)
    }
}
