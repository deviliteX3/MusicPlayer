import SwiftUI

@main
struct MusicPlayerApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var player = PlayerManager()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .tint(.green)
        }
    }
}
