import SwiftUI

@main
@MainActor
struct WebShellApp: App {
    @StateObject private var store = ShellStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
    }
}
