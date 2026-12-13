import SwiftUI
import SwiftData

// Wrap your existing RootTabView, not a replacement for its tab structure.
struct AccountRoot<Content: View>: View {
    @StateObject private var account = AccountSession()
    @Environment(\.scenePhase) private var scenePhase
    let content: () -> Content
    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }
    var body: some View {
        Group {
            switch account.route {
            case .loading: ProgressView("Restoring account…")
            case .welcome: NavigationStack { AuthenticationView() }
            case .recovery: NavigationStack { RecoveryPasswordView() }
            case .locked:
                VStack(spacing: 16) {
                    Text("Account locked").font(.title2.bold())
                    if let message = account.message { Text(message).multilineTextAlignment(.center) }
                    Button("Retry") { Task { await account.restore() } }
                    Button("Sign out", role: .destructive) { Task { await account.signOut() } }
                    if account.busy { ProgressView() }
                }.padding().disabled(account.busy)
            case .library:
                ScopedLibrary(scope: account.scope, content: content).id(account.scope.key)
            }
        }
        .environmentObject(account)
        .task { await account.start() }
        .task { await account.observe() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await account.refreshOnForeground() } }
        }
    }
}

private struct ScopedLibrary<Content: View>: View {
    let scope: LibraryScope
    let content: () -> Content
    @EnvironmentObject private var account: AccountSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var syncError: String?
    @State private var container: ModelContainer?
    @State private var failure: String?
    var body: some View {
        Group {
            if let container {
                content().modelContainer(container)
                    .defaultAppStorage(scope.defaults)
                    .environment(\.libraryScope, scope)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let syncError, scope.userID != nil {
                            Text("Cloud refresh paused: \(syncError)")
                                .font(.caption).foregroundStyle(.secondary)
                                .padding(8).frame(maxWidth: .infinity)
                                .background(.regularMaterial)
                        }
                    }
                    .task(id: scenePhase) {
                        guard scenePhase == .active, scope.userID != nil else { return }
                        await refreshLoop(container)
                    }
            } else if let failure {
                VStack(spacing: 16) {
                    Text("Library unavailable").font(.headline)
                    Text(failure).multilineTextAlignment(.center)
                    Text("No library has been deleted or replaced.").font(.footnote)
                    Button("Retry") { load() }
                    AccountSettingsView()
                }.padding()
            } else { ProgressView("Opening library…") }
        }.task { load() }
    }
    @MainActor private func refreshLoop(_ container: ModelContainer) async {
        while !Task.isCancelled && scenePhase == .active && account.scope == scope && account.route == .library {
            do {
                _ = try await CloudBookReader.download(scope: scope, container: container) {
                    !Task.isCancelled && account.scope == scope && account.route == .library
                }
                syncError = nil
            } catch {
                if Task.isCancelled { return }
                syncError = "Showing local books. Will retry automatically."
            }
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
        }
    }
    @MainActor private func load() {
        guard container == nil else { return }
        do { container = try scope.makeContainer(); failure = nil }
        catch { failure = error.localizedDescription }
    }
}

private struct PasswordInput: View {
    let label: String
    @Binding var password: String
    var newPassword = false
    @State private var visible = false
    var body: some View {
        HStack {
            Group {
                if visible { TextField(label, text: $password) }
                else { SecureField(label, text: $password) }
            }
            .textContentType(newPassword ? .newPassword : .password)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityLabel(label)
            Button { visible.toggle() } label: { Image(systemName: visible ? "eye.slash" : "eye") }
                .buttonStyle(.borderless)
                .accessibilityLabel(visible ? "Hide \(label.lowercased())" : "Show \(label.lowercased())")
        }
    }
}

private struct AuthenticationView: View {
    enum Mode { case signIn, register, confirm, reset, recoveryCode }
    @EnvironmentObject private var account: AccountSession
    @State private var mode: Mode = .signIn
    @State private var email = ""
    @State private var name = ""
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var code = ""
    private var cleanEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validEmail: Bool { cleanEmail.contains("@") && !cleanEmail.contains(" ") }
    private var validPassword: Bool { password.count >= 8 && password == repeatPassword }
    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "books.vertical.fill").font(.system(size: 42)).foregroundStyle(.tint).accessibilityHidden(true)
                    Text("Your library, wherever you go.").font(.headline)
                    Text("Account books download automatically while online. Existing guest books stay in Guest mode.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            Section {
                if mode == .register {
                    TextField("Display name", text: $name).textContentType(.name)
                }
                TextField("Email address", text: $email).textContentType(.emailAddress)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(mode == .confirm || mode == .recoveryCode)
                if mode == .signIn || mode == .register {
                    PasswordInput(label: "Password", password: $password, newPassword: mode == .register)
                }
                if mode == .register {
                    PasswordInput(label: "Confirm password", password: $repeatPassword, newPassword: true)
                    Text("Use at least 8 characters and matching passwords.").font(.footnote).foregroundStyle(.secondary)
                }
                if mode == .confirm || mode == .recoveryCode {
                    TextField("Email verification code", text: $code).textContentType(.oneTimeCode).keyboardType(.numberPad)
                    Text("Enter the code from your email, not your password.").font(.footnote)
                }
            }
            Section {
                switch mode {
                case .signIn:
                    Button("Sign in") { Task { await account.signIn(email: cleanEmail, password: password) } }.disabled(!validEmail || password.isEmpty)
                    Button("Create account") { change(.register) }
                    Button("Forgot password?") { change(.reset) }
                    Button("Enter confirmation code") { change(.confirm) }.disabled(!validEmail)
                case .register:
                    Button("Create account") {
                        Task {
                            if await account.register(email: cleanEmail, password: password, name: cleanName) { change(.confirm, clearMessage: false) }
                        }
                    }.disabled(!validEmail || cleanName.isEmpty || cleanName.count > 80 || !validPassword)
                    Button("Already have an account?") { change(.signIn) }
                case .confirm:
                    Button("Verify email") { Task { await account.verify(email: cleanEmail, code: code.trimmingCharacters(in: .whitespacesAndNewlines), recovery: false) } }.disabled(!validEmail || code.trimmingCharacters(in: .whitespacesAndNewlines).count < 6)
                    Button("Resend verification code") { Task { await account.resendConfirmation(email: cleanEmail) } }
                    Button("Back to sign in") { change(.signIn) }
                case .reset:
                    Button("Send recovery code") { Task { if await account.requestReset(email: cleanEmail) { change(.recoveryCode, clearMessage: false) } } }.disabled(!validEmail)
                    Button("Already have a recovery code?") { change(.recoveryCode) }.disabled(!validEmail)
                    Button("Back to sign in") { change(.signIn) }
                case .recoveryCode:
                    Button("Verify recovery code") { Task { await account.verify(email: cleanEmail, code: code.trimmingCharacters(in: .whitespacesAndNewlines), recovery: true) } }.disabled(!validEmail || code.trimmingCharacters(in: .whitespacesAndNewlines).count < 6)
                    Button("Send another code") { Task { _ = await account.requestReset(email: cleanEmail) } }
                    Button("Back to sign in") { change(.signIn) }
                }
                Button("Continue without an account") { account.guest() }
            }
            if account.busy { ProgressView("Please wait…") }
            if let message = account.message { Text(message).accessibilityLabel("Account status: \(message)") }
        }
        .disabled(account.busy)
        .navigationTitle(mode == .register ? "Create account" : mode == .reset || mode == .recoveryCode ? "Password recovery" : mode == .confirm ? "Verify email" : "Bookcase")
    }
    private func change(_ next: Mode, clearMessage: Bool = true) {
        mode = next; password = ""; repeatPassword = ""; code = ""
        if clearMessage { account.message = nil }
    }
}

private struct RecoveryPasswordView: View {
    @EnvironmentObject private var account: AccountSession
    @State private var password = ""
    @State private var confirmation = ""
    var body: some View {
        Form {
            Section("Choose a new password") {
                PasswordInput(label: "New password", password: $password, newPassword: true)
                PasswordInput(label: "Confirm password", password: $confirmation, newPassword: true)
                Text("At least 8 characters; both entries must match.").font(.footnote)
                Button("Update password") { Task { await account.updatePassword(password) } }
                    .disabled(password.count < 8 || password != confirmation)
                Button("Cancel and sign out", role: .destructive) { Task { await account.signOut() } }
            }
            if account.busy { ProgressView("Updating…") }
            if let message = account.message { Text(message) }
        }.disabled(account.busy).navigationTitle("Reset password")
    }
}

// Place this in the existing More screen's List/Form. Do not replace RootTabView.
struct AccountSection: View {
    @EnvironmentObject private var account: AccountSession
    @State private var confirmSignOut = false
    var body: some View {
        Section("Account") {
            if account.scope.userID == nil {
                Label("Guest library", systemImage: "person.crop.circle")
                Text("Your original library is stored on this device.").font(.footnote).foregroundStyle(.secondary)
                Button("Sign in or create account") { account.openSignIn() }
            } else {
                LabeledContent("Name", value: account.displayName.isEmpty ? "Bookcase user" : account.displayName)
                LabeledContent("Email", value: account.email)
                if account.offline { Label("Offline library", systemImage: "wifi.slash") }
                Text("This account's library is local to this device until Phase 4.2.").font(.footnote).foregroundStyle(.secondary)
                Button("Sign out", role: .destructive) { confirmSignOut = true }
                if account.busy { ProgressView() }
                if let message = account.message { Text(message).font(.footnote) }
            }
        }
        .disabled(account.busy)
        .confirmationDialog("Sign out of this device?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await account.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your local library stays saved separately on this device.") }
    }
}
struct AccountSettingsView: View {
    var body: some View { Form { AccountSection() }.navigationTitle("Account") }
}
