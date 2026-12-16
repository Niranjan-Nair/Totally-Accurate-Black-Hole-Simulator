// "TABHS Installer.app": puts the simulator and its wallpaper in Applications. scripts/release-mac.sh builds it.
import SwiftUI

final class InstallerDelegate: NSObject, NSApplicationDelegate {
    @MainActor let model = InstallerModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    @MainActor func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        if case .working = model.stage { return .terminateCancel }   // (not halfway through)
        return .terminateNow
    }

    @MainActor func applicationWillTerminate(_ note: Notification) { model.removed?.ejectAfterQuitting() }
}

@main struct InstallerApp: SwiftUI.App {
    @NSApplicationDelegateAdaptor private var delegate: InstallerDelegate

    var body: some Scene {
        Window("TABHS Installer", id: "installer") { InstallerView(model: delegate.model).task { await delegate.model.look() } }
            .windowResizability(.contentSize)
    }
}
