import SwiftUI
import SwiftData
import Supabase
import Foundation
import UIKit

private struct ReviewEntry: Decodable, Identifiable {
    let id: UUID
    let name: String
    let stars: Int
    let spice: Int?
    let journal: [String: String]
    let spoilers: Bool
    let journal_public: Bool
    let is_mine: Bool
}
private struct ReviewPage: Decodable {
    let count: Int
    let average_stars: Double?
    let average_spice: Double?
    let spice_count: Int
    let mine: ReviewEntry?
    let reviews: [ReviewEntry]
}
private struct ReviewItemParams: Encodable, Sendable {
    let p_expected_user: UUID
    let p_item_id: UUID
}
private struct ReviewReadParams: Encodable, Sendable {
    let p_expected_user: UUID
    let p_book_id: UUID
    let p_offset: Int
}
private struct ReviewSaveParams: Encodable, Sendable {
    let p_expected_user: UUID
    let p_item_id: UUID
    let p_stars: Int
    let p_spice: Int?
    let p_journal: [String: String]
    let p_spoilers: Bool
    let p_journal_public: Bool
    enum CodingKeys: String, CodingKey { case p_expected_user, p_item_id, p_stars, p_spice, p_journal, p_spoilers, p_journal_public }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(p_expected_user, forKey: .p_expected_user)
        try c.encode(p_item_id, forKey: .p_item_id)
        try c.encode(p_stars, forKey: .p_stars)
        if let p_spice { try c.encode(p_spice, forKey: .p_spice) } else { try c.encodeNil(forKey: .p_spice) }
        try c.encode(p_journal, forKey: .p_journal)
        try c.encode(p_spoilers, forKey: .p_spoilers)
        try c.encode(p_journal_public, forKey: .p_journal_public)
    }
}
private let journalFields: [(String, String)] = [
    ("format", "Reading format"), ("genres", "Genres"), ("startDate", "Start date"), ("endDate", "End date"),
    ("tropes", "Tropes"), ("mood", "Mood"), ("feelings", "My feelings"), ("characters", "Favorite characters"),
    ("summary", "Summary / review"), ("favoriteMoments", "Favorite moments"), ("worstMoments", "Least favorite moments")
]

struct BookReviewsView: View {
    private let itemID: UUID?
    let userID: UUID
    let discovery: ReviewCatalogEntry?
    private let fallbackTitle: String
    private let fallbackAuthor: String
    @Query private var matchingBooks: [Book]
    private var book: Book? { itemID == nil ? nil : matchingBooks.first }
    init(book: Book, userID: UUID) {
        let id = book.id
        self.itemID = id; self.userID = userID; self.discovery = nil
        fallbackTitle = book.title; fallbackAuthor = book.author
        _matchingBooks = Query(filter: #Predicate<Book> { $0.id == id })
    }
    init(discovery: ReviewCatalogEntry, userID: UUID) {
        self.itemID = nil; self.userID = userID; self.discovery = discovery
        fallbackTitle = discovery.title; fallbackAuthor = discovery.author
        let unusedID = UUID()
        _matchingBooks = Query(filter: #Predicate<Book> { $0.id == unusedID })
    }
    private var title: String { book?.title ?? fallbackTitle }
    private var author: String { book?.author ?? fallbackAuthor }
    @State private var journalPublic = false
    @State private var customTrope = ""
    @State private var safetyTarget: ReviewEntry?
    @State private var reportReason = ""
    @State private var reporting = false
    @State private var blocking = false
    @State private var confirmingExport = false
    @State private var exportImage: UIImage?
    @State private var sharingJournal = false
    @State private var catalogID: UUID?
    @State private var page: ReviewPage?
    @State private var entries: [ReviewEntry] = []
    @State private var busy = false
    @State private var message: String?
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var revealed: Set<UUID> = []
    @State private var stars = 0
    @State private var spice: Int? = nil
    @State private var journal: [String: String] = [:]
    @State private var spoilers = false
    @State private var loaded = false
    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    if let book { StoredCoverView(book: book).frame(width: 70, height: 105) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.headline)
                        Text(author).font(.subheadline).foregroundStyle(.secondary)
                        if let page {
                            Label(page.average_stars.map { String(format: "%.1f / 5", $0) } ?? "Not rated", systemImage: "star.fill").foregroundStyle(.orange)
                            Text("\(page.count) community reviews").font(.caption)
                            if let average = page.average_spice {
                                Text("🌶️ \(String(format: "%.1f", average))/5 · \(page.spice_count) spice ratings").font(.caption)
                            }
                        }
                    }
                }
            }
            if itemID != nil && book == nil { Text("This book was removed from your collection. Review editing is unavailable.").font(.footnote).foregroundStyle(.secondary) }
            if busy { ProgressView() }
            if let message { Section { Text(message).foregroundStyle(.secondary); Button("Retry") { Task { await reload() } }.disabled(busy) } }
            if loaded {
                if book != nil { Section("Your review") {
                    Button(page?.mine == nil ? "Write a review" : "Edit your review") { openEditor() }.disabled(busy)
                    if page?.mine != nil {
                        Button("Export my journal") { confirmingExport = true }
                        Button("Delete your review", role: .destructive) { confirmingDelete = true }.disabled(busy)
                    }
                }
                }
                Section("Community reviews") {
                    if entries.isEmpty { Text("No reviews yet. Be the first to write one.").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack { Text(entry.name).font(.headline); Spacer(); if !entry.is_mine { Menu { Button("Report review") { safetyTarget = entry; reportReason = ""; reporting = true }; Button("Block reader", role: .destructive) { safetyTarget = entry; blocking = true } } label: { Image(systemName: "ellipsis.circle") } .buttonStyle(.borderless) } }
                            Text(String(repeating: "★", count: entry.stars) + String(repeating: "☆", count: 5-entry.stars)).foregroundStyle(.orange).accessibilityLabel("\(entry.stars) out of 5 stars")
                            if let rating = entry.spice { Text(rating == 0 ? "No spice" : String(repeating: "🌶️", count: rating)).accessibilityLabel("Spice: \(rating) out of 5") }
                            if !entry.journal_public && !entry.is_mine { Text("Rating only — private journal").font(.caption).foregroundStyle(.secondary) } else if entry.spoilers && !revealed.contains(entry.id) {
                                Button("Show review — contains spoilers") { _ = revealed.insert(entry.id) }.buttonStyle(.borderless)
                            } else {
                                ForEach(journalFields, id: \.0) { field in
                                    if let value = entry.journal[field.0], !value.isEmpty {
                                        Text(field.1).font(.caption).foregroundStyle(.secondary)
                                        Text(value)
                                    }
                                }
                            }
                        }.padding(.vertical, 5)
                    }
                    if entries.count < (page?.count ?? 0) { Button("Load more reviews") { Task { await loadMore() } }.disabled(busy) }
                }
            }
        }
        .navigationTitle("Reviews")
        .confirmationDialog("Block this reader?", isPresented: $blocking, titleVisibility: .visible, presenting: safetyTarget) { entry in
            Button("Block reader", role: .destructive) { Task { await safety(entry, action: "block", reason: "") } }
        }
        .alert("Report review", isPresented: $reporting) {
            TextField("Reason", text: $reportReason)
            Button("Submit") { if let entry = safetyTarget { let reason = reportReason; Task { await safety(entry, action: "report", reason: reason) } }; safetyTarget = nil }.disabled(reportReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { safetyTarget = nil }
        } message: { Text("Reports are sent to Bookcase administrators for review.") }
        .confirmationDialog("Export your journal?", isPresented: $confirmingExport, titleVisibility: .visible) { Button("Share image") { exportJournal() } } message: { Text("The image includes your private journal text. Only share it with people you choose.") }
        .sheet(isPresented: $sharingJournal) { if let exportImage { JournalShare(image: exportImage) } }
        .task { await reload() }
        .refreshable { await reload() }
        .confirmationDialog("Delete your review?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete review", role: .destructive) { Task { await deleteReview() } }
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                Form {
                    Section { VStack(alignment: .leading, spacing: 6) { Text("MY READING JOURNAL").font(.caption.weight(.semibold)).tracking(2); Text(title).font(.system(.title2, design: .serif).weight(.bold)); Text(author).foregroundStyle(.secondary) }.padding(.vertical, 8); Text("Your ratings are shared with signed-in members. Keep your journal private unless you choose to publish it.").font(.footnote); Toggle("Share journal with community", isOn: $journalPublic) }
                    Section("Star rating") { ratingRow(value: stars, symbol: "star", label: "stars") { stars = $0 } }
                    Section("Spice rating (optional)") {
                        HStack { ForEach(1...5, id: \.self) { n in Button { spice = n } label: { Text("🌶️").font(.title2).opacity((spice ?? 0) >= n ? 1 : 0.25) }.buttonStyle(.plain).accessibilityLabel("\(n) out of 5 spice").accessibilityAddTraits(spice == n ? .isSelected : []) } }
                        Button("No spice (0)") { spice = 0 }.foregroundStyle(spice == 0 ? Color.accentColor : Color.primary)
                        Button("Not rated") { spice = nil }.foregroundStyle(spice == nil ? Color.accentColor : Color.primary)
                        Text(spice.map { "Spice: \($0)/5" } ?? "No spice rating selected").font(.caption)
                    }
                    Section("Reading journal") {
                        Picker("Format", selection: field("format")) { ForEach(["", "Physical book", "E-book", "Audiobook"], id: \.self) { Text($0.isEmpty ? "Not specified" : $0).tag($0) } }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Tropes").font(.headline)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 115))]) {
                                ForEach(Array(Set(["Enemies to lovers", "Slow burn", "Found family", "Fake dating", "Second chance", "Forced proximity", "Magic school", "Friends to lovers"] + tokens("tropes"))).sorted(), id: \.self) { trope in
                                    Button { toggleToken(trope, key: "tropes") } label: { Text(trope).font(.caption).padding(7).frame(maxWidth: .infinity).background(tokens("tropes").contains(trope) ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12), in: Capsule()) }.buttonStyle(.plain).accessibilityAddTraits(tokens("tropes").contains(trope) ? .isSelected : [])
                                }
                            }
                            HStack { TextField("Custom trope", text: $customTrope); Button("Add") { let t = customTrope.trimmingCharacters(in: .whitespacesAndNewlines); if !t.isEmpty && !tokens("tropes").contains(t) { toggleToken(t, key: "tropes") }; customTrope = "" }.buttonStyle(.borderless) }
                            Text("Mood").font(.headline)
                            HStack { ForEach(["😊 Happy", "😂 Funny", "😍 Love", "😡 Angry", "😭 Sad"], id: \.self) { mood in Button { toggleToken(mood, key: "mood") } label: { Text(String(mood.prefix(1))).font(.title).padding(4).background(tokens("mood").contains(mood) ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 8)) }.buttonStyle(.plain).accessibilityLabel(mood).accessibilityAddTraits(tokens("mood").contains(mood) ? .isSelected : []) } }
                        }
                        ForEach(Array(journalFields.dropFirst()).filter { !["tropes", "mood"].contains($0.0) }, id: \.0) { entry in
                            if ["summary", "favoriteMoments", "worstMoments", "characters", "feelings"].contains(entry.0) {
                                VStack(alignment: .leading) { Text(entry.1).font(.subheadline); TextEditor(text: field(entry.0)).frame(minHeight: 85).accessibilityLabel(entry.1) }
                            } else { TextField(entry.1, text: field(entry.0)) }
                        }
                        Toggle("Contains spoilers", isOn: $spoilers)
                    }
                    if let message { Text(message).foregroundStyle(.red) }
                    if busy { ProgressView() }
                }
                .navigationTitle("Book review")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false; message = nil }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) { Button("Save review") { Task { await save() } }.disabled(stars == 0 || busy) }
                }
                .interactiveDismissDisabled(busy)
            }
        }
    }
    private func field(_ key: String) -> Binding<String> {
        Binding(get: { journal[key] ?? "" }, set: { journal[key] = String($0.prefix(2000)) })
    }
    private func ratingRow(value: Int, symbol: String, label: String, select: @escaping (Int) -> Void) -> some View {
        HStack { ForEach(1...5, id: \.self) { n in
            Button { select(n) } label: { Image(systemName: value >= n ? "\(symbol).fill" : symbol).font(.title2).foregroundStyle(.orange) }.buttonStyle(.plain).accessibilityLabel("\(n) out of 5 \(label)").accessibilityAddTraits(value == n ? .isSelected : [])
        } }
    }
    @MainActor private func client() async throws -> SupabaseClient {
        let c = SupabaseManager.shared.client
        let session = try await c.auth.session
        guard session.user.id == userID, !session.isExpired else { throw ReviewFailure.accountChanged }
        return c
    }
    @MainActor private func reload() async {
        guard !busy else { return }; busy = true; message = nil
        defer { busy = false }
        do { try await fetchFirst() } catch { message = error.localizedDescription }
    }
    @MainActor private func fetchFirst() async throws {
        let c = try await client()
        let id: UUID
        if let itemID { id = try await c.rpc("bookcase_review_book", params: ReviewItemParams(p_expected_user: userID, p_item_id: itemID)).execute().value }
        else if let discovery { id = discovery.id } else { throw ReviewFailure.accountChanged }
        let result: ReviewPage = try await c.rpc("bookcase_read_reviews", params: ReviewReadParams(p_expected_user: userID, p_book_id: id, p_offset: 0)).execute().value
        _ = try await client(); try Task.checkCancellation()
        catalogID = id; page = result; entries = result.reviews; loaded = true
    }
    @MainActor private func loadMore() async {
        guard !busy, let catalogID else { return }; busy = true; message = nil
        defer { busy = false }
        do {
            let c = try await client()
            let result: ReviewPage = try await c.rpc("bookcase_read_reviews", params: ReviewReadParams(p_expected_user: userID, p_book_id: catalogID, p_offset: entries.count)).execute().value
            _ = try await client(); try Task.checkCancellation()
            let existing = Set(entries.map(\.id)); entries += result.reviews.filter { !existing.contains($0.id) }; page = result
        } catch { message = error.localizedDescription }
    }
    private func openEditor() {
        journalPublic = page?.mine?.journal_public ?? false; stars = page?.mine?.stars ?? 0; spice = page?.mine?.spice; journal = page?.mine?.journal ?? [:]; spoilers = page?.mine?.spoilers ?? false; message = nil
        if page?.mine == nil, let itemID {
            let scope = LibraryScope(userID:userID)
            ReadingTracker.shared.load(scope)
            let logs = ReadingTracker.shared.logs(scope).filter{$0.item == itemID && $0.journey == ReadingTracker.shared.journey(itemID,scope)}
            if let start = logs.last?.date { journal["startDate"] = start.formatted(date:.abbreviated,time:.omitted) }
            if let end = logs.filter(\.finished).last?.date { journal["endDate"] = end.formatted(date:.abbreviated,time:.omitted) }
        }
        editing = true
    }
    @MainActor private func save() async {
        guard !busy, stars > 0, book != nil, let itemID else { return }; busy = true; message = nil
        defer { busy = false }
        do {
            let c = try await client()
            let _: UUID = try await c.rpc("bookcase_save_review_v2", params: ReviewSaveParams(p_expected_user: userID, p_item_id: itemID, p_stars: stars, p_spice: spice, p_journal: journal, p_spoilers: spoilers, p_journal_public: journalPublic)).execute().value
            editing = false
            try await fetchFirst()
        } catch { message = error.localizedDescription }
    }
    @MainActor private func deleteReview() async {
        guard !busy, book != nil, let itemID else { return }; busy = true; message = nil
        defer { busy = false }
        do {
            let c = try await client()
            let _: Bool = try await c.rpc("bookcase_delete_review", params: ReviewItemParams(p_expected_user: userID, p_item_id: itemID)).execute().value
            try await fetchFirst()
        } catch { message = error.localizedDescription }
    }
    private func tokens(_ key: String) -> [String] { (journal[key] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
    private func toggleToken(_ token: String, key: String) { var values = tokens(key); if values.contains(token) { values.removeAll { $0 == token } } else { values.append(token.replacingOccurrences(of: ",", with: " ")) }; journal[key] = String(values.joined(separator: ", ").prefix(2000)) }
    @MainActor private func safety(_ entry: ReviewEntry, action: String, reason: String) async {
        do { let c = try await client(); let _: Bool = try await c.rpc("bookcase_review_safety", params: SafetyParams(p_expected_user: userID, p_review_id: entry.id, p_action: action, p_reason: String(reason.prefix(500)))).execute().value; safetyTarget = nil; await reload(); if action == "report" { message = "Report submitted." } } catch { message = error.localizedDescription }
    }
    @MainActor private func exportJournal() {
        guard let entry = page?.mine else { return }
        let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 14) {
            Text("MY READING JOURNAL").font(.caption.weight(.semibold)).tracking(3)
            Text(title).font(.system(size: 34, design: .serif).weight(.bold))
            Text(author).font(.title3)
            Text(String(repeating: "★", count: entry.stars)).foregroundStyle(.orange).font(.title)
            if let spice = entry.spice { Text(spice == 0 ? "No spice" : String(repeating: "🌶️", count: spice)) }
            if entry.spoilers { Text("Contains spoilers").font(.caption) }
            ForEach(journalFields, id: \.0) { f in if let v = entry.journal[f.0], !v.isEmpty { Divider(); Text(f.1.uppercased()).font(.caption.weight(.semibold)); Text(v).fixedSize(horizontal: false, vertical: true) } }
        }.padding(32).frame(width: 540, alignment: .leading).foregroundStyle(Color(red: 0.22, green: 0.16, blue: 0.12)).background(Color(red: 0.98, green: 0.95, blue: 0.88)).environment(\.colorScheme, .light))
        renderer.scale = 2
        if let image = renderer.uiImage { exportImage = image; sharingJournal = true }
    }
    private enum ReviewFailure: LocalizedError { case accountChanged; var errorDescription: String? { "Your account session changed. Sign in again." } }
}

private struct SafetyParams: Encodable, Sendable { let p_expected_user: UUID; let p_review_id: UUID; let p_action: String; let p_reason: String }
private struct JournalShare: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [image], applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
