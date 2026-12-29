import AppKit
import CafeTree

final class PaneTreeView: TreeView {
    private var pane: Pane?

    var hasFocus: Bool { window?.isKeyWindow == true && window?.firstResponder === superview }

    override var followsPointer: Bool { NSApp.isActive && hasFocus }

    // Without this, a drag would also select terminal text under the tree.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(superview) }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    func place(on pane: Pane) {
        self.pane = pane
        frame = pane.view.bounds
        pane.view.addSubview(self, positioned: .above, relativeTo: nil)
    }

    override func draw(link: CADisplayLink) {
        guard pane?.isCurrent == true else {
            removeFromSuperview()
            return
        }
        super.draw(link: link)
    }
}
