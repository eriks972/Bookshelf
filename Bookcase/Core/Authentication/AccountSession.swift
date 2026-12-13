import Foundation
import SwiftUI
import Supabase

@MainActor
final class AccountSession: ObservableObject {
    enum Route: Equatable { case loading, welcome, library, recovery, locked }
    @Published private(set) var route: Route = .loading
    @Published private(set) var scope: LibraryScope = .guest
    @Published private(set) var email = ""
    @Published private(set) var displayName = ""
    @Published private(set) var offline = false
    @Published private(set) var busy = false
    @Published var message: String?
    private var client: SupabaseClient { SupabaseManager.shared.client }
    private let preferences = UserDefaults.standard
    private let guestKey = "bookcase.auth.guestSelected"
    private let recoveryKey = "bookcase.auth.recoveryPending"
    private let logoutKey = "bookcase.auth.logoutPending"
    private var recoveryPending: Bool {
        get { preferences.bool(forKey: recoveryKey) }
        set { preferences.set(newValue, forKey: recoveryKey) }
    }
    private var logoutPending: Bool {
        get { preferences.bool(forKey: logoutKey) }
        set { preferences.set(newValue, forKey: logoutKey) }
    }
    private var initialized = false
    private var watching = false

    func start() async {
        guard !initialized else { return }
        initialized = true
        await restore()
    }
    // Observe automatic SDK sign-out (e.g. revoked refresh token). Explicit operations
    // control navigation themselves; events from OTP must not bypass recovery UI.
    func observe() async {
        guard !watching else { return }
        watching = true
        defer { watching = false }
        for await (event, _) in client.auth.authStateChanges {
            if event == .signedOut && !busy && client.auth.currentSession == nil && scope.userID != nil {
                clearIdentity(); route = .welcome
            }
        }
    }
    func restore() async {
        guard !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        if logoutPending {
            await endSession()
            return
        }
        guard let cached = client.auth.currentSession else {
            recoveryPending = false; clearIdentity()
            route = preferences.bool(forKey: guestKey) ? .library : .welcome
            return
        }
        do {
            // session refreshes expired credentials; an initial cached session is
            // not automatically treated as an authenticated network session.
            let valid = try await client.auth.session
            guard !valid.isExpired else { throw AccountFailure.expired }
            accept(valid, offline: false)
        } catch {
            if isNetworkError(error) && client.auth.currentSession?.user.id == cached.user.id && !recoveryPending {
                accept(cached, offline: true)
                message = "Offline library only. Sign in again when connected if your session has expired."
            } else {
                clearIdentity(); route = .locked
                message = "Your session could not be restored. Retry online or sign out."
            }
        }
    }
    func refreshOnForeground() async {
        guard initialized, !busy, route == .library, scope.userID != nil else { return }
        if offline || client.auth.currentSession?.isExpired != false { await restore() }
    }
    func guest() {
        guard !busy, client.auth.currentSession == nil, !logoutPending, !recoveryPending else { return }
        preferences.set(true, forKey: guestKey)
        message = nil; clearIdentity(); route = .library
    }
    func openSignIn() {
        guard !busy, scope.userID == nil else { return }
        preferences.set(false, forKey: guestKey); message = nil; route = .welcome
    }

    // Returns true if an email code must be entered.
    func register(email: String, password: String, name: String) async -> Bool {
        guard !busy else { return false }
        busy = true; message = nil
        defer { busy = false }
        do {
            let response = try await client.auth.signUp(email: email, password: password, data: ["display_name": .string(name)])
            if let session = response.session {
                accept(session, offline: false)
                return false
            }
            message = "Check your email for the verification code."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    func signIn(email: String, password: String) async {
        guard !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        do { accept(try await client.auth.signIn(email: email, password: password), offline: false) }
        catch { message = error.localizedDescription }
    }
    func verify(email: String, code: String, recovery: Bool) async {
        guard !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        // Persist before verifying so killing the app mid-reset cannot open a library.
        recoveryPending = recovery
        do {
            let response = try await client.auth.verifyOTP(email: email, token: code, type: recovery ? .recovery : .signup)
            guard let session = response.session else { throw AccountFailure.noSession }
            accept(session, offline: false)
        } catch {
            if client.auth.currentSession == nil { recoveryPending = false }
            else if recovery { route = .recovery }
            message = error.localizedDescription
        }
    }
    func resendConfirmation(email: String) async {
        guard !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            try await client.auth.resend(email: email, type: .signup)
            message = "If eligible, a new verification code has been sent."
        } catch { message = error.localizedDescription }
    }
    func requestReset(email: String) async -> Bool {
        guard !busy else { return false }
        busy = true; message = nil
        defer { busy = false }
        do {
            try await client.auth.resetPasswordForEmail(email)
            message = "If the account exists, a recovery code has been sent."
            return true
        } catch { message = error.localizedDescription; return false }
    }
    func updatePassword(_ password: String) async {
        guard !busy, recoveryPending, route == .recovery else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            _ = try await client.auth.update(user: UserAttributes(password: password))
            // Require ordinary sign-in after successful recovery.
            await endSession()
            if route == .welcome { message = "Password updated. Sign in with your new password." }
        } catch { message = error.localizedDescription }
    }
    func signOut() async {
        guard !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        await endSession()
    }
    private func endSession() async {
        logoutPending = true
        preferences.set(false, forKey: guestKey)
        clearIdentity(); route = .locked
        do { try await client.auth.signOut(scope: .local) }
        catch { message = "Could not finish sign-out: \(error.localizedDescription)" }
        // Never reopen a previous account after explicit logout, even on restart.
        guard client.auth.currentSession == nil else {
            message = "Sign-out is pending. Reconnect and retry."
            return
        }
        logoutPending = false; recoveryPending = false; route = .welcome
    }
    private func accept(_ session: Session, offline: Bool) {
        preferences.set(false, forKey: guestKey)
        if recoveryPending { clearIdentity(); route = .recovery; return }
        guard session.user.emailConfirmedAt != nil, !session.user.isAnonymous else {
            clearIdentity(); route = .locked
            message = "Verify your email before opening an account library. Sign out and return to verification."
            return
        }
        scope = LibraryScope(userID: session.user.id)
        email = session.user.email ?? ""
        if case let .string(name)? = session.user.userMetadata["display_name"] { displayName = name }
        else { displayName = "" }
        self.offline = offline
        route = .library
    }
    private func clearIdentity() { scope = .guest; email = ""; displayName = ""; offline = false }
    private func isNetworkError(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == NSURLErrorDomain && [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed].contains(e.code)
    }
    private enum AccountFailure: LocalizedError {
        case expired, noSession
        var errorDescription: String? { "No valid session was returned. Try signing in again." }
    }
}
