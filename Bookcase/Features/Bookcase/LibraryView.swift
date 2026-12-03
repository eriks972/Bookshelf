import SwiftUI
import SwiftData
import UIKit

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    @Query(sort: \Shelf.name) private var shelves: [Shelf]
    @AppStorage("library.layout") private var layout: LibraryLayout = .shelves
    @AppStorage("library.theme") private var theme: LibraryTheme = .oak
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
        VStack(spacing: 0) {
            Picker("Library layout", selection: $layout) {
                ForEach(LibraryLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
            if layout == .list { listContent } else { visualContent }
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
                    Picker("Appearance", selection: $theme) { ForEach(LibraryTheme.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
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
                } label: { Label("Sort, filter and appearance", systemImage: "line.3.horizontal.decrease.circle") }
            }
            ToolbarItem(placement: .primaryAction) { Button { showingAdd = true } label: { Label("Add book", systemImage: "plus") } }
        }
        .sheet(isPresented: $showingAdd) { NavigationStack { AddBookView() } }
        .sheet(isPresented: $showingShelves, onDismiss: { if !shelves.contains(where: { $0.id == shelfID }) { shelfID = nil } }) { NavigationStack { ShelfManagerView() } }
        .alert("Could not delete book", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
    private var listContent: some View {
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
    }
    private var visualContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                Text("\(visibleBooks.count) of \(books.count) books").font(.caption).foregroundStyle(.secondary)
                if layout == .covers {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 14)], spacing: 20) {
                        ForEach(visibleBooks) { book in tile(book) }
                    }
                } else {
                    ForEach(shelves) { shelf in
                        let matches = visibleBooks.filter { $0.shelf?.id == shelf.id }
                        if !matches.isEmpty { shelfRow(shelf.name, books: matches) }
                    }
                    let unassigned = visibleBooks.filter { $0.shelf == nil }
                    if !unassigned.isEmpty { shelfRow("Unassigned", books: unassigned) }
                }
            }.padding()
        }
    }
    private func shelfRow(_ name: String, books: [Book]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.headline)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .bottom, spacing: 10) {
                    ForEach(books) { book in tile(book).frame(width: layout == .spines ? 60 : 105) }
                }.padding(.horizontal, 12).padding(.top, 12)
            }.background(theme.back, in: RoundedRectangle(cornerRadius: 8))
            RoundedRectangle(cornerRadius: 3).fill(LinearGradient(colors: [theme.ledge, theme.ledge.opacity(0.7)], startPoint: .top, endPoint: .bottom)).frame(height: 12).shadow(radius: 3, y: 3)
        }
    }
    private func tile(_ book: Book) -> some View {
        NavigationLink { BookDetailView(book: book) } label: {
            VStack(spacing: 5) {
                if layout == .spines {
                    Text(book.title).font(.caption.bold()).lineLimit(5).multilineTextAlignment(.center)
                        .foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 145)
                        .padding(.horizontal, 3).background(theme.spine, in: RoundedRectangle(cornerRadius: 4))
                } else {
                    StoredCoverView(book: book).frame(height: 145)
                    Text(book.title).font(.caption).lineLimit(2).multilineTextAlignment(.center).foregroundStyle(.primary)
                }
            }.frame(maxWidth: .infinity)
        }.buttonStyle(.plain).accessibilityLabel(book.title + ", " + book.author)
    }
    private func delete(_ offsets: IndexSet) {
        let snapshot = visibleBooks
        let ids = offsets.map { snapshot[$0].id }
        offsets.map { snapshot[$0] }.forEach { context.delete($0) }
        do { try context.save(); ids.forEach { CoverStore.remove($0) } } catch { context.rollback(); errorMessage = error.localizedDescription }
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

private enum LibraryLayout: String, CaseIterable { case list = "List", covers = "Covers", shelves = "Shelves", spines = "Spines" }
private enum LibraryTheme: String, CaseIterable {
    case oak = "Warm oak", walnut = "Dark walnut", modern = "Modern"
    var back: Color { switch self { case .oak: Color(red: 0.72, green: 0.53, blue: 0.34).opacity(0.25); case .walnut: Color.brown.opacity(0.35); case .modern: Color.gray.opacity(0.14) } }
    var ledge: Color { switch self { case .oak: Color(red: 0.60, green: 0.36, blue: 0.18); case .walnut: Color(red: 0.28, green: 0.15, blue: 0.09); case .modern: Color.gray } }
    var spine: Color { switch self { case .oak: Color(red: 0.30, green: 0.38, blue: 0.26); case .walnut: Color(red: 0.44, green: 0.19, blue: 0.23); case .modern: Color.indigo } }
}

// Durable local covers, separate from the unchanged SwiftData schema.
enum CoverStore {
    static func file(_ id: UUID) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("BookcaseCovers", isDirectory: true).appendingPathComponent(id.uuidString + ".jpg")
    }
    static func remove(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)); notify() }
    private static func notify() {
        let defaults = UserDefaults.standard
        defaults.set(defaults.integer(forKey: "covers.revision") + 1, forKey: "covers.revision")
    }
    @MainActor static func download(_ url: URL, for id: UUID) async throws {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20))
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), data.count <= 8_000_000,
              let image = UIImage(data: data), image.size.width > 1, image.size.height > 1,
              let jpeg = image.jpegData(compressionQuality: 0.85) else { throw URLError(.cannotDecodeContentData) }
        try Task.checkCancellation()
        let destination = file(id)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: destination, options: .atomic)
        notify()
    }
}
struct StoredCoverView: View {
    @AppStorage("covers.revision") private var revision = 0
    let book: Book
    var body: some View {
        let _ = revision
        if let image = UIImage(contentsOfFile: CoverStore.file(book.id).path) {
            Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Color.indigo.opacity(0.16))
                VStack(spacing: 8) {
                    Image(systemName: "book.closed").font(.title2)
                    Text(book.title).font(.caption.bold()).lineLimit(3).multilineTextAlignment(.center)
                }.padding(8).foregroundStyle(.primary)
            }.accessibilityHidden(true)
        }
    }
}
