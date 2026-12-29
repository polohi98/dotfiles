import AppKit

/// A Rex terminal view and the block it shows. Rex reuses the view for another block when the tab changes.
@MainActor
struct Pane {
    let view: NSView
    private let identity: AnyHashable

    var isCurrent: Bool { Self.identity(of: view) == identity }

    static func showing(_ block: String) -> Pane? {
        guard let surface = NSClassFromString("GhosttyTerminal.SurfaceView") else { return nil }
        for window in NSApp.windows {
            guard let content = window.contentView else { continue }
            for view in terminals(in: content, surface) {
                if let identity = identity(of: view), "\(identity)".contains("\"\(block)\"") {
                    return Pane(view: view, identity: identity)
                }
            }
        }
        return nil
    }

    private static func terminals(in view: NSView, _ surface: AnyClass) -> [NSView] {
        view.isKind(of: surface) ? [view] : view.subviews.flatMap { terminals(in: $0, surface) }
    }

    private static func identity(of view: NSView) -> AnyHashable? {
        let property = Mirror(reflecting: view).children.first { $0.label == "inputSourceIdentity" }
        return property?.value as? AnyHashable
    }
}
