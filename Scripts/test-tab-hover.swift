import CoreGraphics

@main struct TestTabHover {
    static func main() {
        let window = CGSize(width: 720, height: 480)
        let top = TabHoverPlacement.card(anchor: CGRect(x: 669, y: 30, width: 43, height: 33), in: window,
                                         besideTab: false, showsImage: true)
        assert(top == CGRect(x: 456, y: 70, width: 256, height: 208))
        let side = TabHoverPlacement.card(anchor: CGRect(x: 8, y: 435, width: 210, height: 33), in: window,
                                          besideTab: true, showsImage: false)
        assert(side == CGRect(x: 225, y: 418, width: 256, height: 54))
        let narrow = TabHoverPlacement.card(anchor: CGRect(x: 0, y: 10, width: 50, height: 33), in: CGSize(width: 100, height: 240),
                                            besideTab: false, showsImage: true)
        assert(narrow == CGRect(x: 8, y: 50, width: 84, height: 182))
        assert(TabHoverPlacement.card(anchor: CGRect(x: 300, y: 425, width: 100, height: 33), in: window,
                                      besideTab: false, showsImage: true) == CGRect(x: 300, y: 210, width: 256, height: 208))
        assert(TabHoverPlacement.card(anchor: CGRect(x: 730, y: 10, width: 40, height: 40), in: window,
                                      besideTab: false, showsImage: true) == nil)
        print("Tab hover preview placement passed")
    }
}
