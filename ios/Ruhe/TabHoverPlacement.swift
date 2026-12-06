import CoreGraphics

enum TabHoverPlacement {
    static let titleHeight: CGFloat = 54

    static func card(anchor: CGRect, in window: CGSize, besideTab: Bool, showsImage: Bool) -> CGRect? {
        let margin: CGFloat = 8, gap: CGFloat = 7
        let available = CGRect(origin: .zero, size: window).insetBy(dx: margin, dy: margin)
        guard window.width > 2 * margin, window.height >= titleHeight + 2 * margin,
              !anchor.isEmpty, anchor.intersects(available) else { return nil }
        let width = min(256, available.width)
        let wantedHeight: CGFloat = showsImage ? 208 : titleHeight
        let beside = besideTab && anchor.maxX + gap + width <= available.maxX
        if beside {
            let height = min(wantedHeight, available.height)
            let y = min(max(anchor.minY, available.minY), available.maxY - height)
            return CGRect(x: anchor.maxX + gap, y: y, width: width, height: height)
        }
        let bottom = anchor.maxY + gap
        let top = anchor.minY - gap
        let below = available.maxY - bottom
        let above = top - available.minY
        let placeBelow = below >= wantedHeight || below >= above
        let height = min(wantedHeight, placeBelow ? below : above)
        guard height >= titleHeight else { return nil }
        let x = min(max(anchor.minX, available.minX), available.maxX - width)
        let y = placeBelow ? bottom : top - height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
