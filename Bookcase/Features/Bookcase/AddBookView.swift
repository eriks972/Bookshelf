import SwiftUI
import SwiftData

@MainActor struct AddBookView: View {
    @Environment(\.libraryScope) private var libraryScope
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Shelf.name) private var shelves: [Shelf]
    private let bookID: UUID?
    private let discovery: DiscoveryBook?
    @State private var originalMetadata: SyncMetadata?
    @State private var saving = false
    @State private var newItemID = UUID()
    @State private var newDateAdded = Date()
    @State private var cloudAttempted = false
    @State private var cloudSaved = false
    @State private var title: String
    @State private var author: String
    @State private var isbn: String
    @State private var status: ReadingStatus
    @State private var shelfID: UUID?
    @State private var errorMessage: String?
    @ObservedObject private var readingTracker=ReadingTracker.shared
    @State private var edition:EditionMetadata?
    @State private var lookupID=UUID()
    @State private var editionLoading=false
    @State private var editionMessage:String?
    @State private var showEditionPicker=false
    @State private var pageText=""
    @State private var chapterText=""
    @State private var pageTouched=false
    @State private var chapterTouched=false
    @State private var loadedTotals=false
    @State private var initialTotals=ReadingTotalsOverride()

    init(book: Book? = nil, discovery: DiscoveryBook? = nil) {
        self.bookID = book?.id
        self.discovery = discovery
        _originalMetadata = State(initialValue: book.map { SyncMetadata($0) })
        _title = State(initialValue: book?.title ?? discovery?.title ?? "")
        _author = State(initialValue: book?.author ?? discovery?.author ?? "")
        _isbn = State(initialValue: book?.isbn ?? discovery?.isbn ?? "")
        _status = State(initialValue: book?.status ?? .unread)
        _shelfID = State(initialValue: book?.shelf?.id)
    }

    private func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var normalizedISBN: String {
        clean(isbn).replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "").uppercased()
    }
    private var validISBN: Bool {
        let chars = Array(normalizedISBN.utf8)
        if chars.isEmpty { return true }
        func digit(_ c: UInt8) -> Int? { (48...57).contains(c) ? Int(c - 48) : nil }
        if chars.count == 10 {
            var sum = 0
            for (i, c) in chars.enumerated() {
                guard let n = (i == 9 && c == 88) ? 10 : digit(c) else { return false }
                sum += (10 - i) * n
            }
            return sum % 11 == 0
        }
        if chars.count == 13 {
            guard normalizedISBN.hasPrefix("978") || normalizedISBN.hasPrefix("979") else { return false }
            var sum = 0
            for (i, c) in chars.enumerated() {
                guard let n = digit(c) else { return false }
                sum += n * (i.isMultiple(of: 2) ? 1 : 3)
            }
            return sum % 10 == 0
        }
        return false
    }
    var body: some View {
        Form {
            Section("Book information") {
                TextField("Title (required)", text: $title)
                TextField("Author", text: $author)
                TextField("ISBN (optional)", text: $isbn)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                if !validISBN { Text("Enter a valid ISBN-10 or ISBN-13.").font(.footnote).foregroundStyle(.red) }
            }
            .disabled(saving || cloudAttempted)
            editionFields
            Section("Organization") {
                Picker("Reading status", selection: $status) {
                    ForEach(ReadingStatus.allCases) { Text($0.title).tag($0) }
                }
                Picker("Shelf", selection: $shelfID) {
                    Text("Unassigned").tag(nil as UUID?)
                    ForEach(shelves) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            .disabled(saving || cloudAttempted)
            if libraryScope.userID != nil && bookID == nil {
                Section {
                    Text("New books are saved to your account online. Shelf placement is local for now. An internet connection is required.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if libraryScope.userID != nil && bookID != nil {
                Section { Text("Account metadata changes appear immediately and synchronize when online. See Sync for pending changes or conflicts. Shelf placement remains local.").font(.footnote).foregroundStyle(.secondary) }
            }
            if cloudAttempted && !cloudSaved {
                Section {
                    Text("A cloud request was attempted. Retry Save with the same information to avoid duplicates. Closing may leave a book in your cloud collection that is not yet visible locally.")
                        .font(.footnote)
                }
            }
        }
        .onAppear { loadReadingTotals() }
        .task(id:normalizedISBN) {
            let requested=normalizedISBN
            if EditionISBN.canonical(requested)==nil {lookupID=UUID();edition=nil;editionLoading=false;editionMessage=nil;return}
            if edition?.isbn != EditionISBN.canonical(requested){edition=nil}
            do{try await Task.sleep(for:.milliseconds(600));try Task.checkCancellation();guard requested==normalizedISBN else{return};await lookupEdition() }catch{}
        }
        .sheet(isPresented:$showEditionPicker){
            if let discovery {NavigationStack{EditionPickerView(workKey:discovery.id){choice in isbn=choice.isbn}}}
        }
        .interactiveDismissDisabled(saving || cloudAttempted)
        .navigationTitle(bookID == nil ? "Add Book" : "Edit Book")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(cloudAttempted ? "Close" : "Cancel") { dismiss() }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") { Task { await save() } }.disabled(saving || clean(title).isEmpty || clean(title).count > 500 || clean(author).count > 500 || !validISBN)
            }
        }
        .alert("Could not save book", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
    private var editionFields:some View {
        Section("Reading & edition metadata") {
            TextField("Total pages (optional)",text:Binding(get:{!pageTouched && pageText.isEmpty ? edition?.page_count.map(String.init) ?? "":pageText},set:{pageTouched=true;pageText=$0})).keyboardType(.numberPad)
            TextField("Total chapters (optional)",text:Binding(get:{!chapterTouched && chapterText.isEmpty ? edition?.chapter_count.map(String.init) ?? "":chapterText},set:{chapterTouched=true;chapterText=$0})).keyboardType(.numberPad)
            Text("Edition defaults are filled when available. Changes here are personal overrides. Blank or 0 uses the edition default. Chapter counts may be inferred from explicitly numbered chapters; confirm against your copy.").font(.caption).foregroundStyle(.secondary)
            if let publisher=edition?.publisher{LabeledContent("Publisher",value:publisher)}
            if let date=edition?.publication_date{LabeledContent("Publication date",value:date)}
            if let format=edition?.physical_format{LabeledContent("Format",value:format)}
            if let discovery,discovery.id.split(separator:"/").last?.range(of:"^OL[0-9]+W$",options:.regularExpression) != nil {
                Button("Choose edition from search result"){showEditionPicker=true}
            }
            Button(editionLoading ? "Fetching metadata…":"Fetch edition metadata"){Task{await lookupEdition(force:true)}}.disabled(editionLoading || EditionISBN.canonical(normalizedISBN)==nil)
            if let editionMessage{Text(editionMessage).font(.caption).foregroundStyle(.secondary)}
        }.disabled(saving || cloudAttempted)
    }
    private func loadReadingTotals(){
        guard !loadedTotals else{return};loadedTotals=true;readingTracker.load(libraryScope)
        guard let bookID else{return}
        initialTotals=readingTracker.overrideTotals(bookID,libraryScope)
        pageText=initialTotals.pages.map(String.init) ?? "";chapterText=initialTotals.chapters.map(String.init) ?? ""
        if let current=readingTracker.edition(bookID,libraryScope,isbn:normalizedISBN){edition=current}
    }
    private func lookupEdition(force:Bool=false)async{
        guard !saving,!cloudAttempted,let requested=EditionISBN.canonical(normalizedISBN)else{return}
        if !force,let edition,edition.isbn==requested,edition.found{return}
        let token=UUID();lookupID=token;editionLoading=true;editionMessage=nil
        defer{if lookupID==token{editionLoading=false}}
        do{
            let result=try await EditionMetadataService.lookup(requested,scope:libraryScope)
            guard !Task.isCancelled,lookupID==token,EditionISBN.canonical(normalizedISBN)==requested else{return}
            edition=result
            if clean(title).isEmpty,let foundTitle=result.title,!foundTitle.isEmpty{title=String(foundTitle.prefix(500))}
            editionMessage=result.found ? "Edition metadata found. Review the totals before saving.":"No edition metadata found. You can still save this book."
        }catch{if !Task.isCancelled,lookupID==token,EditionISBN.canonical(normalizedISBN)==requested{editionMessage=error.localizedDescription}}
    }
    private func requestedTotals()throws->ReadingTotalsOverride{
        var values=initialTotals
        if pageTouched{guard let p=Int(pageText.isEmpty ? "0":pageText),(0...100000).contains(p)else{throw ReadingTrackerError.invalid};values.pages=p>0 ? p:nil}
        if chapterTouched{guard let c=Int(chapterText.isEmpty ? "0":chapterText),(0...10000).contains(c)else{throw ReadingTrackerError.invalid};values.chapters=c>0 ? c:nil}
        return values
    }
    @MainActor private func save() async {
        guard !saving else { return }
        let values:ReadingTotalsOverride
        do {
            values=try requestedTotals()
            if let bookID,pageTouched || chapterTouched {
                guard readingTracker.overrideTotals(bookID,libraryScope)==initialTotals else{throw ReadingTrackerError.stale}
                if let pending=readingTracker.pendingTotals(libraryScope).first(where:{$0.item==bookID}){
                    guard !pending.conflicted else{throw ReadingTrackerError.conflicted};guard !pending.attempted else{throw ReadingTrackerError.attempted}
                }
            }
        }catch{errorMessage=error.localizedDescription;return}
        saving = true
        defer { saving = false }
        if bookID == nil, let userID = libraryScope.userID, !cloudSaved {
            cloudAttempted = true
            do {
                _ = try await CloudBookWriter.add(userID: userID, itemID: newItemID,
                    title: clean(title), author: clean(author), isbn: normalizedISBN,
                    status: status.rawValue, dateAdded: newDateAdded)
                cloudSaved = true
            } catch {
                errorMessage = "Could not confirm the cloud save. Retry Save with the same information. If the request reached the server, retrying will not add another copy. " + error.localizedDescription
                return
            }
        }
        var queued = false
        do {
            // The foreground downloader can finish while a new cloud save is awaiting its response.
            // Reuse a matching collection UUID rather than creating another SwiftData instance.
            let requestedID = bookID ?? newItemID
            let matches = try context.fetch(FetchDescriptor<Book>()).filter { $0.id == requestedID }
            guard matches.count <= 1 else { errorMessage = "Duplicate local UUID detected. Open Sync before editing."; return }
            if bookID != nil && matches.isEmpty {
                errorMessage = "This book was removed while the editor was open. Close this screen."
                return
            }
            let existing = matches.first
            let target = existing ?? Book(title: clean(title))
            let oldISBN = existing?.isbn
            if let bookID, let existing, let user = libraryScope.userID {
                guard originalMetadata == SyncMetadata(existing) else {
                    errorMessage = "This book changed while the editor was open. Close and reopen it before saving."
                    return
                }
                let metadata = SyncMetadata(title: clean(title), author: clean(author), isbn: normalizedISBN, status: status.rawValue)
                assert(bookID == existing.id)
                queued = try CollectionMutationStore.shared.enqueueEdit(existing, metadata: metadata, user: user)
            }
            if existing == nil {
                target.id = requestedID
                target.dateAdded = newDateAdded
                context.insert(target)
            }
            // Do not overwrite a cloud row already downloaded during the new-book request.
            if !(cloudSaved && bookID == nil && existing != nil) {
                target.title = clean(title)
                target.author = clean(author)
                target.isbn = normalizedISBN.isEmpty ? nil : normalizedISBN
                target.status = status
            }
            target.shelf = shelves.first { $0.id == shelfID }
            try context.save()
            // Totals are separate from the shared catalog and book mutation queue.
            // The existing book save has succeeded; report a totals failure explicitly.
            let scope=libraryScope,id=target.id,expectedISBN=EditionISBN.canonical(target.isbn)
            let fetched=edition.flatMap{$0.isbn==expectedISBN ? $0:nil}
            do {
                if let fetched{try readingTracker.recordEdition(fetched,item:id,scope:scope)}
                else if existing==nil || EditionISBN.canonical(oldISBN) != expectedISBN {
                    try readingTracker.recordEdition(EditionMetadata(isbn:expectedISBN),item:id,scope:scope)
                }
                if pageTouched || chapterTouched {try readingTracker.setOverrides(values,item:id,scope:scope)}
            }catch{errorMessage="Book saved, but reading totals could not be saved. Open Reading Progress to try again. "+error.localizedDescription;return}
            let container=context.container
            Task { @MainActor in
                if fetched==nil,let expectedISBN,let metadata=try? await EditionMetadataService.lookup(expectedISBN,scope:scope) {
                    // Do not associate a late network reply with a different edition.
                    let readContext=ModelContext(container)
                    if let current=try? readContext.fetch(FetchDescriptor<Book>()).first(where:{$0.id==id}),EditionISBN.canonical(current.isbn)==expectedISBN {
                        try? readingTracker.recordEdition(metadata,item:id,scope:scope)
                    }
                }
                await readingTracker.sync(scope)
            }
            if libraryScope.userID == nil && bookID != nil && oldISBN != target.isbn { CoverStore.remove(target.id, scope: libraryScope) }
            if queued {
                let scope=libraryScope; let container=context.container
                dismiss()
                Task { _ = try? await CloudBookReader.download(scope:scope,container:container) { !Task.isCancelled && SupabaseManager.shared.client.auth.currentSession?.user.id == scope.userID } }
                return
            }
            // The book is saved even if the optional cover download fails.
            if let discovery, clean(title) == discovery.title, clean(author) == discovery.author,
               (discovery.isbn ?? "") == normalizedISBN, let url = discovery.cover {
                try? await CoverStore.download(url, for: target.id, scope: libraryScope)
                let scope=libraryScope
                if let all=try? context.fetch(FetchDescriptor<Book>()) {
                    let ids=Set(all.map(\.id)); Task { await CoverSyncStore.shared.sync(scope:scope,ids:ids) }
                }
            }
            dismiss()
        } catch {
            context.rollback()
            if queued { errorMessage = "The metadata change is queued, but the local shelf save failed. Check Sync before retrying. " + error.localizedDescription }
            else { errorMessage = cloudSaved ? "The book was saved to your cloud account, but the local save failed. Retry Save. " + error.localizedDescription : error.localizedDescription }
        }
    }
}
