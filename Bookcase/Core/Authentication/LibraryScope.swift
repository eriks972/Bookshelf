import Foundation
import SwiftUI
import SwiftData

// The existing default SwiftData store and preferences remain the guest library.
// Each authenticated account has its own separate store, settings and covers.
struct LibraryScope: Equatable, Hashable, Sendable {
    let userID: UUID?
    static let guest = Self(userID: nil)
    var key: String { userID?.uuidString.lowercased() ?? "guest" }
    var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("BookcaseAccounts", isDirectory: true)
            .appendingPathComponent(key, isDirectory: true)
    }
    var defaults: UserDefaults {
        guard userID != nil else { return .standard }
        // A valid deterministic suite name; never fall back to guest defaults.
        return UserDefaults(suiteName: "Bookcase.account.\(key)")!
    }
    var coversDirectory: URL {
        let base = userID == nil ? URL.applicationSupportDirectory : directory
        return base.appendingPathComponent("BookcaseCovers", isDirectory: true)
    }
    @MainActor func makeContainer() throws -> ModelContainer {
        if userID == nil { return try ModelContainer(for: Book.self, Shelf.self) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let schema = Schema([Book.self, Shelf.self])
        let config = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("Library.store"), cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }
}
private struct LibraryScopeKey: EnvironmentKey { static let defaultValue = LibraryScope.guest }
extension EnvironmentValues {
    var libraryScope: LibraryScope {
        get { self[LibraryScopeKey.self] }
        set { self[LibraryScopeKey.self] = newValue }
    }
}
