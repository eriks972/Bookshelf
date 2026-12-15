import SwiftUI
import Foundation
import SwiftData

struct BookDetailView: View {
    private let bookID: UUID
    @Environment(\.libraryScope) private var scope
    @ObservedObject private var mutations=CollectionMutationStore.shared
    @Query private var matches: [Book]
    init(book: Book) {
        let id = book.id
        bookID = id
        _matches = Query(filter: #Predicate<Book> { $0.id == id })
    }
    var body: some View {
        if let book = matches.first, !mutations.hiddenIDs(scope.userID).contains(bookID) {
            BookDetailContent(book: book, bookID: bookID)
        } else {
            ContentUnavailableView("Book unavailable", systemImage: "book.closed", description: Text("This item was removed or has a pending deletion. Check Sync for pending changes."))
                .navigationTitle("Book Details")
        }
    }
}

private struct BookDetailContent: View {
    @Environment(\.libraryScope) private var libraryScope
    @Environment(\.modelContext) private var context
    @Bindable var book: Book
    let bookID: UUID
    @State private var rating: LibraryRating?
    @State private var editing = false
    @State private var showingReadingProgress = false
    @ObservedObject private var readingTracker=ReadingTracker.shared
    @State private var refreshingEdition=false
    @State private var editionMessage:String?
    @State private var loadingCover = false
    @State private var coverMessage: String?
    @AppStorage("covers.revision") private var revision = 0
    @ObservedObject private var coverChanges=CoverImageChanges.shared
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
                    Button("Remove saved cover", role: .destructive) {
                        do { try CoverStore.removeRequested(bookID,scope:libraryScope); coverMessage="Cover removed locally. Cloud sync will follow."; scheduleCoverSync() }
                        catch { coverMessage=error.localizedDescription }
                    }.disabled(loadingCover)
                }
                if let coverMessage { Text(coverMessage).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Book information") {
                LabeledContent("Title", value: book.title)
                LabeledContent("Author", value: book.author.isEmpty ? "Unknown" : book.author)
                if let isbn = book.isbn { LabeledContent("ISBN", value: isbn) }
            }
            editionSection
            Section("Reading activity") {
                Button {
                    print("[Bookcase] Opening reading progress for \(bookID)")
                    showingReadingProgress = true
                } label: {
                    HStack {
                        Text("Reading progress & sessions")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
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
        .onAppear { readingTracker.load(libraryScope) }
        .task { await refreshRating() }.onAppear { Task { await refreshRating() } }.refreshable { await refreshRating() }
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true }.disabled(loadingCover) } }
        .sheet(isPresented: $editing) { NavigationStack { AddBookView(book: book) } }
        .sheet(isPresented: $showingReadingProgress) {
            NavigationStack {
                ReadingBookView(book: book)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingReadingProgress = false }
                        }
                    }
                    .onAppear { print("[Bookcase] Reading progress appeared") }
            }
        }
    }
    private var editionSection:some View {
        Section("Edition information") {
            let totals=readingTracker.totals(bookID,libraryScope,isbn:book.isbn)
            let metadata=readingTracker.edition(bookID,libraryScope,isbn:book.isbn)
            LabeledContent("Total pages",value:totals.pages>0 ? String(totals.pages):"Not set")
            LabeledContent("Total chapters",value:totals.chapters>0 ? String(totals.chapters):"Not set")
            if let publisher=metadata?.publisher{LabeledContent("Publisher",value:publisher)}
            if let date=metadata?.publication_date{LabeledContent("Publication date",value:date)}
            if let format=metadata?.physical_format{LabeledContent("Format",value:format)}
            if let id=metadata?.open_library_edition_id{LabeledContent("Open Library edition",value:id)}
            if let source=metadata?.metadata_source{LabeledContent("Metadata source",value:source)}
            if let toc=metadata?.table_of_contents,!toc.isEmpty {
                DisclosureGroup("Table of contents"){
                    ForEach(Array(toc.enumerated()),id:\.offset){_,entry in
                        Text([entry.label,entry.title].compactMap{$0}.joined(separator:" · ")).font(.caption)
                    }
                }
            }
            Button(refreshingEdition ? "Refreshing…":"Refresh book metadata"){Task{await refreshEdition()}}
                .disabled(refreshingEdition || EditionISBN.canonical(book.isbn)==nil)
            if EditionISBN.canonical(book.isbn)==nil{Text("Add an ISBN to look up edition metadata, or configure personal totals in Reading Progress.").font(.caption).foregroundStyle(.secondary)}
            if let editionMessage{Text(editionMessage).font(.caption).foregroundStyle(.secondary)}
        }
    }
    @MainActor private func refreshEdition()async {
        guard !refreshingEdition,let isbn=EditionISBN.canonical(book.isbn)else{return}
        refreshingEdition=true;editionMessage=nil;defer{refreshingEdition=false}
        let scope=libraryScope
        do{
            let metadata=try await EditionMetadataService.lookup(isbn,scope:scope)
            guard let current=try context.fetch(FetchDescriptor<Book>()).first(where:{$0.id==bookID}),EditionISBN.canonical(current.isbn)==isbn else{throw ReadingTrackerError.stale}
            try readingTracker.recordEdition(metadata,item:bookID,scope:scope)
            editionMessage=metadata.found ? "Edition metadata refreshed. Personal totals are preserved.":"Open Library has no matching edition data. You can configure totals manually."
            await readingTracker.sync(scope)
        }catch{editionMessage=error.localizedDescription}
    }
    @MainActor private func scheduleCoverSync() {
        let scope=libraryScope
        guard scope.userID != nil,let books=try? context.fetch(FetchDescriptor<Book>()) else { return }
        let ids=Set(books.map(\.id))
        Task { await CoverSyncStore.shared.sync(scope:scope,ids:ids) }
    }
    @MainActor private func refreshRating() async { guard let user = libraryScope.userID else { rating = nil; return }; let values = try? await ReviewCommunity.ratings(user: user, ids: [bookID]); rating = values?[bookID] }
    private var hasCover: Bool {
        let _ = coverChanges.imageRevisions[libraryScope.key] ?? revision
        return FileManager.default.fileExists(atPath: CoverStore.file(bookID, scope: libraryScope).path)
    }
    @MainActor private func downloadCover(_ isbn: String) async {
        guard !loadingCover else { return }
        loadingCover = true; coverMessage = nil
        defer { loadingCover = false }
        guard let url = URL(string: "https://covers.openlibrary.org/b/isbn/\(isbn)-M.jpg?default=false") else { return }
        do { try await CoverStore.download(url, for: bookID, scope: libraryScope); coverMessage = "Cover saved for offline use."; scheduleCoverSync() }
        catch { coverMessage = "Cover unavailable. Try again when connected to the internet." }
    }
}
