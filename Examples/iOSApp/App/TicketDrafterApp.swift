import SwiftUI
import TicketDrafterFeature

@main
struct TicketDrafterApp: App {
    init() {
        // OSLog + Library/Logs file + in-app buffer (Settings › Logs); once per process.
        AppLogging.shared.bootstrap()
    }

    var body: some Scene {
        WindowGroup { RootView() }
    }
}
