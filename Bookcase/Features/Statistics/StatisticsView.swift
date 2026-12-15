import SwiftUI
import SwiftData

struct StatisticsView: View {
    @Query private var allBooks: [Book]
    @Environment(\.libraryScope) private var scope
    @ObservedObject private var mutations=CollectionMutationStore.shared
    @ObservedObject private var tracker=ReadingTracker.shared
    private var books:[Book] { let hidden=mutations.hiddenIDs(scope.userID); return allBooks.filter{!hidden.contains($0.id)} }
    var body: some View {
        List {
            LabeledContent("Total books", value: String(books.count))
            ForEach(ReadingStatus.allCases) { status in
                LabeledContent(status.title, value: String(books.filter { $0.status == status }.count))
            }
            Section("Reading activity") {
                let logs=tracker.logs(scope)
                LabeledContent("Reading sessions",value:String(logs.count))
                let seconds=logs.reduce(0){$0+$1.seconds}
                LabeledContent("Time read",value:"\(seconds/3600)h \((seconds/60)%60)m")
                LabeledContent("Pages read",value:String(logs.reduce(0){$0+$1.pages}))
                LabeledContent("Current streak",value:"\(ReadingMetrics.streak(logs)) days")
                LabeledContent("Completed reads this year",value:String(ReadingMetrics.completed(logs)))
                NavigationLink("Activity calendar"){ReadingCalendar()}
            }
        }.navigationTitle("Stats").onAppear{tracker.load(scope)}
    }
}
