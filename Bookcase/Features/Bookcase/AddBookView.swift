import SwiftUI
import SwiftData

struct AddBookView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Shelf.name) private var shelves: [Shelf]
    private let book: Book?
    private let discovery: DiscoveryBook?
    @State private var saving = false
    @State private var title: String
    @State private var author: String
    @State private var isbn: String
    @State private var status: ReadingStatus
    @State private var shelfID: UUID?
    @State private var errorMessage: String?

    init(book: Book? = nil, discovery: DiscoveryBook? = nil) {
        self.book = book
        self.discovery = discovery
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
            Section("Organization") {
                Picker("Reading status", selection: $status) {
                    ForEach(ReadingStatus.allCases) { Text($0.title).tag($0) }
                }
                Picker("Shelf", selection: $shelfID) {
                    Text("Unassigned").tag(nil as UUID?)
                    ForEach(shelves) { Text($0.name).tag(Optional($0.id)) }
                }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .navigationTitle(book == nil ? "Add Book" : "Edit Book")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) {
                Button(saving ? "Saving…" : "Save") { Task { await save() } }.disabled(saving || clean(title).isEmpty || !validISBN)
            }
        }
        .alert("Could not save book", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
    @MainActor private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        let oldISBN = book?.isbn
        let target = book ?? Book(title: clean(title))
        if book == nil { context.insert(target) }
        target.title = clean(title)
        target.author = clean(author)
        target.isbn = normalizedISBN.isEmpty ? nil : normalizedISBN
        target.status = status
        target.shelf = shelves.first { $0.id == shelfID }
        do {
            try context.save()
            if book != nil && oldISBN != target.isbn { CoverStore.remove(target.id) }
            // The book is saved even if the optional cover download fails.
            if let discovery, clean(title) == discovery.title, clean(author) == discovery.author,
               (discovery.isbn ?? "") == normalizedISBN, let url = discovery.cover {
                try? await CoverStore.download(url, for: target.id)
            }
            dismiss()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
        }
    }
}
