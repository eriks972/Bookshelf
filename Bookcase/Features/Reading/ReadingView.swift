import SwiftUI
import SwiftData

struct ReadingView: View {
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    var body: some View {
        List {
            ForEach(ReadingStatus.allCases) { status in
                Section(status.title) {
                    let matching = books.filter { $0.status == status }
                    if matching.isEmpty { Text("No books").foregroundStyle(.secondary) }
                    ForEach(matching) { book in
                        NavigationLink(book.title) { BookDetailView(book: book) }
                    }
                }
            }
        }.navigationTitle("Reading")
    }
}
