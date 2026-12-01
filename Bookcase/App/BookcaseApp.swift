import SwiftUI
import SwiftData

@main
struct BookcaseApp: App {
    var body: some Scene {
        WindowGroup { RootTabView() }
            .modelContainer(for: [Book.self, Shelf.self])
    }
}
