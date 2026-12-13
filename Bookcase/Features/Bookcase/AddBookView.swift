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
                Section { Text("Account metadata changes are queued until the cloud confirms them. See Sync for pending changes or conflicts. Shelf placement remains local.").font(.footnote).foregroundStyle(.secondary) }
            }
            if cloudAttempted && !cloudSaved {
                Section {
                    Text("A cloud request was attempted. Retry Save with the same information to avoid duplicates. Closing may leave a book in your cloud collection that is not yet visible locally.")
                        .font(.footnote)
                }
            }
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
    @MainActor private func save() async {
        guard !saving else { return }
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
            if !queued && !(cloudSaved && bookID == nil && existing != nil) {
                target.title = clean(title)
                target.author = clean(author)
                target.isbn = normalizedISBN.isEmpty ? nil : normalizedISBN
                target.status = status
            }
            target.shelf = shelves.first { $0.id == shelfID }
            try context.save()
            if !queued && bookID != nil && oldISBN != target.isbn { CoverStore.remove(target.id, scope: libraryScope) }
            if queued {
                dismiss(); return
            }
            // The book is saved even if the optional cover download fails.
            if let discovery, clean(title) == discovery.title, clean(author) == discovery.author,
               (discovery.isbn ?? "") == normalizedISBN, let url = discovery.cover {
                try? await CoverStore.download(url, for: target.id, scope: libraryScope)
            }
            dismiss()
        } catch {
            context.rollback()
            if queued { errorMessage = "The metadata change is queued, but the local shelf save failed. Check Sync before retrying. " + error.localizedDescription }
            else { errorMessage = cloudSaved ? "The book was saved to your cloud account, but the local save failed. Retry Save. " + error.localizedDescription : error.localizedDescription }
        }
    }
}
