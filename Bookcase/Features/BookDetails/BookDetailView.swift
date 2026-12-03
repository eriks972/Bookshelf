import SwiftUI
import Foundation
import SwiftData

struct BookDetailView: View {
    let book: Book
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
                    Button("Remove saved cover", role: .destructive) { CoverStore.remove(book.id) }.disabled(loadingCover)
                }
                if let coverMessage { Text(coverMessage).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Book information") {
                LabeledContent("Title", value: book.title)
                LabeledContent("Author", value: book.author.isEmpty ? "Unknown" : book.author)
                if let isbn = book.isbn { LabeledContent("ISBN", value: isbn) }
            }
            Section("Organization") {
                LabeledContent("Status", value: book.status.title)
                LabeledContent("Shelf", value: book.shelf?.name ?? "Unassigned")
                LabeledContent("Added", value: book.dateAdded.formatted(date: .abbreviated, time: .omitted))
            }
        }
        .navigationTitle("Book Details")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true }.disabled(loadingCover) } }
        .sheet(isPresented: $editing) { NavigationStack { AddBookView(book: book) } }
    }
    private var hasCover: Bool {
        let _ = revision
        return FileManager.default.fileExists(atPath: CoverStore.file(book.id).path)
    }
    @MainActor private func downloadCover(_ isbn: String) async {
        guard !loadingCover else { return }
        loadingCover = true; coverMessage = nil
        defer { loadingCover = false }
        guard let url = URL(string: "https://covers.openlibrary.org/b/isbn/\(isbn)-M.jpg?default=false") else { return }
        do { try await CoverStore.download(url, for: book.id); coverMessage = "Cover saved for offline use." }
        catch { coverMessage = "Cover unavailable. Try again when connected to the internet." }
    }
}
