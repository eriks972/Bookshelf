import SwiftUI
import SwiftData

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    @Query(sort: \Shelf.name) private var shelves: [Shelf]
    @State private var showingAdd = false
    @State private var showingShelves = false
    @State private var search = ""
    @State private var status: ReadingStatus?
    @State private var shelfID: UUID?
    @State private var sort: Sort = .recent
    @State private var errorMessage: String?
    private enum Sort: String, CaseIterable { case recent = "Recently added", title = "Title", author = "Author" }
    private var visibleBooks: [Book] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let isbnTerm = term.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        let filtered = books.filter { book in
            (status == nil || book.status == status) && (shelfID == nil || book.shelf?.id == shelfID) &&
            (term.isEmpty || book.title.localizedCaseInsensitiveContains(term) || book.author.localizedCaseInsensitiveContains(term) || (!isbnTerm.isEmpty && (book.isbn ?? "").localizedCaseInsensitiveContains(isbnTerm)))
        }
        switch sort {
        case .recent: return filtered
        case .title: return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: return filtered.sorted { $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        }
    }
    var body: some View {
        List {
            Section {
                ForEach(visibleBooks) { book in
                    NavigationLink { BookDetailView(book: book) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.title).font(.headline)
                            if !book.author.isEmpty { Text(book.author).foregroundStyle(.secondary) }
                            Text([book.status.title, book.shelf?.name].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.onDelete(perform: delete)
            } header: { Text("\(visibleBooks.count) of \(books.count) books") }
        }
        .overlay {
            if books.isEmpty {
                ContentUnavailableView("Your bookcase is empty", systemImage: "books.vertical", description: Text("Add your first book using the plus button."))
            } else if visibleBooks.isEmpty {
                ContentUnavailableView("No matching books", systemImage: "magnifyingglass", description: Text("Change your search or filters."))
            }
        }
        .navigationTitle("Bookcase")
        .searchable(text: $search, prompt: "Title, author or ISBN")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showingShelves = true } label: { Label("Shelves", systemImage: "books.vertical") }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Picker("Status", selection: $status) {
                        Text("All statuses").tag(nil as ReadingStatus?)
                        ForEach(ReadingStatus.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                    Picker("Shelf", selection: $shelfID) {
                        Text("All shelves").tag(nil as UUID?)
                        ForEach(shelves) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button("Reset filters") { status = nil; shelfID = nil; sort = .recent; search = "" }
                } label: { Label("Sort and filter", systemImage: "line.3.horizontal.decrease.circle") }
            }
            ToolbarItem(placement: .primaryAction) { Button { showingAdd = true } label: { Label("Add book", systemImage: "plus") } }
        }
        .sheet(isPresented: $showingAdd) { NavigationStack { AddBookView() } }
        .sheet(isPresented: $showingShelves, onDismiss: { if !shelves.contains(where: { $0.id == shelfID }) { shelfID = nil } }) { NavigationStack { ShelfManagerView() } }
        .alert("Could not delete book", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
    private func delete(_ offsets: IndexSet) {
        let snapshot = visibleBooks
        offsets.map { snapshot[$0] }.forEach { context.delete($0) }
        do { try context.save() } catch { context.rollback(); errorMessage = error.localizedDescription }
    }
}

struct ShelfManagerView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Shelf.name) private var shelves: [Shelf]
    @State private var name = ""
    @State private var editing: Shelf?
    @State private var pendingDelete: Shelf?
    @State private var errorMessage: String?
    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        List {
            Section(editing == nil ? "New shelf" : "Rename shelf") {
                TextField("Shelf name", text: $name)
                Button(editing == nil ? "Create shelf" : "Save name", action: save).disabled(cleanName.isEmpty)
                if editing != nil { Button("Cancel rename") { editing = nil; name = "" } }
            }
            Section("Your shelves") {
                ForEach(shelves) { shelf in
                    HStack {
                        Text(shelf.name)
                        Spacer()
                        Text("\(shelf.books?.count ?? 0)").foregroundStyle(.secondary)
                        Menu {
                            Button { editing = shelf; name = shelf.name } label: {
                                Label("Rename shelf", systemImage: "pencil")
                            }
                            Button(role: .destructive) { pendingDelete = shelf } label: {
                                Label("Delete shelf", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.title3)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Manage \(shelf.name)")
                    }
                    .swipeActions(edge: .leading) { Button("Rename") { editing = shelf; name = shelf.name }.tint(.blue) }
                    .swipeActions(allowsFullSwipe: false) { Button(role: .destructive) { pendingDelete = shelf } label: { Label("Delete", systemImage: "trash") } }
                }
            }
        }
        .navigationTitle("Shelves")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .confirmationDialog("Delete shelf? Books will be kept in your library.", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("Delete shelf", role: .destructive) {
                guard let shelf = pendingDelete else { return }
                if editing?.id == shelf.id { editing = nil; name = "" }
                context.delete(shelf)
                persist()
                pendingDelete = nil
            }
        }
        .alert("Shelf error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
    private func save() {
        guard !shelves.contains(where: { $0.id != editing?.id && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame }) else { errorMessage = "A shelf with this name already exists."; return }
        if let editing { editing.name = cleanName } else { context.insert(Shelf(name: cleanName)) }
        if persist() { editing = nil; name = "" }
    }
    @discardableResult private func persist() -> Bool {
        do { try context.save(); return true } catch { context.rollback(); errorMessage = error.localizedDescription; return false }
    }
}
