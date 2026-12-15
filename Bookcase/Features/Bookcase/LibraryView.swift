import SwiftUI
import SwiftData
import UIKit
import ImageIO
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(\.libraryScope) private var libraryScope
    @Environment(\.modelContext) private var context
    @ObservedObject private var collectionMutations = CollectionMutationStore.shared
    @ObservedObject private var readingTracker = ReadingTracker.shared
    @AppStorage("library.showReadingProgress") private var showReadingProgress = false
    @Query(sort: \Book.dateAdded, order: .reverse) private var allBooks: [Book]
    private var books: [Book] { let hidden=collectionMutations.hiddenIDs(libraryScope.userID); return allBooks.filter{!hidden.contains($0.id)} }
    @Query(sort: \Shelf.name) private var shelves: [Shelf]
    @AppStorage("library.layout") private var layoutRaw = "Shelf"
    private var layout: LibraryLayout { LibraryLayout(rawValue: layoutRaw) ?? .shelves }
    private var layoutBinding: Binding<LibraryLayout> {
        Binding(get: { layout }, set: { layoutRaw = $0.rawValue; if $0 != .shelves { editingShelf = false } })
    }
    @AppStorage("library.flatBookIDs") private var flatBookIDs = ""
    private var flatIDs: Set<UUID> { Set(flatBookIDs.split(separator: ",").compactMap { UUID(uuidString: String($0)) }) }
    private func setFlat(_ book: Book, _ flat: Bool) {
        var ids = flatIDs
        if flat { ids.insert(book.id) } else { ids.remove(book.id) }
        flatBookIDs = ids.map(\.uuidString).sorted().joined(separator: ",")
    }
    @AppStorage("library.theme") private var theme: LibraryTheme = .walnut
    @AppStorage("library.customOrder") private var customOrder = ""
    @AppStorage("library.shelfThemes") private var shelfThemes = "{}"
    @AppStorage("library.bookSize") private var bookSize = 1.0
    @AppStorage("library.showTitles") private var showTitles = true
    @AppStorage("library.showEmpty") private var showEmpty = true
    @AppStorage("library.sortMode") private var sort: Sort = .recent
    @AppStorage("library.decorations") private var decorationJSON = "[]"
    @AppStorage("library.backgrounds") private var backgroundJSON = "{}"
    @AppStorage("library.furnitureStyle") private var frameStyle: ShelfFrame = .framed
    @AppStorage("library.furnitureHeight") private var shelfHeight = 210.0
    @AppStorage("library.furnitureThickness") private var shelfThickness = 14.0
    @AppStorage("library.warmLighting") private var warmLighting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("library.exportName") private var exportName = "My Bookcase"
    @State private var showingCommunity = false
    @State private var ratings: [UUID: LibraryRating] = [:]
    @State private var minStars = 0
    @State private var minSpice = -1
    @State private var editingShelf = false
    @State private var showingGallery = false
    @State private var showingExport = false
    @State private var exportShelf = "all"
    @State private var includeExportName = true
    @State private var shareFile: ShelfShareFile?
    @State private var showingAppearance = false
    @State private var showingAdd = false
    @State private var showingShelves = false
    @State private var search = ""
    @State private var status: ReadingStatus?
    @State private var shelfID: UUID?
    @State private var errorMessage: String?
    private enum Sort: String, CaseIterable { case recent = "Recently added", title = "Title", author = "Author", custom = "Custom" }
    private var orderedShelves: [Shelf] { shelves.sorted { $0.sortOrder == $1.sortOrder ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.sortOrder < $1.sortOrder } }
    private var unfiltered: Bool { search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && status == nil && shelfID == nil && minStars == 0 && minSpice == -1 }
    private var canArrange: Bool { editingShelf && sort == .custom && unfiltered && layout == .shelves }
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
            (minStars == 0 || (ratings[book.id]?.average_stars ?? -1) >= Double(minStars)) && (minSpice == -1 || (ratings[book.id]?.average_spice ?? -1) >= Double(minSpice)) && (status == nil || book.status == status) && (shelfID == nil || book.shelf?.id == shelfID) &&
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
            if let user = libraryScope.userID, let count = collectionMutations.pending[user]?.count, count > 0 {
                Label("\(count) collection change(s) pending. See Sync.", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal).padding(.top, 6)
            }
            Picker("Library layout", selection: layoutBinding) {
                ForEach(LibraryLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
            if layout == .list { listContent } else { visualContent }
        }
        .overlay {
            if books.isEmpty && !((showEmpty || canArrange || hasVisibleDecorations) && (!orderedShelves.isEmpty || hasVisibleDecorations || canArrange) && (layout == .shelves)) {
                ContentUnavailableView("Your bookcase is empty", systemImage: "books.vertical", description: Text("Add your first book using the plus button."))
            } else if visibleBooks.isEmpty && !((showEmpty || canArrange || hasVisibleDecorations) && unfiltered && (!orderedShelves.isEmpty || hasVisibleDecorations || canArrange) && (layout == .shelves)) {
                ContentUnavailableView("No matching books", systemImage: "magnifyingglass", description: Text("Change your search or filters."))
            }
        }
        .navigationTitle("Bookcase")
        .task(id: books.map(\.id)) { await refreshRatings() }
        .refreshable { await refreshRatings() }
        .onAppear { readingTracker.load(libraryScope); Task { await refreshRatings() } }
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
                    Button { showingGallery = true } label: { Label("Full-screen bookcase", systemImage: "arrow.up.left.and.arrow.down.right") }
                    Button { showingExport = true } label: { Label("Export bookcase", systemImage: "square.and.arrow.up") }
                    Divider()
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
                    if libraryScope.userID != nil {
                        Button { showingCommunity = true } label: { Label("Community discovery", systemImage: "star.bubble") }
                        Picker("Minimum stars", selection: $minStars) { Text("Any").tag(0); ForEach(1...5,id: \.self) { Text("\($0) stars").tag($0) } }
                        Picker("Minimum spice", selection: $minSpice) { Text("Any").tag(-1); ForEach(0...5,id: \.self) { Text("\($0) 🌶️").tag($0) } }
                        Button("Refresh community ratings") { Task { await refreshRatings() } }
                    }
                    Button("Reset filters") { status = nil; shelfID = nil; search = ""; minStars = 0; minSpice = -1 }
                } label: { Label("Sort, filter and appearance", systemImage: "line.3.horizontal.decrease.circle") }
            }
            ToolbarItem(placement: .primaryAction) { Button { showingAdd = true } label: { Label("Add book", systemImage: "plus") } }
        }
        .fullScreenCover(isPresented: $showingGallery) { gallery }
        .sheet(isPresented: $showingExport, onDismiss: { if let pendingShare { shareFile = pendingShare; self.pendingShare = nil } }) { NavigationStack { exportSettings } }
        .sheet(item: $shareFile) { item in ShelfActivityView(url: item.url) }
        .sheet(isPresented: $showingCommunity, onDismiss: { Task { await refreshRatings() } }) { if let user = libraryScope.userID { NavigationStack { ReviewDiscoveryView(userID: user).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingCommunity = false } } } } } }
        .sheet(isPresented: $showingAppearance) { NavigationStack { appearance } }
        .sheet(isPresented: $showingAdd) { NavigationStack { AddBookView() } }
        .sheet(isPresented: $showingShelves, onDismiss: { if !shelves.contains(where: { $0.id == shelfID }) { shelfID = nil }; prunePersonalization() }) { NavigationStack { ShelfManagerView() } }
        .alert("Library error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
    @MainActor private func refreshRatings() async { guard let user = libraryScope.userID else { ratings = [:]; return }; do { ratings = try await ReviewCommunity.ratings(user: user, ids: books.map(\.id)) } catch { if !Task.isCancelled { ratings = [:] } } }
    private var listContent: some View {
        List {
            Section {
                ForEach(visibleBooks) { book in
                    NavigationLink { BookDetailView(book: book) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.title).font(.headline)
                            if !book.author.isEmpty { Text(book.author).foregroundStyle(.secondary) }
                            if let rating = ratings[book.id] { ReviewRatingBadge(stars: rating.average_stars, spice: rating.average_spice) }
                            Text([book.status.title, book.shelf?.name].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            if showReadingProgress, let progress=readingTracker.progress(item:book.id,scope:libraryScope,isbn:book.isbn) { ProgressView(value:progress) { Text(progress.formatted(.percent.precision(.fractionLength(0)))).font(.caption2) }.accessibilityLabel("Reading progress") }
                        }
                    }
                }.onDelete(perform: delete)
            } header: { Text("\(visibleBooks.count) of \(books.count) books") }
        }
    }
    private var visualContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("\(visibleBooks.count) of \(books.count) books").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button { showingGallery = true } label: { Label("View", systemImage: "arrow.up.left.and.arrow.down.right") }.font(.caption)
                        .accessibilityLabel("Full-screen bookcase")
                    Button { showingExport = true } label: { Label("Share", systemImage: "square.and.arrow.up") }.font(.caption)
                        .accessibilityLabel("Export bookcase as PNG")
                }
                if layout == .covers {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 105 * CGFloat(bookSize)), spacing: 14)], spacing: 20) {
                        ForEach(visibleBooks) { book in tile(book, using: theme) }
                    }
                } else {
                    if canArrange {
                        Button("Done arranging") { editingShelf = false }.font(.subheadline.weight(.semibold))
                        Text("Drag books or decorations to arrange. Finish arranging to change book orientation. Extra items occupy labeled overflow bays.").font(.caption).foregroundStyle(.secondary)
                    } else if unfiltered {
                        Button { sort = .custom; editingShelf = true } label: { Label("Arrange shelf", systemImage: "arrow.up.arrow.down") }.font(.subheadline)
                        Text("Touch and hold a spine to lay it flat or stand it upright.").font(.caption).foregroundStyle(.secondary)
                    } else if sort == .custom {
                        Text("Clear search and filters to arrange books.").font(.caption).foregroundStyle(.secondary)
                    }
                    furniture {
                        let grouped = Dictionary(grouping: visibleBooks, by: { $0.shelf?.id })
                        let occupied = Set(books.compactMap { $0.shelf?.id })
                        ForEach(orderedShelves) { shelf in
                            let matches = grouped[shelf.id] ?? []
                            if !matches.isEmpty || (unfiltered && !decorationsFor(shelf.id).isEmpty) || ((showEmpty || canArrange) && unfiltered && !occupied.contains(shelf.id)) { shelfRow(shelf.name, shelfID: shelf.id, books: matches) }
                        }
                        let unassigned = grouped[nil] ?? []
                        if !unassigned.isEmpty || canArrange || (unfiltered && !decorationsFor(nil).isEmpty) { shelfRow("Unassigned", shelfID: nil, books: unassigned) }
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: customOrder)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: decorationJSON)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: books.map { $0.shelf?.id })
            .frame(maxWidth: .infinity, alignment: .leading)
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
                Toggle("Show cover captions", isOn: $showTitles)
                Toggle("Show reading progress", isOn: $showReadingProgress)
                Text("Progress indicators appear in your interactive bookcase, not in shared PNG exports.").font(.caption).foregroundStyle(.secondary)
                Text("Physical shelves do not scroll sideways. Extra items appear on additional labeled bays without changing your saved shelves.").font(.caption).foregroundStyle(.secondary)
                Toggle("Show empty shelves", isOn: $showEmpty)
                Picker("Furniture style", selection: $frameStyle) { ForEach(ShelfFrame.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                LabeledContent("Shelf height", value: "\(Int(shelfHeight)) pt")
                Slider(value: $shelfHeight, in: 160...300, step: 10).accessibilityLabel("Shelf height")
                LabeledContent("Plank thickness", value: "\(Int(shelfThickness)) pt")
                Slider(value: $shelfThickness, in: 8...26, step: 2).accessibilityLabel("Plank thickness")
                Toggle("Warm shelf lighting", isOn: $warmLighting)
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
            Section("Shelf backgrounds and decorations") {
                ForEach(orderedShelves) { shelf in decorationSettings(shelf.name, shelfID: shelf.id) }
                decorationSettings("Unassigned", shelfID: nil)
            }
        }.navigationTitle("Appearance").toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingAppearance = false } } }
    }
    private var decorationItems: [ShelfDecoration] {
        (try? JSONDecoder().decode([ShelfDecoration].self, from: Data(decorationJSON.utf8))) ?? []
    }
    private func key(_ id: UUID?) -> String { id?.uuidString ?? "unassigned" }
    private func decorationsFor(_ id: UUID?) -> [ShelfDecoration] { decorationItems.filter { $0.shelfKey == key(id) } }
    private var hasVisibleDecorations: Bool {
        unfiltered && (!decorationsFor(nil).isEmpty || orderedShelves.contains { !decorationsFor($0.id).isEmpty })
    }
    private func saveDecorations(_ items: [ShelfDecoration]) {
        if let data = try? JSONEncoder().encode(items), let value = String(data: data, encoding: .utf8) { decorationJSON = value }
    }
    private func prunePersonalization() {
        let keys = Set(shelves.map { $0.id.uuidString } + ["unassigned"])
        saveDecorations(decorationItems.filter { keys.contains($0.shelfKey) })
        if let data = try? JSONEncoder().encode(backgroundMap.filter { keys.contains($0.key) }), let text = String(data: data, encoding: .utf8) { backgroundJSON = text }
    }
    private func addDecoration(_ kind: DecorationKind, to id: UUID?) {
        var items = decorationItems
        items.append(ShelfDecoration(kind: kind, shelfKey: key(id), beforeBook: nil))
        saveDecorations(items)
    }
    private var backgroundMap: [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(backgroundJSON.utf8))) ?? [:]
    }
    private func backgroundBinding(_ id: UUID?) -> Binding<ShelfBackground> {
        Binding(get: { ShelfBackground(rawValue: backgroundMap[key(id)] ?? "") ?? .theme }, set: { value in
            var map = backgroundMap
            map[key(id)] = value == .theme ? nil : value.rawValue
            if let data = try? JSONEncoder().encode(map), let text = String(data: data, encoding: .utf8) { backgroundJSON = text }
        })
    }
    private func decorationSettings(_ name: String, shelfID: UUID?) -> some View {
        DisclosureGroup(name) {
            Picker("Background", selection: backgroundBinding(shelfID)) {
                ForEach(ShelfBackground.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Menu {
                ForEach(DecorationKind.allCases, id: \.self) { kind in
                    Button { addDecoration(kind, to: shelfID) } label: { Label(kind.rawValue, systemImage: kind.symbol) }
                }
            } label: { Label("Add decoration", systemImage: "plus.circle") }
            ForEach(decorationsFor(shelfID)) { decoration in
                HStack {
                    Label(decoration.kind.rawValue, systemImage: decoration.kind.symbol)
                    Spacer()
                    Menu {
                        Button("Place at shelf end") { placeDecoration(decoration.id, to: shelfID, before: nil) }
                        Menu("Move to shelf") {
                            ForEach(orderedShelves) { destination in
                                Button(destination.name) { placeDecoration(decoration.id, to: destination.id, before: nil) }
                            }
                            Button("Unassigned") { placeDecoration(decoration.id, to: nil, before: nil) }
                        }
                        Button("Place at start") {
                            let firstBook = presentationBooks.first(where: { $0.shelf?.id == shelfID })?.id
                            let firstDecoration = decorationsFor(shelfID).first { $0.beforeBook == firstBook && $0.id != decoration.id }
                            placeDecoration(decoration.id, to: shelfID, before: firstBook, beforeDecoration: firstDecoration?.id)
                        }
                        Button("Remove decoration", role: .destructive) { saveDecorations(decorationItems.filter { $0.id != decoration.id }) }
                    } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("Manage \(decoration.kind.rawValue)")
                }
            }
        }
    }
    private func placeDecoration(_ id: UUID, to destination: UUID?, before bookID: UUID?, beforeDecoration: UUID? = nil) {
        var items = decorationItems
        guard let index = items.firstIndex(where: { $0.id == id }), id != beforeDecoration else { return }
        var item = items.remove(at: index)
        item.shelfKey = key(destination)
        item.beforeBook = bookID
        if let beforeDecoration, let target = items.firstIndex(where: { $0.id == beforeDecoration }) { item.beforeBook = items[target].beforeBook; items.insert(item, at: target) }
        else { items.append(item) }
        saveDecorations(items)
    }
    private func receiveDrop(_ providers: [NSItemProvider], to destination: UUID?, before target: UUID?, beforeDecoration: UUID? = nil) -> Bool {
        guard canArrange, let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return false }
        provider.loadObject(ofClass: NSString.self) { object, error in
            let payload = (object as? NSString).map { $0 as String }
            DispatchQueue.main.async {
                guard error == nil, let payload else {
                    errorMessage = "Unable to read the dragged item. Please try again."
                    return
                }
                if !drop([payload], to: destination, before: target, beforeDecoration: beforeDecoration) {
                    errorMessage = "The item could not be moved. Drop it on a different item or the shelf's drop area."
                }
            }
        }
        return true
    }
    private func drop(_ items: [String], to destination: UUID?, before target: UUID?, beforeDecoration: UUID? = nil) -> Bool {
        guard canArrange, let first = items.first, destination == nil || shelves.contains(where: { $0.id == destination }) else { return false }
        if first.hasPrefix("decoration:"), let id = UUID(uuidString: String(first.dropFirst("decoration:".count))), decorationItems.contains(where: { $0.id == id }) {
            guard id != beforeDecoration else { return false }
            placeDecoration(id, to: destination, before: target, beforeDecoration: beforeDecoration)
            return true
        }
        return move(items, to: destination, before: target)
    }
    private var frameInset: CGFloat { frameStyle == .none ? 0 : (frameStyle == .classic ? 16 : 10) }
    private var trimHeight: CGFloat { frameStyle == .classic ? 20 : 12 }
    private func woodSurface(_ material: LibraryTheme, vertical: Bool = false) -> some View {
        material.wood.overlay { if material.hasGrain { ShelfGrain(vertical: vertical) } }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
    private var furnitureTrim: some View {
        woodSurface(theme)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.18)).frame(height: 2) }
            .overlay(alignment: .bottom) { Rectangle().fill(.black.opacity(0.45)).frame(height: frameStyle == .classic ? 5 : 2) }
            .overlay(alignment: .center) {
                if frameStyle == .classic { Rectangle().strokeBorder(theme.ledge, lineWidth: 1).padding(4) }
            }
            .frame(height: trimHeight)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
    private func furniture<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            if frameStyle != .none { furnitureTrim }
            VStack(spacing: 0) { content() }
                .padding(.horizontal, frameInset)
                .background { woodSurface(theme) }
                .overlay(alignment: .leading) {
                    if frameInset > 0 { woodSurface(theme, vertical: true).frame(width: frameInset).overlay { LinearGradient(colors: [.white.opacity(0.18), .clear, .black.opacity(0.4)], startPoint: .leading, endPoint: .trailing) }.allowsHitTesting(false).accessibilityHidden(true) }
                }
                .overlay(alignment: .trailing) {
                    if frameInset > 0 { woodSurface(theme, vertical: true).frame(width: frameInset).overlay { LinearGradient(colors: [.black.opacity(0.4), .clear, .white.opacity(0.15)], startPoint: .leading, endPoint: .trailing) }.allowsHitTesting(false).accessibilityHidden(true) }
                }
            if frameStyle != .none { furnitureTrim }
        }
        .frame(maxWidth: .infinity)
        .background { woodSurface(theme) }
        .clipShape(Rectangle())
    }
    private func shelfBackdrop(_ activeTheme: LibraryTheme, shelfID: UUID?) -> some View {
        // The common furniture surface supplies uninterrupted grain. Only overrides add a panel.
        let override = backgroundBinding(shelfID).wrappedValue.color
        return Color.clear
            .overlay { if activeTheme != theme { woodSurface(activeTheme) } }
            .overlay { if let override { override } }
            .overlay { LinearGradient(colors: [.black.opacity(0.32), .clear, .black.opacity(0.12)], startPoint: .top, endPoint: .bottom) }
            .overlay { if warmLighting { LinearGradient(colors: [Color(red: 1, green: 0.76, blue: 0.40).opacity(0.35), .clear], startPoint: .top, endPoint: .bottom) } }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
    // The same fixed logical shelf width is used on every device and in exports.
    // Overflow bays are visual partitions, not new saved Shelf records.
    private func physicalBays(_ books: [Book], decorations: [ShelfDecoration]) -> [[PhysicalColumn]] {
        let flats = flatIDs
        let size = min(1.25, max(0.8, bookSize))
        var pieces: [PhysicalPiece] = []
        let bookIDs = Set(books.map(\.id))
        let anchored = Dictionary(grouping: decorations.filter { $0.beforeBook.map { bookIDs.contains($0) } ?? false }, by: { $0.beforeBook })
        for book in books {
            pieces += (anchored[book.id] ?? []).map { .decoration($0) }
            pieces.append(.book(book))
        }
        pieces += decorations.filter { !($0.beforeBook.map { bookIDs.contains($0) } ?? false) }.map { .decoration($0) }
        var columns: [PhysicalColumn] = []
        var stack: [Book] = []
        func flush() {
            if !stack.isEmpty { columns.append(.stack(stack, size: size)); stack = [] }
        }
        for piece in pieces {
            switch piece {
            case .book(let book):
                if flats.contains(book.id) {
                    stack.append(book)
                    if stack.count == 5 { flush() }
                } else { flush(); columns.append(.upright(book, size: size)) }
            case .decoration(let item):
                flush(); columns.append(.decoration(item))
            }
        }
        flush()
        let groups = PhysicalPacking.partition(columns.map { .init(width: $0.width, count: $0.count) })
        return groups.map { range in Array(columns[range]) }
    }
    private var logicalShelfHeight: Double { max(shelfHeight, 160 * min(1.25, max(0.8, bookSize)) + 8) }
    private func shelfRow(_ name: String, shelfID: UUID?, books: [Book]) -> some View {
        physicalShelf(name, shelfID: shelfID, books: books,
                      decorations: unfiltered ? decorationsFor(shelfID) : [], interactive: true)
    }
    private func physicalShelf(_ name: String, shelfID: UUID?, books: [Book], decorations: [ShelfDecoration], interactive: Bool) -> some View {
        let active = shelfTheme(shelfID)
        let bays = physicalBays(books, decorations: decorations)
        return VStack(spacing: 0) {
            ForEach(bays.indices, id: \.self) { index in
                let bay = bays[index]
                let itemCount = bay.reduce(0) { $0 + $1.count }
                let usedWidth = bay.reduce(0.0) { $0 + $1.width }
                let percent = min(100, Int(ceil(usedWidth / PhysicalPacking.width * 100)))
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(index == 0 ? name : "\(name) · Overflow \(index)")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 4)
                        if interactive && canArrange {
                            Text("\(itemCount)/20 · \(percent)%")
                                .font(.caption.monospacedDigit())
                        }
                    }.foregroundStyle(active.labelColor).padding(.horizontal, 12).padding(.top, 10)
                    if interactive && canArrange && index == 0 {
                        Label("Drop to append", systemImage: "arrow.down.to.line")
                            .font(.caption.weight(.medium)).foregroundStyle(active.labelColor)
                            .frame(maxWidth: .infinity, minHeight: 44).background(.black.opacity(0.15))
                            .contentShape(Rectangle())
                            .onDrop(of: [UTType.plainText], isTargeted: nil) { receiveDrop($0, to: shelfID, before: nil) }
                    }
                    GeometryReader { proxy in
                        let scale = max(0, proxy.size.width / CGFloat(PhysicalPacking.width))
                        HStack(alignment: .bottom, spacing: 0) {
                            ForEach(bay.indices, id: \.self) { i in
                                physicalColumn(bay[i], scale: scale, shelfID: shelfID, interactive: interactive)
                            }
                            Spacer(minLength: 0)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                    .aspectRatio(CGFloat(PhysicalPacking.width / logicalShelfHeight), contentMode: .fit)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                }.background { shelfBackdrop(active, shelfID: shelfID) }
                ledge(active)
            }
        }
    }
    @ViewBuilder private func physicalColumn(_ column: PhysicalColumn, scale: CGFloat, shelfID: UUID?, interactive: Bool) -> some View {
        switch column {
        case .upright(let book, let size):
            physicalBook(book, width: CGFloat(PhysicalMetrics.thickness(book.id) * size) * scale,
                         height: CGFloat(PhysicalMetrics.height(book.id) * size) * scale, flat: false,
                         shelfID: shelfID, interactive: interactive)
        case .stack(let books, let size):
            VStack(spacing: 0) {
                ForEach(Array(books.reversed())) { book in
                    physicalBook(book, width: CGFloat(PhysicalMetrics.flatWidth(book.id) * size) * scale,
                                 height: CGFloat(PhysicalMetrics.thickness(book.id) * size) * scale, flat: true,
                                 shelfID: shelfID, interactive: interactive)
                }
            }.frame(width: CGFloat(column.width) * scale)
        case .decoration(let item):
            let artwork = DecorationTile(kind: item.kind, height: 92 * scale)
                .frame(width: CGFloat(column.width) * scale)
            if interactive && canArrange {
                artwork.contentShape(Rectangle())
                    .onDrag { NSItemProvider(object: ("decoration:" + item.id.uuidString) as NSString) }
                    .onDrop(of: [UTType.plainText], isTargeted: nil) { receiveDrop($0, to: shelfID, before: item.beforeBook, beforeDecoration: item.id) }
            } else { artwork }
        }
    }
    private func physicalSpine(_ book: Book, width: CGFloat, height: CGFloat, flat: Bool, includeProgress: Bool = false) -> some View {
        let progress = includeProgress && showReadingProgress ? readingTracker.progress(item:book.id,scope:libraryScope,isbn:book.isbn) : nil
        let hue = Double(PhysicalMetrics.seed(book.id) % 360) / 360
        let textWidth = max(1, (flat ? width : height) - 10)
        let textHeight = max(1, (flat ? height : width) - 3)
        return ZStack {
            Rectangle().fill(Color(hue: hue, saturation: 0.48, brightness: 0.57))
            LinearGradient(colors: [.black.opacity(0.32), .clear, .white.opacity(0.15), .black.opacity(0.24)],
                           startPoint: flat ? .top : .leading, endPoint: flat ? .bottom : .trailing)
            Rectangle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            Text(book.title).font(.system(size: min(12, max(6, textHeight * 0.57)), weight: .semibold, design: .serif))
                .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
                .frame(width: textWidth, height: textHeight)
                .rotationEffect(.degrees(flat ? 0 : -90))
        }.frame(width: width, height: height).clipped()
            .overlay(alignment:.bottom) {
                if let progress {
                    ZStack(alignment:.leading) {
                        Rectangle().fill(.black.opacity(0.65))
                        Rectangle().fill(Color.mint).frame(width:width*CGFloat(progress))
                    }.frame(width:width,height:max(1,min(4,height*0.12))).accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(book.title + ", " + book.author + (flat ? ", flat" : ", upright"))
            .accessibilityValue(progress.map{$0.formatted(.percent.precision(.fractionLength(0))) + " read"} ?? "")
    }
    @ViewBuilder private func physicalBook(_ book: Book, width: CGFloat, height: CGFloat, flat: Bool, shelfID: UUID?, interactive: Bool) -> some View {
        if interactive {
            let link = NavigationLink { BookDetailView(book: book) } label: {
                physicalSpine(book, width: width, height: height, flat: flat, includeProgress:true)
            }.buttonStyle(.plain)
            if canArrange {
                link.onDrag { NSItemProvider(object: book.id.uuidString as NSString) }
                    .onDrop(of: [UTType.plainText], isTargeted: nil) { receiveDrop($0, to: shelfID, before: book.id) }
            } else {
                link.contextMenu {
                    Button(flat ? "Stand upright" : "Lay flat") { setFlat(book, !flat) }
                }.accessibilityAction(named: Text(flat ? "Stand upright" : "Lay flat")) { setFlat(book, !flat) }
            }
        } else { physicalSpine(book, width: width, height: height, flat: flat) }
    }
    private func ledge(_ activeTheme: LibraryTheme) -> some View {
        VStack(spacing: 0) {
            TrapezoidLedge().fill(activeTheme.wood).frame(height: 4)
            Rectangle().fill(LinearGradient(colors: [activeTheme.wood, activeTheme.ledge, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                .overlay { if activeTheme.hasGrain { ShelfGrain().opacity(0.65) } }
                .frame(height: max(4, CGFloat(shelfThickness) - 4))
            if frameStyle == .none {
                HStack { bracket; Spacer(); bracket }.padding(.horizontal, 28)
            }
        }.shadow(color: .black.opacity(0.35), radius: 3, y: 3).accessibilityHidden(true)
    }
    private var bracket: some View {
        Image(systemName: "triangle.fill").font(.system(size: 13)).rotationEffect(.degrees(180)).foregroundStyle(Color(white: 0.18))
    }
    private func move(_ items: [String], to destination: UUID?, before target: UUID?) -> Bool {
        guard canArrange, let first = items.first, let id = UUID(uuidString: first), id != target,
              let book = books.first(where: { $0.id == id }) else { return false }
        if let target, !books.contains(where: { $0.id == target && $0.shelf?.id == destination }) { return false }
        let shelf = shelves.first { $0.id == destination }
        if destination != nil && shelf == nil { return false }
        // Preserve the order entry for books hidden by a pending deletion.
        let ranks=Dictionary(orderIDs.enumerated().map{($0.element,$0.offset)},uniquingKeysWith:min)
        let snapshot = allBooks.sorted { a,b in
            let x=ranks[a.id] ?? Int.max, y=ranks[b.id] ?? Int.max
            if x != y { return x < y }; if a.dateAdded != b.dateAdded { return a.dateAdded < b.dateAdded }; return a.id.uuidString < b.id.uuidString
        }
        let last = snapshot.last(where: { $0.id != id && $0.shelf?.id == destination })?.id
        let ordered = LibraryOrdering.moving(id, in: snapshot.map(\.id), before: target, after: last)
        book.shelf = shelf
        do { try context.save(); customOrder = ordered.map(\.uuidString).joined(separator: ","); return true }
        catch { context.rollback(); errorMessage = error.localizedDescription; return false }
    }
    private func tile(_ book: Book, using activeTheme: LibraryTheme) -> some View {
        NavigationLink { BookDetailView(book: book) } label: {
            VStack(spacing: 5) {
                StoredCoverView(book: book, trimMargins: true)
                    .frame(width: 100 * CGFloat(bookSize), height: 145 * CGFloat(bookSize), alignment: .bottom)
                    .clipped().clipShape(RoundedRectangle(cornerRadius: 3))
                    .shadow(color: .black.opacity(0.22), radius: 2, x: 2, y: 2)
                if let rating = ratings[book.id] { ReviewRatingBadge(stars: rating.average_stars, spice: rating.average_spice) }
                if showReadingProgress, let progress=readingTracker.progress(item:book.id,scope:libraryScope,isbn:book.isbn) { ProgressView(value:progress) { Text(progress.formatted(.percent.precision(.fractionLength(0)))).font(.caption2) }.accessibilityLabel("Reading progress") }
                if showTitles {
                    Text(book.title).font(.system(size: 11, weight: .medium)).lineLimit(2)
                        .multilineTextAlignment(.center).foregroundStyle(.primary)
                        .frame(maxWidth: .infinity).frame(height: 32, alignment: .top)
                }
            }.frame(maxWidth: .infinity)
        }.buttonStyle(.plain)
            .accessibilityLabel([book.title, book.author, book.status.title].filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityHint("Opens book details")
    }

    // Read-only snapshot: deliberately separate from the interactive drop targets.
    private var presentationBooks: [Book] {
        switch sort {
        case .recent: return books
        case .custom: return customBooks
        case .title: return books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: return books.sorted { $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        }
    }
    private func presentationGroups(selection: String) -> [ShelfPresentationGroup] {
        let grouped = Dictionary(grouping: presentationBooks, by: { $0.shelf?.id })
        var result = orderedShelves.compactMap { shelf -> ShelfPresentationGroup? in
            let items = grouped[shelf.id] ?? []
            let stickers = decorationsFor(shelf.id)
            guard selection == shelf.id.uuidString || (selection == "all" && (showEmpty || !items.isEmpty || !stickers.isEmpty)) else { return nil }
            return ShelfPresentationGroup(id: shelf.id.uuidString, name: shelf.name, shelfID: shelf.id, books: items, stickers: stickers)
        }
        let items = grouped[nil] ?? []
        let stickers = decorationsFor(nil)
        if selection == "unassigned" || (selection == "all" && (!items.isEmpty || !stickers.isEmpty)) {
            result.append(ShelfPresentationGroup(id: "unassigned", name: "Unassigned", shelfID: nil, books: items, stickers: stickers))
        }
        return result
    }
    private func presentationShelf(_ group: ShelfPresentationGroup, width: CGFloat) -> some View {
        physicalShelf(group.name, shelfID: group.shelfID, books: group.books,
                      decorations: group.stickers, interactive: false).frame(width: width)
    }
    private var cleanExportName: String {
        let name = exportName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "My Bookcase" : String(name.prefix(100))
    }
    private var gallery: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !presentationGroups(selection: "all").isEmpty {
                            furniture {
                                ForEach(presentationGroups(selection: "all")) { group in
                                    presentationShelf(group, width: max(100, geometry.size.width - 32 - frameInset * 2))
                                }
                            }
                        }
                        if presentationGroups(selection: "all").isEmpty { ContentUnavailableView("Empty bookcase", systemImage: "books.vertical") }
                    }.padding(16)
                }
            }.navigationTitle(cleanExportName).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingGallery = false } } }
        }
    }
    private var exportSettings: some View {
        Form {
            Section("Image content") {
                Picker("Export", selection: $exportShelf) {
                    Text("Entire bookcase").tag("all")
                    ForEach(orderedShelves) { shelf in Text(shelf.name).tag(shelf.id.uuidString) }
                    Text("Unassigned").tag("unassigned")
                }
                Toggle("Include bookcase name", isOn: $includeExportName)
                if includeExportName { TextField("Bookcase name", text: $exportName) }
                Text("Exports all books in the selected shelves, ignoring search and filters. All physical bays, including labeled overflow, are included.").font(.caption).foregroundStyle(.secondary)
            }
            Button { exportPNG() } label: { Label("Create PNG and share", systemImage: "square.and.arrow.up") }
                .disabled(presentationGroups(selection: exportShelf).isEmpty)
        }.navigationTitle("Export bookcase")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showingExport = false } } }
            .alert("Export error", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) { Button("OK", role: .cancel) {} } message: { Text(exportError ?? "") }
    }
    @State private var exportError: String?
    @MainActor private func exportPNG() {
        let groups = presentationGroups(selection: exportShelf)
        guard !groups.isEmpty else { return }
        let width: CGFloat = 600
        // Conservative preflight before creating a bitmap. Large collections can export shelf-by-shelf.
        let estimated = groups.reduce(150.0) { sum, group in
            let bays = physicalBays(group.books, decorations: group.stickers).count
            return sum + Double(bays) * (logicalShelfHeight * Double(width - frameInset * 2 - 24) / PhysicalPacking.width + shelfThickness + 85)
        }
        guard estimated <= 10000 else { exportError = "This bookcase is too tall for a single image. Export individual shelves instead."; return }
        let content = VStack(alignment: .leading, spacing: 22) {
            if includeExportName { Text(cleanExportName).font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true) }
            furniture {
                ForEach(groups) { group in presentationShelf(group, width: width - frameInset * 2) }
            }
        }.padding(24).frame(width: width + 48, alignment: .leading)
            .background(Color(uiColor: .systemBackground)).environment(\.colorScheme, .light).environment(\.libraryScope, libraryScope).defaultAppStorage(libraryScope.defaults)
        let renderer = ImageRenderer(content: content)
        renderer.scale = estimated > 5000 ? 1 : 2
        renderer.isOpaque = true
        guard let image = renderer.uiImage, let data = image.pngData() else { exportError = "Could not render the bookcase image."; return }
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Bookcase-" + UUID().uuidString + ".png")
            try data.write(to: url, options: .atomic)
            pendingShare = ShelfShareFile(url: url)
            showingExport = false
        } catch { exportError = error.localizedDescription }
    }
    @State private var pendingShare: ShelfShareFile?
    private func delete(_ offsets: IndexSet) {
        let snapshot = visibleBooks
        if let user = libraryScope.userID {
            do {
                try CollectionMutationStore.shared.enqueueDeletes(offsets.map { snapshot[$0] }, user: user)
                let scope=libraryScope; let container=context.container
                Task { _ = try? await CloudBookReader.download(scope:scope,container:container) { !Task.isCancelled && SupabaseManager.shared.client.auth.currentSession?.user.id == user } }
            }
            catch { errorMessage = error.localizedDescription }
            return
        }
        let ids = offsets.map { snapshot[$0].id }
        offsets.map { snapshot[$0] }.forEach { context.delete($0) }
        do { try context.save(); ids.forEach { CoverStore.remove($0, scope: libraryScope) } } catch { context.rollback(); errorMessage = error.localizedDescription }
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

// BEGIN PHYSICAL PACKING CORE
private enum PhysicalPacking {
    static let width = 300.0
    static let limit = 20
    struct Metric { let width: Double; let count: Int }
    static func partition(_ items: [Metric]) -> [Range<Int>] {
        if items.isEmpty { return [0..<0] }
        var result: [Range<Int>] = []
        var start = 0, count = 0
        var used = 0.0
        for (i, item) in items.enumerated() {
            if i > start && (used + item.width > width || count + item.count > limit) {
                result.append(start..<i); start = i; used = 0; count = 0
            }
            used += item.width; count += item.count
        }
        result.append(start..<items.count)
        return result
    }
}
private enum PhysicalMetrics {
    static func seed(_ id: UUID) -> Int {
        id.uuidString.utf8.reduce(0) { ($0 * 31 + Int($1)) % 65521 }
    }
    static func thickness(_ id: UUID) -> Double { Double(12 + seed(id) % 12) }
    static func height(_ id: UUID) -> Double { Double(112 + (seed(id) / 13) % 43) }
    static func flatWidth(_ id: UUID) -> Double { Double(78 + (seed(id) / 7) % 21) }
}
// END PHYSICAL PACKING CORE
private enum PhysicalPiece { case book(Book), decoration(ShelfDecoration) }
private enum PhysicalColumn {
    case upright(Book, size: Double)
    case stack([Book], size: Double)
    case decoration(ShelfDecoration)
    var width: Double {
        switch self {
        case .upright(let book, let size): return PhysicalMetrics.thickness(book.id) * size
        case .stack(let books, let size): return (books.map { PhysicalMetrics.flatWidth($0.id) }.max() ?? 0) * size
        case .decoration: return 48
        }
    }
    var count: Int {
        switch self { case .stack(let books, _): return books.count; default: return 1 }
    }
}
private enum LibraryLayout: String, CaseIterable { case list = "List", covers = "Covers", shelves = "Shelf" }
private enum LibraryTheme: String, CaseIterable {
    case oak = "Warm oak", walnut = "Dark walnut", modern = "Modern", cherry = "Cherry", maple = "Light maple", espresso = "Espresso", black = "Black painted", rustic = "Rustic wood", pine = "Natural pine"
    var hasGrain: Bool { self != .modern && self != .black }
    var labelColor: Color { switch self { case .modern, .maple, .pine: .black; default: .white } }
    var wood: Color { switch self {
        case .walnut: Color(red: 0.38, green: 0.25, blue: 0.17)
        case .oak: Color(red: 0.59, green: 0.38, blue: 0.20)
        case .modern: Color(red: 0.91, green: 0.89, blue: 0.85)
        case .maple: Color(red: 0.85, green: 0.72, blue: 0.54)
        case .pine: Color(red: 0.83, green: 0.65, blue: 0.39)
        case .cherry: Color(red: 0.55, green: 0.27, blue: 0.19)
        case .espresso: Color(red: 0.23, green: 0.16, blue: 0.13)
        case .black: Color(white: 0.20)
        case .rustic: Color(red: 0.43, green: 0.35, blue: 0.28)
    } }
    var back: Color { switch self { case .oak: Color(red: 0.72, green: 0.53, blue: 0.34).opacity(0.25); case .walnut: Color.brown.opacity(0.35); case .modern: Color.gray.opacity(0.14); default: ledge.opacity(0.22) } }
    var ledge: Color { switch self {
        case .oak: Color(red: 0.60, green: 0.36, blue: 0.18)
        case .walnut: Color(red: 0.28, green: 0.15, blue: 0.09)
        case .modern: Color.gray
        case .cherry: Color(red: 0.58, green: 0.25, blue: 0.20)
        case .maple: Color(red: 0.77, green: 0.61, blue: 0.40)
        case .espresso: Color(red: 0.19, green: 0.13, blue: 0.12)
        case .black: Color(white: 0.12)
        case .rustic: Color(red: 0.33, green: 0.25, blue: 0.19)
        case .pine: Color(red: 0.66, green: 0.47, blue: 0.24)
    } }
    var spine: Color { switch self {
        case .oak: Color(red: 0.30, green: 0.38, blue: 0.26)
        case .walnut: Color(red: 0.44, green: 0.19, blue: 0.23)
        case .modern: Color.indigo
        case .cherry: Color(red: 0.32, green: 0.35, blue: 0.48)
        case .maple: Color(red: 0.30, green: 0.39, blue: 0.35)
        case .espresso: Color(red: 0.40, green: 0.28, blue: 0.48)
        case .black: Color(red: 0.30, green: 0.34, blue: 0.45)
        case .rustic: Color(red: 0.38, green: 0.28, blue: 0.18)
        case .pine: Color(red: 0.28, green: 0.40, blue: 0.32)
    } }
}
private enum ShelfFrame: String, CaseIterable { case none = "Floating", framed = "Enclosed", classic = "Classic" }
private enum ShelfBackground: String, CaseIterable {
    case theme = "Use theme", cream = "Cream", sage = "Sage", rose = "Dusty rose", blue = "Slate blue", charcoal = "Charcoal"
    var color: Color? { switch self {
        case .theme: nil
        case .cream: Color(red: 0.95, green: 0.86, blue: 0.70).opacity(0.42)
        case .sage: Color(red: 0.43, green: 0.59, blue: 0.44).opacity(0.30)
        case .rose: Color(red: 0.75, green: 0.45, blue: 0.51).opacity(0.27)
        case .blue: Color(red: 0.33, green: 0.46, blue: 0.66).opacity(0.30)
        case .charcoal: Color.gray.opacity(0.35)
    } }
}
private enum DecorationKind: String, CaseIterable, Codable {
    case plant = "Potted plant", succulent = "Succulent", candle = "Candle", bookend = "Bookend", vase = "Vase", star = "Star ornament"
    var symbol: String { switch self { case .plant: "leaf.fill"; case .succulent: "leaf"; case .candle: "flame.fill"; case .bookend: "books.vertical"; case .vase: "drop.fill"; case .star: "star.fill" } }
}
private struct ShelfDecoration: Identifiable, Codable {
    var id = UUID()
    var kind: DecorationKind
    var shelfKey: String
    var beforeBook: UUID?
}
private struct DecorationTile: View {
    let kind: DecorationKind
    let height: CGFloat
    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            artwork.frame(height: height * 0.63).padding(.horizontal, 8)
        }.frame(height: height).accessibilityLabel(kind.rawValue)
    }
    private var artwork: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            ZStack(alignment: .bottom) {
                switch kind {
                case .plant, .succulent:
                    ForEach(0..<5) { i in
                        Ellipse().fill(i.isMultiple(of: 2) ? Color(red: 0.29, green: 0.49, blue: 0.30) : Color(red: 0.46, green: 0.63, blue: 0.36))
                            .frame(width: w * 0.24, height: h * (kind == .plant ? 0.59 : 0.38))
                            .rotationEffect(.degrees(Double(i - 2) * 25), anchor: .bottom)
                            .offset(y: -h * 0.30)
                    }
                    RoundedRectangle(cornerRadius: 5).fill(Color(red: 0.68, green: 0.34, blue: 0.22)).frame(width: w * 0.59, height: h * 0.34)
                case .candle:
                    RoundedRectangle(cornerRadius: 5).fill(Color(red: 0.94, green: 0.83, blue: 0.60)).frame(width: w * 0.55, height: h * 0.57)
                    Image(systemName: "flame.fill").resizable().scaledToFit().foregroundStyle(.orange).frame(width: w * 0.22, height: h * 0.28).offset(y: -h * 0.59)
                case .bookend:
                    RoundedRectangle(cornerRadius: 3).fill(Color(red: 0.48, green: 0.35, blue: 0.22)).frame(width: w * 0.83, height: h * 0.12)
                    RoundedRectangle(cornerRadius: 4).fill(Color(red: 0.48, green: 0.35, blue: 0.22)).frame(width: w * 0.25, height: h * 0.85).offset(x: w * 0.26)
                case .vase:
                    Capsule().fill(Color(red: 0.39, green: 0.60, blue: 0.66)).frame(width: w * 0.59, height: h * 0.67)
                    RoundedRectangle(cornerRadius: 3).fill(Color(red: 0.39, green: 0.60, blue: 0.66)).frame(width: w * 0.24, height: h * 0.28).offset(y: -h * 0.56)
                case .star:
                    Image(systemName: "star.fill").resizable().scaledToFit().foregroundStyle(Color(red: 0.79, green: 0.59, blue: 0.24)).frame(width: w * 0.8, height: h * 0.77)
                }
            }.frame(width: w, height: h, alignment: .bottom)
        }
    }
}

// Durable local covers, separate from the unchanged SwiftData schema.
enum CoverStore {
    static func file(_ id: UUID, scope: LibraryScope) -> URL {
        scope.coversDirectory.appendingPathComponent(id.uuidString + ".jpg")
    }
    @MainActor static func remove(_ id: UUID, scope: LibraryScope) { try? FileManager.default.removeItem(at: file(id, scope: scope)); notify(scope) }
    @MainActor static func removeRequested(_ id:UUID,scope:LibraryScope) throws {
        try CoverSyncStore.markRemoval(id,scope)
        let url=file(id,scope:scope)
        if FileManager.default.fileExists(atPath:url.path) { try FileManager.default.removeItem(at:url) }
        notify(scope)
    }
    @MainActor static func notify(_ scope: LibraryScope) {
        let defaults = scope.defaults
        let next=defaults.integer(forKey: "covers.revision") + 1
        defaults.set(next, forKey: "covers.revision")
        CoverImageChanges.shared.didChangeImage(scope:scope,revision:next)
    }
    @MainActor static func download(_ url: URL, for id: UUID, scope: LibraryScope) async throws {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20))
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), data.count <= 8_000_000,
              let image = UIImage(data: data), image.size.width > 1, image.size.height > 1,
              let jpeg = image.jpegData(compressionQuality: 0.85) else { throw URLError(.cannotDecodeContentData) }
        try Task.checkCancellation()
        let destination = file(id, scope: scope)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: destination, options: .atomic)
        CoverSyncStore.clearRemoval(id,scope)
        notify(scope)
    }
}
struct StoredCoverView: View {
    @Environment(\.libraryScope) private var libraryScope
    @AppStorage("covers.revision") private var revision = 0
    @ObservedObject private var coverChanges=CoverImageChanges.shared
    let book: Book
    var trimMargins = false
    var body: some View {
        let currentRevision=coverChanges.imageRevisions[libraryScope.key] ?? revision
        if let image = trimMargins ? CoverPreviewCache.image(id: book.id, revision: currentRevision, scope: libraryScope) : UIImage(contentsOfFile: CoverStore.file(book.id, scope: libraryScope).path) {
            Image(uiImage: image)
                .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .accessibilityHidden(true)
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

// Conservative display-only removal of broad, nearly white borders on both
// opposing edges. The original JPEG stays untouched; no stretching or fill crop.
private enum CoverMargins {
    static let cache: NSCache<NSString, UIImage> = {
        let value = NSCache<NSString, UIImage>()
        value.countLimit = 80
        value.totalCostLimit = 32 * 1024 * 1024
        return value
    }()
    static func trim(_ image: UIImage, key: String) -> UIImage {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        guard image.imageOrientation == .up, let source = image.cgImage else { return image }
        let w = 96, h = 128
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard rendered else { return image }
        func white(_ x: Int, _ y: Int) -> Bool {
            let i = (y * w + x) * 4
            return pixels[i] >= 244 && pixels[i+1] >= 244 && pixels[i+2] >= 244
        }
        func column(_ x: Int) -> Bool { (0..<h).filter { white(x, $0) }.count >= h * 98 / 100 }
        func row(_ y: Int) -> Bool { (0..<w).filter { white($0, y) }.count >= w * 98 / 100 }
        var l = 0, r = 0, t = 0, b = 0
        while l < w / 4 && column(l) { l += 1 }
        while r < w / 4 && column(w - 1 - r) { r += 1 }
        while t < h / 4 && row(t) { t += 1 }
        while b < h / 4 && row(h - 1 - b) { b += 1 }
        guard l >= 3, r >= 3, t >= 4, b >= 4,
              l < w / 4, r < w / 4, t < h / 4, b < h / 4 else { return image }
        // Leave a small safety margin around the artwork.
        let horizontal = min(l, r) - 1
        let vertical = min(t, b) - 1
        l = horizontal; r = horizontal; t = vertical; b = vertical
        let sw = CGFloat(source.width), sh = CGFloat(source.height)
        let rect = CGRect(x: CGFloat(l) * sw / CGFloat(w), y: CGFloat(t) * sh / CGFloat(h),
            width: CGFloat(w-l-r) * sw / CGFloat(w), height: CGFloat(h-t-b) * sh / CGFloat(h)).integral
        guard let cropped = source.cropping(to: rect) else { return image }
        let result = UIImage(cgImage: cropped, scale: image.scale, orientation: .up)
        cache.setObject(result, forKey: key as NSString, cost: cropped.bytesPerRow * cropped.height)
        return result
    }
}


private struct ShelfPresentationGroup: Identifiable {
    let id: String
    let name: String
    let shelfID: UUID?
    let books: [Book]
    let stickers: [ShelfDecoration]
}
private struct ShelfShareFile: Identifiable {
    let url: URL
    var id: URL { url }
}
private struct ShelfActivityView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
private struct TrapezoidLedge: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: 5, y: 0)); p.addLine(to: CGPoint(x: rect.width - 5, y: 0))
            p.addLine(to: CGPoint(x: rect.width, y: rect.height)); p.addLine(to: CGPoint(x: 0, y: rect.height)); p.closeSubpath()
        }
    }
}
private struct ShelfGrain: View {
    var vertical = false
    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let length = vertical ? size.height : size.width
            let breadth = vertical ? size.width : size.height
            let lines = min(1800, max(3, Int(breadth / 2.6)))
            func point(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
                vertical ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across)
            }
            for i in 0..<lines {
                let seed = Double(i)
                let y = CGFloat(i) * breadth / CGFloat(lines)
                var path = Path()
                path.move(to: point(0, y))
                for j in 1...24 {
                    let x = length * CGFloat(j) / 24
                    let wave = sin(Double(j) * 0.37 + seed * 0.21) * 2.2 + sin(Double(j) * 0.96 + seed * 0.79) * 0.65
                    path.addLine(to: point(x, y + CGFloat(wave)))
                }
                context.stroke(path, with: .color(i.isMultiple(of: 4) ? .white.opacity(0.10) : .black.opacity(0.19)), lineWidth: i.isMultiple(of: 7) ? 1.2 : 0.55)
            }
            if !vertical {
                for i in 1..<max(1, Int(breadth / 46)) {
                    let y = CGFloat(i) * 46
                    var seam = Path(); seam.move(to: point(0, y)); seam.addLine(to: point(length, y))
                    context.stroke(seam, with: .color(.black.opacity(0.20)), lineWidth: 1)
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
private enum CoverPreviewCache {
    static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>(); cache.countLimit = 100; cache.totalCostLimit = 48 * 1024 * 1024; return cache
    }()
    static func image(id: UUID, revision: Int, scope: LibraryScope) -> UIImage? {
        let key = "\(scope.key)-\(id.uuidString)-\(revision)"
        if let hit = cache.object(forKey: key as NSString) { return hit }
        guard let source = CGImageSourceCreateWithURL(CoverStore.file(id, scope: scope) as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, ([kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 640, kCGImageSourceShouldCacheImmediately: true] as [CFString: Any]) as CFDictionary) else { return nil }
        let image = CoverMargins.trim(UIImage(cgImage: thumbnail), key: key)
        cache.setObject(image, forKey: key as NSString, cost: thumbnail.bytesPerRow * thumbnail.height)
        return image
    }
}
