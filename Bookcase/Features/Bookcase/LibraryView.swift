import SwiftUI
import SwiftData

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    @State private var showingAdd = false
    @State private var search = ""
    @State private var errorMessage: String?

    private var visibleBooks: [Book] {
        guard !search.isEmpty else { return books }
        return books.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.author.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            ForEach(visibleBooks) { book in
                NavigationLink { BookDetailView(book: book) } label: {
                    VStack(alignment: .leading) {
                        Text(book.title).font(.headline)
                        if !book.author.isEmpty { Text(book.author).foregroundStyle(.secondary) }
                    }
                }
            }
            .onDelete { offsets in
                let selection = offsets.map { visibleBooks[$0] }
                selection.forEach { context.delete($0) }
                do { try context.save() } catch {
                    context.rollback()
                    errorMessage = error.localizedDescription
                }
            }
        }
        .overlay {
            if books.isEmpty {
                ContentUnavailableView("Your bookcase is empty", systemImage: "books.vertical", description: Text("Add your first book using the plus button."))
            } else if visibleBooks.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle("Bookcase")
        .searchable(text: $search)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button { showingAdd = true } label: { Label("Add book", systemImage: "plus") } } }
        .sheet(isPresented: $showingAdd) { NavigationStack { AddBookView() } }
        .alert("Could not delete book", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
}
