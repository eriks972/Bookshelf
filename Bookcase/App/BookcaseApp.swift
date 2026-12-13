import SwiftUI
import SwiftData
@main
struct BookcaseApp: App {
    var body: some Scene {
        WindowGroup {
            AccountRoot { RootTabView() }
        }
    }
}
