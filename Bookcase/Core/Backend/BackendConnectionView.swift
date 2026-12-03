import SwiftUI

struct BackendConnectionView: View {
    @State private var message = "Not tested"
    @State private var testing = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Supabase connection").font(.title2.bold())
            Text(message).multilineTextAlignment(.center)
                .accessibilityLabel("Connection status: \(message)")
            Button("Test connection") {
                testing = true
                message = "Connecting…"
                Task { @MainActor in
                    defer { testing = false }
                    do {
                        let ok = try await SupabaseManager.shared.checkConnection()
                        message = ok ? "Connected — bookcase-schema-v1" : "Unexpected schema version"
                    } catch {
                        message = "Connection failed: \(error.localizedDescription)"
                    }
                }
            }.buttonStyle(.borderedProminent).disabled(testing)
            if testing { ProgressView() }
        }.padding()
    }
}
