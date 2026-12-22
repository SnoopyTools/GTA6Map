import SwiftUI

@main
struct GTA6MapApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .tint(Theme.pink)
                .preferredColorScheme(.dark)
                .task { await store.start() }
        }
    }
}

enum Theme {
    static let pink = Color(red: 1, green: 0.37, blue: 0.64)
    static let ink = Color(red: 0.09, green: 0.08, blue: 0.15)
    static let card = Color(red: 0.15, green: 0.13, blue: 0.22)
}
