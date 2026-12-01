import SwiftUI
import SwiftData

struct BookDetailView: View {
    let book: Book
    var body: some View {
        Form {
            LabeledContent("Title", value: book.title)
            LabeledContent("Author", value: book.author.isEmpty ? "Unknown" : book.author)
            LabeledContent("Status", value: book.status.title)
            if let isbn = book.isbn { LabeledContent("ISBN", value: isbn) }
        }.navigationTitle("Book Details")
    }
}
