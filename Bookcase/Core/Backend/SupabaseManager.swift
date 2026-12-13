import Foundation
import Supabase

@MainActor
final class SupabaseManager {
    static let shared = SupabaseManager()
    let client: SupabaseClient

    private init() {
        client = SupabaseClient(
            supabaseURL: BackendConfiguration.projectURL,
            supabaseKey: BackendConfiguration.publishableKey,
            options: .init(auth: .init(emitLocalSessionAsInitialSession: true))
        )
    }

    func checkConnection() async throws -> Bool {
        let result: String = try await client.rpc("bookcase_health").execute().value
        return result == "bookcase-schema-v1"
    }
}
