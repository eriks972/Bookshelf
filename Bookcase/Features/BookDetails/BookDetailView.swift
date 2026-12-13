import SwiftUI
import Foundation
import SwiftData

struct BookDetailView: View {
    private let bookID: UUID
    @Query private var matches: [Book]
    init(book: Book) {
        let id = book.id
        bookID = id
        _matches = Query(filter: #Predicate<Book> { $0.id == id })
    }
    var body: some View {
        if let book = matches.first {
            BookDetailContent(book: book, bookID: bookID)
        } else {
            ContentUnavailableView("Book removed", systemImage: "book.closed", description: Text("This collection item is no longer on this device."))
                .navigationTitle("Book Details")
        }
    }
}

private struct BookDetailContent: View {
    @Environment(\.libraryScope) private var libraryScope
    let book: Book
    let bookID: UUID
    @State private var rating: LibraryRating?
    @State private var editing = false
    @State private var loadingCover = false
    @State private var coverMessage: String?
    @AppStorage("covers.revision") private var revision = 0
    var body: some View {
        Form {
            Section("Cover") {
                StoredCoverView(book: book).frame(height: 220).frame(maxWidth: .infinity)
                if let isbn = book.isbn, !isbn.isEmpty {
                    Button(loadingCover ? "Downloading…" : "Download cover by ISBN") {
                        Task { await downloadCover(isbn) }
                    }.disabled(loadingCover)
                }
                if hasCover {
                    Button("Remove saved cover", role: .destructive) { CoverStore.remove(bookID, scope: libraryScope) }.disabled(loadingCover)
                }
                if let coverMessage { Text(coverMessage).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Book information") {
                LabeledContent("Title", value: book.title)
                LabeledContent("Author", value: book.author.isEmpty ? "Unknown" : book.author)
                if let isbn = book.isbn { LabeledContent("ISBN", value: isbn) }
            }
            Section("Reviews") {
                if let userID = libraryScope.userID {
                    NavigationLink { BookReviewsView(book: book, userID: userID) } label: { Label("Reviews & ratings", systemImage: "star.bubble") }
                    if let rating { ReviewRatingBadge(stars: rating.average_stars, spice: rating.average_spice) }
                } else {
                    Text("Sign in to write or read community reviews.").foregroundStyle(.secondary)
                }
            }
            Section("Organization") {
                LabeledContent("Status", value: book.status.title)
                LabeledContent("Shelf", value: book.shelf?.name ?? "Unassigned")
                LabeledContent("Added", value: book.dateAdded.formatted(date: .abbreviated, time: .omitted))
            }
        }
        .navigationTitle("Book Details")
        .task { await refreshRating() }.onAppear { Task { await refreshRating() } }.refreshable { await refreshRating() }
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true }.disabled(loadingCover) } }
        .sheet(isPresented: $editing) { NavigationStack { AddBookView(book: book) } }
    }
    @MainActor private func refreshRating() async { guard let user = libraryScope.userID else { rating = nil; return }; let values = try? await ReviewCommunity.ratings(user: user, ids: [bookID]); rating = values?[bookID] }
    private var hasCover: Bool {
        let _ = revision
        return FileManager.default.fileExists(atPath: CoverStore.file(bookID, scope: libraryScope).path)
    }
    @MainActor private func downloadCover(_ isbn: String) async {
        guard !loadingCover else { return }
        loadingCover = true; coverMessage = nil
        defer { loadingCover = false }
        guard let url = URL(string: "https://covers.openlibrary.org/b/isbn/\(isbn)-M.jpg?default=false") else { return }
        do { try await CoverStore.download(url, for: bookID, scope: libraryScope); coverMessage = "Cover saved for offline use." }
        catch { coverMessage = "Cover unavailable. Try again when connected to the internet." }
    }
}
