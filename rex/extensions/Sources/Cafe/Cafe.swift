import AppKit
import CafeTree
import RexKit

/// Grows a tree over one pane until the process that asked for it exits.
@MainActor
public final class CafeHost {
    public static let shared = CafeHost()
    private static let socketPath = NSHomeDirectory() + "/Library/Caches/rex-cafe.sock"

    private struct Shown {
        let block: String
        let tree: PaneTreeView
        let exit: DispatchSourceProcess
        let keyMonitor: Any?
    }

    private var listener: Listener?
    private var renderer: TreeRenderer?
    private var shown: [pid_t: Shown] = [:]
    private var placement: Timer?

    public func start() {
        listener = Listener(path: Self.socketPath) { line in
            let words = String(decoding: line, as: UTF8.self).split(whereSeparator: \.isWhitespace)
            guard words.count == 2, let pid = pid_t(words[0]), pid > 1 else { return "bad request" }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    CafeHost.shared.show(over: String(words[1]), until: pid) ? "ok" : "failed"
                }
            }
        }
    }

    private func show(over block: String, until pid: pid_t) -> Bool {
        guard shown[pid] == nil, let pane = Pane.showing(block) else { return false }
        do {
            renderer = try renderer ?? TreeRenderer()
        } catch {
            NSLog("Cafe: %@", "\(error)")
        }
        guard let renderer, let tree = PaneTreeView(renderer: renderer) else { return false }
        tree.place(on: pane)
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        exit.setEventHandler { MainActor.assumeIsolated { CafeHost.shared.hide(pid) } }
        exit.resume()
        let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak tree] event in
            guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                let key = event.charactersIgnoringModifiers
            else { return event }
            return MainActor.assumeIsolated {
                guard let tree, tree.hasFocus else { return false }
                return CafeHost.shared.press(key, on: tree, of: pid)
            } ? nil : event
        }
        shown[pid] = Shown(block: block, tree: tree, exit: exit, keyMonitor: keyMonitor)
        placement = placement ?? Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { CafeHost.shared.placeTrees() }
        }
        if kill(pid, 0) != 0 { hide(pid) }
        return true
    }

    private func press(_ key: String, on tree: PaneTreeView, of pid: pid_t) -> Bool {
        switch key {
        case "q": kill(pid, SIGINT)
        case "n": tree.garden.growNewTree()
        default:
            guard let number = Int(key), let season = Season(rawValue: number - 1) else { return false }
            tree.garden.setSeason(season)
        }
        return true
    }

    private func placeTrees() {
        for entry in shown.values where entry.tree.superview == nil {
            if let pane = Pane.showing(entry.block) { entry.tree.place(on: pane) }
        }
    }

    private func hide(_ pid: pid_t) {
        guard let closed = shown.removeValue(forKey: pid) else { return }
        closed.exit.cancel()
        if let keyMonitor = closed.keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        closed.tree.removeFromSuperview()
        if shown.isEmpty {
            placement?.invalidate()
            placement = nil
        }
    }
}
