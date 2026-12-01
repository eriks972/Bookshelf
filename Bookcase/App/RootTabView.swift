import SwiftUI

struct RootTabView: View {
    var body: some View {
        TabView {
            NavigationStack { LibraryView() }
                .tabItem { Label("Bookcase", systemImage: "books.vertical") }
            NavigationStack { ReadingView() }
                .tabItem { Label("Reading", systemImage: "book") }
            NavigationStack {
                PlaceholderView(title: "Scan", symbol: "barcode.viewfinder", detail: "Barcode and camera scanning are planned for a later phase.")
            }.tabItem { Label("Scan", systemImage: "barcode.viewfinder") }
            NavigationStack { StatisticsView() }
                .tabItem { Label("Stats", systemImage: "chart.bar") }
            NavigationStack {
                PlaceholderView(title: "Profile", symbol: "person.crop.circle", detail: "Preferences and data management will appear here.")
            }.tabItem { Label("Profile", systemImage: "person.crop.circle") }
        }
    }
}
