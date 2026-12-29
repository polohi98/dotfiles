import CafeTree
import ScreenSaver

@objc(CafeSaverView)
final class CafeSaverView: ScreenSaverView {
    private static let terminalBackground = NSColor(srgbRed: 40 / 255, green: 40 / 255, blue: 40 / 255, alpha: 1)

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        do {
            guard let renderer = try TreeRenderer(), let tree = TreeView(renderer: renderer) else { return }
            tree.frame = bounds
            addSubview(tree)
        } catch {
            NSLog("Cafe: %@", "\(error)")
        }
        // macOS can keep the view after the saver ends without calling stopAnimation:
        // https://aerialscreensaver.github.io/developers/appex-lifecycle/
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(removeTree),
            name: Notification.Name("com.apple.screensaver.willstop"), object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: NSRect) {
        Self.terminalBackground.setFill()
        rect.fill()
    }

    @objc private func removeTree() { subviews.forEach { $0.removeFromSuperview() } }
}
