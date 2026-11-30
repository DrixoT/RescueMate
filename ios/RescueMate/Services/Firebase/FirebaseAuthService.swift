import AuthenticationServices
import CryptoKit
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import FirebaseMessaging
import Foundation
import GoogleSignIn
import RescueMateCore
import UIKit

/// Firebase Auth with Sign in with Apple (system sheet, hashed nonce), Google and email. The state listener is
/// the only source of who is signed in; every method only asks Firebase to change it.
final class FirebaseAuthService: AuthService {
    nonisolated private struct Deleted: Decodable, Sendable { var deleted: Bool }

    private let state = Broadcast<AuthState>(.unknown)
    private let backend = Backend()
    private var listener: (any NSObjectProtocol)?
    private var apple: AppleSignIn?

    init() {
        listener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            let next: AuthState = user.map { .signedIn(AuthUser(id: $0.uid, email: $0.email, name: $0.displayName)) }
                ?? .signedOut
            self?.state.send(next)
        }
    }

    func states() -> AsyncStream<AuthState> { state.stream() }

    func signInWithApple() async throws {
        let (credential, firebase) = try await appleAuthorization(scopes: [.fullName, .email])
        let result = try await mapped { try await Auth.auth().signIn(with: firebase) }
        // Apple shares the name only the first time; keep it on the account for the next phone.
        if result.user.displayName == nil, let name = credential.fullName {
            await Self.keepDisplayName(PersonNameComponentsFormatter().string(from: name))
        }
    }

    /// One Sign in with Apple sheet with a fresh hashed nonce: Apple's credential and the matching Firebase one.
    private func appleAuthorization(scopes: [ASAuthorization.Scope])
        async throws -> (ASAuthorizationAppleIDCredential, AuthCredential) {
        let nonce = Self.nonce()
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = scopes
        request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
        guard Self.presenter() != nil else { throw AccountError.failed }
        let flow = AppleSignIn()
        apple = flow
        defer { apple = nil }
        let credential = try await flow.run(request)
        guard let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }) else {
            throw AccountError.failed
        }
        return (credential, OAuthProvider.appleCredential(withIDToken: token, rawNonce: nonce,
                                                          fullName: credential.fullName))
    }

    @concurrent nonisolated private static func reauthenticate(with credential: sending AuthCredential) async throws {
        guard let user = Auth.auth().currentUser else { throw AccountError.deletionFailed }
        _ = try await user.reauthenticate(with: credential)
    }

    @concurrent nonisolated private static func keepDisplayName(_ name: String) async {
        guard !name.isEmpty, let user = Auth.auth().currentUser, user.displayName == nil else { return }
        let change = user.createProfileChangeRequest()
        change.displayName = name
        try? await change.commitChanges()
    }

    func signInWithGoogle() async throws {
        guard let clientID = FirebaseApp.app()?.options.clientID, Self.hasURLScheme(forClientID: clientID) else {
            // Without the reversed client id as a URL scheme the Google SDK raises an exception.
            throw ServiceUnavailable(message: "Google sign-in isn't set up in this build. Use Apple or email.")
        }
        guard let presenter = Self.presenter() else { throw AccountError.failed }
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        let result: GIDSignInResult
        do {
            result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
        } catch let error as GIDSignInError where error.code == .canceled {
            throw CancellationError()
        } catch {
            throw (error as NSError).domain == NSURLErrorDomain ? AccountError.offline : AccountError.failed
        }
        guard let idToken = result.user.idToken?.tokenString else { throw AccountError.failed }
        let credential = GoogleAuthProvider.credential(withIDToken: idToken,
                                                       accessToken: result.user.accessToken.tokenString)
        _ = try await mapped { try await Auth.auth().signIn(with: credential) }
    }

    func signIn(email: String, password: String) async throws {
        _ = try await mapped { try await Auth.auth().signIn(withEmail: email, password: password) }
    }

    func signUp(email: String, password: String) async throws {
        _ = try await mapped { try await Auth.auth().createUser(withEmail: email, password: password) }
    }

    func sendPasswordReset(email: String) async throws {
        try await mapped { try await Auth.auth().sendPasswordReset(withEmail: email) }
    }

    func signOut() async throws {
        GIDSignIn.sharedInstance.signOut()
        try mappedSync { try Auth.auth().signOut() }
    }

    /// Firestore keeps a persistent copy of every document it read or wrote (profile, medical details, circle,
    /// alerts). The next person on this phone must not inherit it: the instance is stopped and its cache
    /// deleted; the next use starts a fresh one.
    func clearCloudCache() async throws {
        try await Self.terminateAndClearFirestore()
    }

    @concurrent nonisolated private static func terminateAndClearFirestore() async throws {
        do {
            try await Firestore.firestore().terminate()
            try await Firestore.firestore().clearPersistence()
        } catch {
            FirebaseCloud.log.error("Cloud cache not cleared: \((error as NSError).code, privacy: .public)")
            throw error
        }
    }

    /// The server deletes the data, the photo and the Auth user (`deleteMyData`); this phone then forgets
    /// its push token and the session.
    func deleteAccount() async throws {
        if Auth.auth().currentUser?.providerData.contains(where: { $0.providerID == "apple.com" }) == true {
            try await revokeApple()
        }
        do {
            let _: Deleted = try await backend.call("deleteMyData", Empty(), timeout: 60)
        } catch {
            FirebaseCloud.log.error("Account deletion failed: \((error as NSError).code, privacy: .public)")
            throw (error as NSError).domain == NSURLErrorDomain ? AccountError.offline : AccountError.deletionFailed
        }
        try? await withTimeout(10) { try await fcmRegistration().deleteRegistrationToken() }
        do { try await GIDSignIn.sharedInstance.disconnect() } catch {
            // Only Google users have a grant; the account and its data are already gone either way.
            FirebaseCloud.log.notice("Google disconnect failed: \((error as NSError).code, privacy: .public)")
        }
        try? Auth.auth().signOut()
    }

    /// Apple requires its grant to be revoked when the account is deleted, with the code from a fresh
    /// authorization; signing in again also renews the session. Done before anything is deleted, so a failure
    /// leaves the account whole and the person can try again. Closing the sheet cancels the deletion.
    private func revokeApple() async throws {
        let (credential, firebase) = try await appleAuthorization(scopes: [])
        guard let code = credential.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else {
            throw AccountError.deletionFailed
        }
        try await mapped { try await Self.reauthenticate(with: firebase) }
        do {
            try await Auth.auth().revokeToken(withAuthorizationCode: code)
        } catch {
            FirebaseCloud.log.error("Apple revocation failed: \((error as NSError).code, privacy: .public)")
            throw (error as NSError).domain == NSURLErrorDomain ? AccountError.offline : AccountError.deletionFailed
        }
    }

    // MARK: - Helpers

    private func mapped<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch { throw Self.accountError(error) }
    }

    private func mappedSync(_ work: () throws -> Void) throws {
        do { try work() } catch { throw Self.accountError(error) }
    }

    static func accountError(_ error: any Error) -> any Error {
        let ns = error as NSError
        if ns.domain == AuthErrors.domain {
            if ns.code == AuthErrorCode.webContextCancelled.rawValue { return CancellationError() }
            FirebaseCloud.log.error("Auth failed: \(ns.code, privacy: .public)")
            return AccountError(firebaseAuthCode: ns.code)
        }
        if ns.domain == NSURLErrorDomain { return AccountError.offline }
        return AccountError.failed
    }

    private static func nonce() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }
            .joined()
    }

    /// `com.googleusercontent.apps.<id>` must be one of the app's URL schemes.
    private static func hasURLScheme(forClientID clientID: String) -> Bool {
        let reversed = clientID.split(separator: ".").reversed().joined(separator: ".")
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains(reversed) == true }
    }

    static func scene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
    }

    static func presenter() -> UIViewController? {
        var top = scene()?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

/// One Sign in with Apple sheet, as an async call. Closing the sheet throws `CancellationError`.
private final class AppleSignIn: NSObject, ASAuthorizationControllerDelegate,
                                 ASAuthorizationControllerPresentationContextProviding {
    private var reply: CheckedContinuation<ASAuthorizationAppleIDCredential, any Error>?

    func run(_ request: ASAuthorizationAppleIDRequest) async throws -> ASAuthorizationAppleIDCredential {
        try await withCheckedThrowingContinuation { reply in
            self.reply = reply
            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithAuthorization authorization: ASAuthorization) {
        if let credential = authorization.credential as? ASAuthorizationAppleIDCredential {
            finish(.success(credential))
        } else {
            finish(.failure(AccountError.failed))
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: any Error) {
        let code = (error as? ASAuthorizationError)?.code
        finish(.failure(code == .canceled ? CancellationError() : AccountError.failed))
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        // The scene can go between the presenter check and this call; never force-unwrap it.
        FirebaseAuthService.presenter()?.view.window
            ?? UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            ?? ASPresentationAnchor()
    }

    private func finish(_ result: Result<ASAuthorizationAppleIDCredential, any Error>) {
        reply?.resume(with: result)
        reply = nil
    }
}
