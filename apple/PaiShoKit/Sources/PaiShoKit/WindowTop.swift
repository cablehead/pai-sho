#if os(macOS)
import SwiftUI

extension View {
    /// Shows a page with no title above it: the sidebar's row already says
    /// what is open. Beside the sidebar the page starts at the window's top
    /// edge. Without it, it starts below the window's buttons.
    @ViewBuilder
    func startsAtTheTop(besideSidebar: Bool) -> some View {
        if #available(macOS 15, *) {
            ignoresSafeArea(edges: besideSidebar ? .top : [])
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(besideSidebar ? .hidden : .automatic, for: .windowToolbar)
        } else {
            self
        }
    }
}

/// Copy the address a page opens at, for use in another browser: over https
/// when the page here turned out to need it.
@MainActor
func copyAddress(of page: URL) {
    let secure = Tabs.views[page]?.url?.scheme == "https" ? Peer.secureRetry(for: page) : nil
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString((secure ?? page).absoluteString, forType: .string)
}
#endif
