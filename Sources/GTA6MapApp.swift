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
                .task {
                    await store.start()
                    Demo.run(store)
                }
        }
    }
}

enum Theme {
    static let pink = Color(red: 1, green: 0.37, blue: 0.64)
    static let ink = Color(red: 0.09, green: 0.08, blue: 0.15)
    static let card = Color(red: 0.15, green: 0.13, blue: 0.22)
}

/// Opens a given screen when launched with `-demo <name>`; the build uses it to take screenshots.
enum Demo {
    @MainActor static func run(_ store: Store) {
        switch UserDefaults.standard.string(forKey: "demo") {
        case "detail":
            if let i = store.data.items.first(where: { $0.kind == "card" && $0.screenshot != nil }) { store.select(i) }
        case "filters": store.sheet = .filters
        case "options": store.sheet = .options
        case "query":
            store.mapQuery = "flamingo"
            store.frameShown()
        case "zoom":
            store.go(.rect(CGRect(x: 555, y: 480, width: 18, height: 18)))
        default: break
        }
    }
}
