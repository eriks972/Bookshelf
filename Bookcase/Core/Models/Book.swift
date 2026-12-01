import Foundation
import SwiftData

enum ReadingStatus: String, CaseIterable, Identifiable {
    case unread, reading, finished, wishList
    var id: String { rawValue }
    var title: String {
        switch self {
        case .unread: "Unread"
        case .reading: "Reading"
        case .finished: "Finished"
        case .wishList: "Wish List"
        }
    }
}

@Model
final class Book {
    var id: UUID = UUID()
    var title: String = ""
    var author: String = ""
    var isbn: String?
    var statusRaw: String = "unread"
    var dateAdded: Date = Date()
    var shelf: Shelf?

    var status: ReadingStatus {
        get { ReadingStatus(rawValue: statusRaw) ?? .unread }
        set { statusRaw = newValue.rawValue }
    }

    init(title: String, author: String = "", isbn: String? = nil) {
        self.title = title
        self.author = author
        self.isbn = isbn
    }
}
