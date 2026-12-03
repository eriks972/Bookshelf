import SwiftUI
import SwiftData
import UIKit

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Book.dateAdded, order: .reverse) private var books: [Book]
    @Query(sort: \Shelf.name) private var shelves: [Shelf]
    @AppStorage("library.layout") private var layout: LibraryLayout = .shelves
    @AppStorage("library.theme") private var theme: LibraryTheme = .oak
    @AppStorage("library.customOrder") private var customOrder = ""
    @AppStorage("library.shelfThemes") private var shelfThemes = "{}"
    @AppStorage("library.bookSize") private var bookSize = 1.0
    @AppStorage("library.showTitles") private var showTitles = true
    @AppStorage("library.wrap") private var wrap = false
    @AppStorage("library.showEmpty") private var showEmpty = true
    @AppStorage("library.sortMode") private var sort: Sort = .recent
    @State private var showingAppearance = false
    @State private var visualWidth: CGFloat = 320
    @State private var showingAdd = false
    @State private var showingShelves = false
    @State private var search = ""
    @State private var status: ReadingStatus?
    @State private var shelfID: UUID?
    @State private var errorMessage: String?
    private enum Sort: String, CaseIterable { case recent = "Recently added", title = "Title", author = "Author", custom = "Custom" }
    private var orderedShelves: [Shelf] { shelves.sorted { $0.sortOrder == $1.sortOrder ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.sortOrder < $1.sortOrder } }
    private var unfiltered: Bool { search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && status == nil && shelfID == nil }
    private var canArrange: Bool { sort == .custom && unfiltered && (layout == .shelves || layout == .spines) }
    private var orderIDs: [UUID] { customOrder.split(separator: ",").compactMap { UUID(uuidString: String($0)) } }
    private var customBooks: [Book] {
        var ranks: [UUID: Int] = [:]
        for (index, id) in orderIDs.enumerated() where ranks[id] == nil { ranks[id] = index }
        return books.sorted { a, b in
            let x = ranks[a.id] ?? Int.max
            let y = ranks[b.id] ?? Int.max
            if x != y { return x < y }
            if a.dateAdded != b.dateAdded { return a.dateAdded < b.dateAdded }
            return a.id.uuidString < b.id.uuidString
        }
    }
    private var visibleBooks: [Book] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let isbnTerm = term.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")
        let filtered = books.filter { book in
            (status == nil || book.status == status) && (shelfID == nil || book.shelf?.id == shelfID) &&
            (term.isEmpty || book.title.localizedCaseInsensitiveContains(term) || book.author.localizedCaseInsensitiveContains(term) || (!isbnTerm.isEmpty && (book.isbn ?? "").localizedCaseInsensitiveContains(isbnTerm)))
        }
        switch sort {
        case .recent: return filtered
        case .custom:
            let matchingIDs = Set(filtered.map(\.id))
            return customBooks.filter { matchingIDs.contains($0.id) }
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
            if books.isEmpty && !(showEmpty && !orderedShelves.isEmpty && (layout == .shelves || layout == .spines)) {
                ContentUnavailableView("Your bookcase is empty", systemImage: "books.vertical", description: Text("Add your first book using the plus button."))
            } else if visibleBooks.isEmpty && !(showEmpty && unfiltered && !orderedShelves.isEmpty && (layout == .shelves || layout == .spines)) {
                ContentUnavailableView("No matching books", systemImage: "magnifyingglass", description: Text("Change your search or filters."))
            }
        }
        .navigationTitle("Bookcase")
        .searchable(text: $search, prompt: "Title, author or ISBN")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showingShelves = true } label: { Label("Shelves", systemImage: "books.vertical") }
            }
            ToolbarItem(placement: .topBarLeading) {
                Button { showingAppearance = true } label: { Label("Appearance", systemImage: "paintpalette") }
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
                    Button("Reset filters") { status = nil; shelfID = nil; search = "" }
                } label: { Label("Sort, filter and appearance", systemImage: "line.3.horizontal.decrease.circle") }
            }
            ToolbarItem(placement: .primaryAction) { Button { showingAdd = true } label: { Label("Add book", systemImage: "plus") } }
        }
        .sheet(isPresented: $showingAppearance) { NavigationStack { appearance } }
        .sheet(isPresented: $showingAdd) { NavigationStack { AddBookView() } }
        .sheet(isPresented: $showingShelves, onDismiss: { if !shelves.contains(where: { $0.id == shelfID }) { shelfID = nil } }) { NavigationStack { ShelfManagerView() } }
        .alert("Library error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 105 * CGFloat(bookSize)), spacing: 14)], spacing: 20) {
                        ForEach(visibleBooks) { book in tile(book, using: theme) }
                    }
                } else {
                    if canArrange {
                        Text("Touch and hold a book, then drop it on another book to insert before it, or on a shelf heading to append.").font(.caption).foregroundStyle(.secondary)
                    } else if unfiltered {
                        Button { sort = .custom } label: { Label("Arrange books", systemImage: "arrow.up.arrow.down") }.font(.subheadline)
                    } else if sort == .custom {
                        Text("Clear search and filters to arrange books.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(orderedShelves) { shelf in
                        let matches = visibleBooks.filter { $0.shelf?.id == shelf.id }
                        if !matches.isEmpty || ((showEmpty || canArrange) && unfiltered && !books.contains(where: { $0.shelf?.id == shelf.id })) { shelfRow(shelf.name, shelfID: shelf.id, books: matches) }
                    }
                    let unassigned = visibleBooks.filter { $0.shelf == nil }
                    if !unassigned.isEmpty || canArrange { shelfRow("Unassigned", shelfID: nil, books: unassigned) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { GeometryReader { proxy in Color.clear.preference(key: LibraryWidthKey.self, value: proxy.size.width) } }
            .onPreferenceChange(LibraryWidthKey.self) { width in if width > 0 { visualWidth = width } }
            .padding()
        }
    }
    private var themeMap: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(shelfThemes.utf8))) ?? [:]
    }
    private func shelfTheme(_ id: UUID?) -> LibraryTheme {
        guard let id, let raw = themeMap[id.uuidString], let value = LibraryTheme(rawValue: raw) else { return theme }
        return value
    }
    private func themeBinding(_ id: UUID) -> Binding<String> {
        Binding(get: { themeMap[id.uuidString] ?? "" }, set: { value in
            var map = themeMap
            map[id.uuidString] = value.isEmpty ? nil : value
            if let data = try? JSONEncoder().encode(map), let text = String(data: data, encoding: .utf8) { shelfThemes = text }
        })
    }
    private var appearance: some View {
        Form {
            Section("Bookcase") {
                Picker("Default theme", selection: $theme) { ForEach(LibraryTheme.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Picker("Book size", selection: $bookSize) { Text("Small").tag(0.8); Text("Medium").tag(1.0); Text("Large").tag(1.25) }
                Toggle("Show title captions", isOn: $showTitles)
                Toggle("Wrap books onto new rows", isOn: $wrap)
                Toggle("Show empty shelves", isOn: $showEmpty)
                Picker("Book order", selection: $sort) { ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            }
            Section("Individual shelf themes") {
                ForEach(orderedShelves) { shelf in
                    Picker(shelf.name, selection: themeBinding(shelf.id)) {
                        Text("Use default").tag("")
                        ForEach(LibraryTheme.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                    }
                }
            }
        }.navigationTitle("Appearance").toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingAppearance = false } } }
    }
    private var tileWidth: CGFloat { (layout == .spines ? 60 : 105) * CGFloat(bookSize) }
    private func shelfRow(_ name: String, shelfID: UUID?, books: [Book]) -> some View {
        let activeTheme = shelfTheme(shelfID)
        return VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6).contentShape(Rectangle())
                .dropDestination(for: String.self) { items, _ in move(items, to: shelfID, before: nil) }
            if books.isEmpty {
                Text(canArrange ? "Drop a book here" : "Empty shelf").font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 90).background(activeTheme.back, in: RoundedRectangle(cornerRadius: 8))
                    .dropDestination(for: String.self) { items, _ in move(items, to: shelfID, before: nil) }
                ledge(activeTheme)
            } else if wrap {
                let count = max(1, Int((visualWidth - 24 + 10) / (tileWidth + 10)))
                ForEach(Array(stride(from: 0, to: books.count, by: count)), id: \.self) { start in
                    VStack(spacing: 4) {
                        HStack(alignment: .bottom, spacing: 10) {
                            ForEach(Array(books[start..<min(start + count, books.count)])) { book in
                                arrangedTile(book, using: activeTheme, shelfID: shelfID).frame(width: tileWidth)
                            }
                        }.padding(.horizontal, 12).padding(.top, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(activeTheme.back, in: RoundedRectangle(cornerRadius: 8))
                        ledge(activeTheme)
                    }
                }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .bottom, spacing: 10) {
                        ForEach(books) { book in arrangedTile(book, using: activeTheme, shelfID: shelfID).frame(width: tileWidth) }
                    }.padding(.horizontal, 12).padding(.top, 12)
                }.background(activeTheme.back, in: RoundedRectangle(cornerRadius: 8))
                ledge(activeTheme)
            }
        }
    }
    private func ledge(_ activeTheme: LibraryTheme) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(LinearGradient(colors: [activeTheme.ledge, activeTheme.ledge.opacity(0.7)], startPoint: .top, endPoint: .bottom)).frame(height: 12).shadow(radius: 3, y: 3)
    }
    @ViewBuilder private func arrangedTile(_ book: Book, using activeTheme: LibraryTheme, shelfID: UUID?) -> some View {
        if canArrange {
            tile(book, using: activeTheme)
                .draggable(book.id.uuidString)
                .dropDestination(for: String.self) { items, _ in move(items, to: shelfID, before: book.id) }
        } else { tile(book, using: activeTheme) }
    }
    private func move(_ items: [String], to destination: UUID?, before target: UUID?) -> Bool {
        guard canArrange, let first = items.first, let id = UUID(uuidString: first), id != target,
              let book = books.first(where: { $0.id == id }) else { return false }
        let shelf = shelves.first { $0.id == destination }
        if destination != nil && shelf == nil { return false }
        let snapshot = customBooks
        let last = snapshot.last(where: { $0.id != id && $0.shelf?.id == destination })?.id
        let ordered = LibraryOrdering.moving(id, in: snapshot.map(\.id), before: target, after: last)
        book.shelf = shelf
        do { try context.save(); customOrder = ordered.map(\.uuidString).joined(separator: ","); return true }
        catch { context.rollback(); errorMessage = error.localizedDescription; return false }
    }
    private func tile(_ book: Book, using activeTheme: LibraryTheme) -> some View {
        NavigationLink { BookDetailView(book: book) } label: {
            VStack(spacing: 5) {
                if layout == .spines {
                    Text(book.title).font(.caption.bold()).lineLimit(5).multilineTextAlignment(.center)
                        .foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 145 * CGFloat(bookSize))
                        .padding(.horizontal, 3).background(activeTheme.spine, in: RoundedRectangle(cornerRadius: 4))
                } else {
                    StoredCoverView(book: book).frame(height: 145 * CGFloat(bookSize))
                    if showTitles { Text(book.title).font(.caption).lineLimit(2).multilineTextAlignment(.center).foregroundStyle(.primary) }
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
    private var orderedShelves: [Shelf] { shelves.sorted { $0.sortOrder == $1.sortOrder ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.sortOrder < $1.sortOrder } }
    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        List {
            Section(editing == nil ? "New shelf" : "Rename shelf") {
                TextField("Shelf name", text: $name)
                Button(editing == nil ? "Create shelf" : "Save name", action: save).disabled(cleanName.isEmpty)
                if editing != nil { Button("Cancel rename") { editing = nil; name = "" } }
            }
            Section("Your shelves") {
                ForEach(orderedShelves) { shelf in
                    HStack {
                        Text(shelf.name)
                        Spacer()
                        Text("\(shelf.books?.count ?? 0)").foregroundStyle(.secondary)
                        Menu {
                            Button { editing = shelf; name = shelf.name } label: {
                                Label("Rename shelf", systemImage: "pencil")
                            }
                            Button { shift(shelf, by: -1) } label: { Label("Move up", systemImage: "arrow.up") }.disabled(orderedShelves.first?.id == shelf.id)
                            Button { shift(shelf, by: 1) } label: { Label("Move down", systemImage: "arrow.down") }.disabled(orderedShelves.last?.id == shelf.id)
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
    private func shift(_ shelf: Shelf, by delta: Int) {
        var ordered = orderedShelves
        guard let index = ordered.firstIndex(where: { $0.id == shelf.id }), ordered.indices.contains(index + delta) else { return }
        ordered.swapAt(index, index + delta)
        for (i, item) in ordered.enumerated() { item.sortOrder = i }
        persist()
    }
    private func save() {
        guard !shelves.contains(where: { $0.id != editing?.id && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame }) else { errorMessage = "A shelf with this name already exists."; return }
        if let editing { editing.name = cleanName } else { context.insert(Shelf(name: cleanName, sortOrder: (shelves.map(\.sortOrder).max() ?? -1) + 1)) }
        if persist() { editing = nil; name = "" }
    }
    @discardableResult private func persist() -> Bool {
        do { try context.save(); return true } catch { context.rollback(); errorMessage = error.localizedDescription; return false }
    }
}

// Pure ordering logic; shelf membership is saved separately in SwiftData.
private enum LibraryOrdering {
    static func moving(_ id: UUID, in order: [UUID], before target: UUID?, after last: UUID?) -> [UUID] {
        guard id != target, order.contains(id) else { return order }
        var result = order.filter { $0 != id }
        if let target, let index = result.firstIndex(of: target) { result.insert(id, at: index) }
        else if let last, let index = result.firstIndex(of: last) { result.insert(id, at: index + 1) }
        else { result.append(id) }
        return result
    }
}

private struct LibraryWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 320
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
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
