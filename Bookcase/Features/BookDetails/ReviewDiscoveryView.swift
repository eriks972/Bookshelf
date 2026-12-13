import SwiftUI
import Supabase

struct ReviewCatalogEntry: Decodable, Identifiable {
    let id: UUID
    let title: String
    let author: String
    let average_stars: Double?
    let average_spice: Double?
    let count: Int
}
struct LibraryRating: Decodable, Identifiable {
    let id: UUID
    let average_stars: Double?
    let average_spice: Double?
    let count: Int
}
struct ReviewRatingBadge: View {
    let stars: Double?
    let spice: Double?
    var body: some View {
        HStack(spacing: 6) {
            if let stars { Label(String(format: "%.1f", stars), systemImage: "star.fill").foregroundStyle(.orange) }
            if let spice { Text("🌶️ \(String(format: "%.1f", spice))").foregroundStyle(.primary) }
        }.font(.caption).accessibilityElement(children: .combine)
    }
}
private struct RatingParams: Encodable, Sendable { let p_expected_user: UUID; let p_item_ids: [UUID] }
private struct DiscoverParams: Encodable, Sendable { let p_expected_user: UUID; let p_query: String; let p_stars: Int; let p_spice: Int; let p_trope: String; let p_offset: Int }
private struct UserParams: Encodable, Sendable { let p_expected_user: UUID }
private struct UnblockParams: Encodable, Sendable { let p_expected_user: UUID; let p_blocked: UUID }
private struct BlockedReader: Decodable, Identifiable { let id: UUID; let name: String }
@MainActor enum ReviewCommunity {
    static func client(_ user: UUID) async throws -> SupabaseClient {
        let c = SupabaseManager.shared.client
        let session = try await c.auth.session
        guard session.user.id == user, !session.isExpired else { throw NSError(domain: "Bookcase", code: 401, userInfo: [NSLocalizedDescriptionKey: "Account changed. Sign in again."]) }
        return c
    }
    static func ratings(user: UUID, ids: [UUID]) async throws -> [UUID: LibraryRating] {
        let c = try await client(user)
        var result: [UUID: LibraryRating] = [:]
        for start in stride(from: 0, to: ids.count, by: 200) {
            let rows: [LibraryRating] = try await c.rpc("bookcase_library_ratings", params: RatingParams(p_expected_user: user, p_item_ids: Array(ids[start..<min(start+200,ids.count)]))).execute().value
            for row in rows { result[row.id] = row }
        }
        _ = try await client(user); try Task.checkCancellation(); return result
    }
}
struct ReviewDiscoveryView: View {
    let userID: UUID
    @State private var query = ""
    @State private var trope = ""
    @State private var stars = 0
    @State private var spice = -1
    @State private var rows: [ReviewCatalogEntry] = []
    @State private var busy = false
    @State private var message: String?
    @State private var more = false
    @State private var offset = 0
    @State private var activeQuery = ""
    @State private var activeTrope = ""
    @State private var activeStars = 0
    @State private var activeSpice = -1
    var body: some View {
        List {
            Section("Find your next read") {
                TextField("Title, author or ISBN", text: $query)
                TextField("Trope (optional)", text: $trope)
                Picker("Minimum stars", selection: $stars) { Text("Any").tag(0); ForEach(1...5,id: \.self) { Text("\($0) stars").tag($0) } }
                Picker("Minimum spice", selection: $spice) { Text("Any").tag(-1); ForEach(0...5,id: \.self) { Text("\($0) 🌶️").tag($0) } }
                Button("Search community books") { Task { await search(reset: true) } }.disabled(busy)
            }
            Section("Community recommendations") {
                if rows.isEmpty && !busy { Text("No reviewed books match these filters.").foregroundStyle(.secondary) }
                ForEach(rows) { row in
                    NavigationLink {
                        BookReviewsView(
                            discovery: row,
                            userID: userID
                        )
                    } label: {
                        VStack(alignment: .leading) {
                            Text(row.title)
                                .font(.headline)

                            Text(row.author)
                                .font(.caption)

                            ReviewRatingBadge(
                                stars: row.average_stars,
                                spice: row.average_spice
                            )

                            Text("\(row.count) ratings")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if more { Button("Load more") { Task { await search(reset: false) } }.disabled(busy) }
                if busy { ProgressView() }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            Section("Safety") { NavigationLink("Blocked readers") { ReviewBlockedReadersView(userID: userID) } }
        }.navigationTitle("Community discovery").task { await search(reset: true) }.refreshable { await search(reset: true) }
    }
    @MainActor private func search(reset: Bool) async {
        guard !busy else { return }; busy = true; message = nil; defer { busy = false }
        if reset { offset = 0; rows = []; more = false; activeQuery = String(query.prefix(200)); activeTrope = String(trope.prefix(100)); activeStars = stars; activeSpice = spice }
        do { let c = try await ReviewCommunity.client(userID); let result: [ReviewCatalogEntry] = try await c.rpc("bookcase_review_discover", params: DiscoverParams(p_expected_user: userID, p_query: activeQuery, p_stars: activeStars, p_spice: activeSpice, p_trope: activeTrope, p_offset: offset)).execute().value; _ = try await ReviewCommunity.client(userID); try Task.checkCancellation(); let existing = Set(rows.map(\.id)); rows += result.filter { !existing.contains($0.id) }; offset += result.count; more = result.count == 25 } catch { message = error.localizedDescription }
    }
}
private struct ReviewBlockedReadersView: View {
    let userID: UUID
    @State private var rows: [BlockedReader] = []
    @State private var message: String?
    var body: some View { List { ForEach(rows) { row in HStack { Text(row.name); Spacer(); Button("Unblock") { Task { await unblock(row.id) } } } }; if rows.isEmpty { Text("No blocked readers") }; if let message { Text(message) } }.navigationTitle("Blocked readers").task { await load() } }
    @MainActor private func load() async { do { let c = try await ReviewCommunity.client(userID); let result: [BlockedReader] = try await c.rpc("bookcase_review_blocks", params: UserParams(p_expected_user: userID)).execute().value; _ = try await ReviewCommunity.client(userID); rows = result } catch { message = error.localizedDescription } }
    @MainActor private func unblock(_ id: UUID) async { do { let c = try await ReviewCommunity.client(userID); let _: Bool = try await c.rpc("bookcase_review_unblock", params: UnblockParams(p_expected_user: userID, p_blocked: id)).execute().value; await load() } catch { message = error.localizedDescription } }
}
