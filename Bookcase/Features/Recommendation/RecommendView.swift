import SwiftUI
import Foundation
import Supabase

private struct RecommendPreferences: Decodable {
    var genres: [String] = []
    var tropes: [String] = []
    var spice = -1
    var exclude_owned = true
    var exclude_finished = true
}
private struct RecommendAccountParams: Encodable, Sendable { let p_expected_user: UUID }
private struct RecommendSaveParams: Encodable, Sendable {
    let p_expected_user: UUID; let p_genres: [String]; let p_tropes: [String]; let p_spice: Int
    let p_exclude_owned: Bool; let p_exclude_finished: Bool
}
private struct RecommendQuery: Encodable, Sendable {
    let p_expected_user: UUID; let p_mode: String; let p_query: String; let p_stars: Int; let p_spice: Int
    let p_genre: String; let p_trope: String; let p_similar: UUID?; let p_offset: Int
    enum CodingKeys: String, CodingKey { case p_expected_user,p_mode,p_query,p_stars,p_spice,p_genre,p_trope,p_similar,p_offset }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_expected_user, forKey: .p_expected_user); try c.encode(p_mode, forKey: .p_mode)
        try c.encode(p_query, forKey: .p_query); try c.encode(p_stars, forKey: .p_stars); try c.encode(p_spice, forKey: .p_spice)
        try c.encode(p_genre, forKey: .p_genre); try c.encode(p_trope, forKey: .p_trope)
        if let p_similar { try c.encode(p_similar, forKey: .p_similar) } else { try c.encodeNil(forKey: .p_similar) }
        try c.encode(p_offset, forKey: .p_offset)
    }
}
private struct RecommendFeedback: Encodable, Sendable { let p_expected_user: UUID; let p_book_id: UUID; let p_dismiss: Bool }
private struct RecommendAdd: Encodable, Sendable { let p_expected_user: UUID; let p_book_id: UUID; let p_status: String }
private struct RecommendedBook: Decodable, Identifiable {
    let id: UUID; let title: String; let author: String; let isbn: String?; let description: String?; let cover_url: String?
    let publisher: String?; let page_count: Int?; let genres: [String]; let average_stars: Double?; let average_spice: Double?
    let count: Int; let recent: Int; let owned: Bool; let public_tropes: String
    var entry: ReviewCatalogEntry { .init(id: id, title: title, author: author, average_stars: average_stars, average_spice: average_spice, count: count) }
    var cover: URL? {
        // Avoid arbitrary catalog URLs; use the existing Open Library cover provider.
        guard let isbn, !isbn.isEmpty else { return nil }
        return URL(string: "https://covers.openlibrary.org/b/isbn/\(isbn)-M.jpg?default=false")
    }
}
private enum RecommendMode: String, CaseIterable, Identifiable {
    case personal, top, trending, spicy, explore
    var id: String { rawValue }
    var title: String { switch self { case .personal: "For You"; case .top: "Top Rated"; case .trending: "Trending"; case .spicy: "🌶️ Spicy"; case .explore: "Explore" } }
}
private let recommendGenres = ["Fantasy", "Romance", "Mystery", "Thriller", "Science fiction", "Horror", "Historical fiction", "Nonfiction", "Biography", "Classics", "Adventure", "Young adult"]
private let recommendTropes = ["Enemies to lovers", "Slow burn", "Found family", "Fake dating", "Magic school", "Second chance", "Forbidden love", "Forced proximity", "Chosen one", "Friends to lovers"]

struct RecommendView: View {
    @Environment(\.libraryScope) private var scope
    @EnvironmentObject private var account: AccountSession
    var body: some View {
        Group {
            if let user = scope.userID { RecommendFeed(userID: user).id(user) }
            else {
                ContentUnavailableView {
                    Label("Find your next read", systemImage: "books.vertical")
                } description: {
                    Text("Sign in to explore community reviews and personalized recommendations.")
                } actions: {
                    Button("Sign in or create account") { account.openSignIn() }.buttonStyle(.borderedProminent)
                }
            }
        }.navigationTitle("Recommend")
    }
}
private struct RecommendCover: View {
    let book: RecommendedBook
    var body: some View {
        AsyncImage(url: book.cover) { phase in
            if let image = phase.image { image.resizable().scaledToFit() }
            else { RoundedRectangle(cornerRadius: 5).fill(.quaternary).overlay { Image(systemName: "book.closed").foregroundStyle(.secondary) } }
        }.frame(width: 58, height: 86).accessibilityHidden(true)
    }
}
private struct RecommendFeed: View {
    let userID: UUID
    var similar: UUID? = nil
    @State private var mode: RecommendMode = .personal
    @State private var query = ""
    @State private var genre = ""
    @State private var trope = ""
    @State private var stars = 0
    @State private var spice = -1
    @State private var rows: [RecommendedBook] = []
    @State private var busy = false
    @State private var message: String?
    @State private var offset = 0
    @State private var more = false
    @State private var active: RecommendQuery?
    @State private var preferences = false
    @State private var resetConfirmation = false
    var body: some View {
        List {
            Section {
                if similar == nil {
                    Picker("Discover", selection: $mode) { ForEach(RecommendMode.allCases) { Text($0.title).tag($0) } }
                    Text(mode == .personal ? "Based on your preferences, highly rated authors and community ratings." : mode == .trending ? "Ranked by reviews updated in the last 30 days." : "Explore the shared Bookcase catalog.").font(.caption).foregroundStyle(.secondary)
                }
                TextField("Title, author or ISBN", text: $query).submitLabel(.search).onSubmit { Task { await load(reset: true) } }
                Picker("Minimum stars", selection: $stars) { Text("Any").tag(0); ForEach(1...5,id: \.self) { Text("\($0) stars").tag($0) } }
                Picker("Minimum spice", selection: $spice) { Text("Any").tag(-1); ForEach(0...5,id: \.self) { Text("\($0) 🌶️").tag($0) } }
                Picker("Genre", selection: $genre) { Text("Any").tag(""); ForEach(recommendGenres,id: \.self) { Text($0).tag($0) } }
                TextField("Trope (optional)", text: $trope)
                Button("Apply filters") { Task { await load(reset: true) } }
                Button("Clear filters") { query = ""; genre = ""; trope = ""; stars = 0; spice = -1; Task { await load(reset: true) } }
            }.disabled(busy)
            Section(similar == nil ? mode.title : "Similar books") {
                if busy { ProgressView("Finding books…") }
                if let message { Text(message).foregroundStyle(.secondary); Button("Retry") { Task { await load(reset: true) } }.disabled(busy) }
                if rows.isEmpty && !busy && message == nil { Text("No matching books yet. Try broader filters or change your reading preferences. The catalog grows as members add books.").foregroundStyle(.secondary) }
                ForEach(rows) { book in
                    NavigationLink { RecommendDetail(userID: userID, book: book, changed: { Task { await load(reset: true) } }) } label: {
                        HStack(alignment: .top, spacing: 12) {
                            RecommendCover(book: book)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(book.title).font(.headline)
                                Text(book.author).font(.subheadline).foregroundStyle(.secondary)
                                ReviewRatingBadge(stars: book.average_stars, spice: book.average_spice)
                                Text(book.count == 0 ? "Not rated yet" : "\(book.count) ratings").font(.caption).foregroundStyle(.secondary)
                                if book.owned { Text("In your Bookcase").font(.caption) }
                            }
                        }
                    }
                }
                if more { Button("Load more") { Task { await load(reset: false) } }.disabled(busy) }
            }
            if similar == nil { Section("Community") {
                NavigationLink("Community reviews and blocked readers") { ReviewDiscoveryView(userID: userID) }
                Button("Restore dismissed recommendations") { resetConfirmation = true }.disabled(busy)
            } }
        }
        .navigationTitle(similar == nil ? "Recommend" : "Similar books")
        .toolbar { if similar == nil { ToolbarItem(placement: .primaryAction) { Button { preferences = true } label: { Label("Reading preferences", systemImage: "slider.horizontal.3") } } } }
        .sheet(isPresented: $preferences, onDismiss: { Task { await load(reset: true) } }) { NavigationStack { RecommendPreferencesView(userID: userID) } }
        .confirmationDialog("Restore all dismissed recommendations?", isPresented: $resetConfirmation, titleVisibility: .visible) { Button("Restore") { Task { await resetDismissed() } } }
        .task { await load(reset: true) }
        .onChange(of: mode) { _, _ in Task { await load(reset: true) } }
        .refreshable { await load(reset: true) }
    }
    @MainActor private func load(reset: Bool) async {
        guard !busy else { return }; busy = true; message = nil; defer { busy = false }
        if reset {
            rows = []; offset = 0; more = false
            active = RecommendQuery(p_expected_user: userID, p_mode: similar == nil ? mode.rawValue : "similar", p_query: String(query.prefix(200)), p_stars: stars, p_spice: spice, p_genre: String(genre.prefix(100)), p_trope: String(trope.prefix(100)), p_similar: similar, p_offset: 0)
        }
        guard let a = active else { return }
        let params = RecommendQuery(p_expected_user: a.p_expected_user, p_mode: a.p_mode, p_query: a.p_query, p_stars: a.p_stars, p_spice: a.p_spice, p_genre: a.p_genre, p_trope: a.p_trope, p_similar: a.p_similar, p_offset: offset)
        do {
            let c = try await ReviewCommunity.client(userID)
            let page: [RecommendedBook] = try await c.rpc("bookcase_recommend_books", params: params).execute().value
            _ = try await ReviewCommunity.client(userID); try Task.checkCancellation()
            let seen = Set(rows.map(\.id)); rows += page.filter { !seen.contains($0.id) }; offset += page.count; more = page.count == 25
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
    @MainActor private func resetDismissed() async {
        guard !busy else { return }
        do { let c = try await ReviewCommunity.client(userID); let _: Bool = try await c.rpc("bookcase_recommend_reset", params: RecommendAccountParams(p_expected_user: userID)).execute().value; await load(reset: true) }
        catch { message = error.localizedDescription }
    }
}
private struct RecommendDetail: View {
    let userID: UUID
    let book: RecommendedBook
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var owned = false
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 16) { RecommendCover(book: book); VStack(alignment: .leading, spacing: 8) { Text(book.title).font(.title2.bold()); Text(book.author).foregroundStyle(.secondary); ReviewRatingBadge(stars: book.average_stars, spice: book.average_spice); Text("\(book.count) ratings").font(.caption) } }
                if let isbn = book.isbn { LabeledContent("ISBN", value: isbn) }
                if let publisher = book.publisher { LabeledContent("Publisher", value: publisher) }
                if let pages = book.page_count { LabeledContent("Pages", value: String(pages)) }
                if !book.genres.isEmpty { Text(book.genres.joined(separator: ", ")) }
                if !book.public_tropes.isEmpty { LabeledContent("Community tropes", value: book.public_tropes) }
                if let description = book.description, !description.isEmpty { Text(description) }
            }
            Section("Discover") {
                NavigationLink("Read community reviews") { BookReviewsView(discovery: book.entry, userID: userID) }
                NavigationLink("Find similar books") { RecommendFeed(userID: userID, similar: book.id) }
            }
            Section("Your Bookcase") {
                if owned || book.owned { Label("Already in your Bookcase", systemImage: "checkmark.circle") }
                else {
                    Button("Add to Bookcase") { Task { await add(status: "unread") } }.disabled(busy)
                    Button("Want to read") { Task { await add(status: "wishList") } }.disabled(busy)
                }
                Button("Not interested", role: .destructive) { Task { await hide() } }.disabled(busy)
                if busy { ProgressView() }; if let message { Text(message).font(.footnote) }
            }
        }.navigationTitle("Book details").navigationBarTitleDisplayMode(.inline)
    }
    @MainActor private func add(status: String) async {
        guard !busy else { return }; busy = true; defer { busy = false }; message = nil
        do { let c = try await ReviewCommunity.client(userID); let _: UUID = try await c.rpc("bookcase_add_catalog_book", params: RecommendAdd(p_expected_user: userID, p_book_id: book.id, p_status: status)).execute().value; _ = try await ReviewCommunity.client(userID); owned = true; message = "Saved online. Your Bookcase will update automatically." }
        catch { message = error.localizedDescription }
    }
    @MainActor private func hide() async {
        guard !busy else { return }; busy = true; defer { busy = false }
        do { let c = try await ReviewCommunity.client(userID); let _: Bool = try await c.rpc("bookcase_recommend_dismiss", params: RecommendFeedback(p_expected_user: userID, p_book_id: book.id, p_dismiss: true)).execute().value; _ = try await ReviewCommunity.client(userID); changed(); dismiss() }
        catch { message = error.localizedDescription }
    }
}
private struct RecommendPreferencesView: View {
    let userID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var prefs = RecommendPreferences()
    @State private var busy = true
    @State private var loaded = false
    @State private var message: String?
    var body: some View {
        Form {
            if busy { ProgressView() }
            if let message { Text(message).foregroundStyle(.secondary); if !loaded { Button("Retry") { Task { await load() } } } }
            if loaded {
                Section("Favorite genres") { ForEach(recommendGenres,id: \.self) { value in Toggle(value, isOn: selection(value, path: \.genres)) } }
                Section("Favorite tropes") { ForEach(recommendTropes,id: \.self) { value in Toggle(value, isOn: selection(value, path: \.tropes)) } }
                Section("Preferences") {
                    Picker("Preferred spice", selection: $prefs.spice) { Text("Any").tag(-1); ForEach(0...5,id: \.self) { Text("\($0) 🌶️").tag($0) } }
                    Toggle("Exclude owned books", isOn: $prefs.exclude_owned)
                    Toggle("Exclude finished books", isOn: $prefs.exclude_finished)
                    Text("Spice preference influences ranking; use the feed's filters for a minimum. Preferences sync to your account.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.disabled(busy).navigationTitle("Reading preferences")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }; ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } }.disabled(busy || !loaded) } }
        .task { await load() }
    }
    private func selection(_ value: String, path: WritableKeyPath<RecommendPreferences,[String]>) -> Binding<Bool> {
        Binding(get: { prefs[keyPath: path].contains(value) }, set: { enabled in if enabled { if !prefs[keyPath: path].contains(value) { prefs[keyPath: path].append(value) } } else { prefs[keyPath: path].removeAll { $0 == value } } })
    }
    @MainActor private func load() async {
        busy = true; defer { busy = false }; message = nil
        do { let c = try await ReviewCommunity.client(userID); let result: RecommendPreferences = try await c.rpc("bookcase_recommend_preferences", params: RecommendAccountParams(p_expected_user: userID)).execute().value; _ = try await ReviewCommunity.client(userID); prefs = result; loaded = true }
        catch { message = error.localizedDescription }
    }
    @MainActor private func save() async {
        guard loaded && !busy else { return }; busy = true; defer { busy = false }; message = nil
        do { let c = try await ReviewCommunity.client(userID); let _: Bool = try await c.rpc("bookcase_save_recommend_preferences", params: RecommendSaveParams(p_expected_user: userID,p_genres: prefs.genres,p_tropes: prefs.tropes,p_spice: prefs.spice,p_exclude_owned: prefs.exclude_owned,p_exclude_finished: prefs.exclude_finished)).execute().value; _ = try await ReviewCommunity.client(userID); dismiss() }
        catch { message = error.localizedDescription }
    }
}
