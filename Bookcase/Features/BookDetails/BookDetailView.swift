import SwiftUI
import SwiftData

struct BookDetailView: View {
    let book: Book
    @State private var editing = false
    var body: some View {
        Form {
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
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true } } }
        .sheet(isPresented: $editing) { NavigationStack { AddBookView(book: book) } }
    }
}
