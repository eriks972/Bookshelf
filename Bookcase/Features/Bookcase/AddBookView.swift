import SwiftUI
import SwiftData

struct AddBookView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var author = ""
    @State private var errorMessage: String?
    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            TextField("Title", text: $title)
            TextField("Author", text: $author)
        }
        .navigationTitle("Add Book")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    context.insert(Book(title: cleanTitle, author: author.trimmingCharacters(in: .whitespacesAndNewlines)))
                    do { try context.save(); dismiss() } catch {
                        context.rollback()
                        errorMessage = error.localizedDescription
                    }
                }.disabled(cleanTitle.isEmpty)
            }
        }
        .alert("Could not save book", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "") }
    }
}
