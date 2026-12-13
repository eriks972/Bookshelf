import Foundation
import Supabase

@MainActor
enum CloudBookWriter {
    private struct Parameters: Encodable, Sendable {
        let p_expected_user: UUID
        let p_item_id: UUID
        let p_title: String
        let p_author: String
        let p_isbn: String
        let p_status: String
        let p_date_added: String
    }

    static func add(userID: UUID, itemID: UUID, title: String, author: String,
                    isbn: String, status: String, dateAdded: Date) async throws -> UUID {
        let client = SupabaseManager.shared.client
        let session = try await client.auth.session
        guard !session.isExpired, session.user.id == userID else {
            throw WriteFailure.accountChanged
        }
        let params = Parameters(p_expected_user: userID, p_item_id: itemID,
                                p_title: title, p_author: author, p_isbn: isbn,
                                p_status: status, p_date_added: ISO8601DateFormatter().string(from: dateAdded))
        let result: UUID = try await client.rpc("bookcase_add_book", params: params).execute().value
        return result
    }

    private enum WriteFailure: LocalizedError {
        case accountChanged
        var errorDescription: String? { "Your account session changed. Sign in again before adding books." }
    }
}
