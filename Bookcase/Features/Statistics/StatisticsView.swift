import SwiftUI
import SwiftData

struct StatisticsView: View {
    @Query private var books: [Book]
    var body: some View {
        List {
            LabeledContent("Total books", value: String(books.count))
            ForEach(ReadingStatus.allCases) { status in
                LabeledContent(status.title, value: String(books.filter { $0.status == status }.count))
            }
        }.navigationTitle("Stats")
    }
}
