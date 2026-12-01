import SwiftUI

@main
struct MusicAIApp: App {
    var body: some Scene {
        WindowGroup("Composer") { ContentView() }
            .windowResizability(.contentMinSize)
            .commands {
                if Uninstaller.available {
                    CommandGroup(after: .appInfo) {
                        Divider()
                        Button("Uninstall Composer…") { Uninstaller.confirmAndRun() }
                    }
                }
            }
        Settings { AudioSettingsView() }
    }
}
