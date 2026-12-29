import Cafe
import ClaudeUsage
import PendingPRs
import Toast

@_cdecl("rex_extensions_start")
public func rexExtensionsStart() {
    MainActor.assumeIsolated {
        UsagePanels.shared.start()
        PendingHost.shared.start()
        ToastHost.shared.start()
        CafeHost.shared.start()
    }
}
