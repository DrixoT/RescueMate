import Foundation

/// Why signing in, signing up, resetting a password or deleting the account failed, in one sentence a person
/// can act on. Cancelling a system sheet is not one of these: it is not an error.
public enum AccountError: Error, Equatable, Sendable, LocalizedError {
    case offline
    case wrongCredentials
    case emailInUse
    case weakPassword
    case invalidEmail
    case tooManyAttempts
    case disabled
    case otherSignInMethod
    case needsRecentSignIn
    case notConfigured
    case deletionFailed
    case failed

    public var message: String {
        switch self {
        case .offline: "You're offline. Connect to the internet and try again."
        case .wrongCredentials: "That email and password don't match. Check them or reset your password."
        case .emailInUse: "There's already an account with that email. Sign in instead."
        case .weakPassword: "Choose a longer password: at least 8 characters."
        case .invalidEmail: "Enter an email address like name@example.com."
        case .tooManyAttempts: "Too many tries. Wait a few minutes and try again."
        case .disabled: "This account has been turned off. Contact support for help."
        case .otherSignInMethod: "This email already uses another way to sign in. Use Apple, Google or your password."
        case .needsRecentSignIn: "For your safety, sign in again and then try once more."
        case .notConfigured: "Signing in isn't set up in this build."
        case .deletionFailed: "Your account couldn't be deleted just now. Check your connection and try again."
        case .failed: "Signing in didn't go through. Try again in a moment."
        }
    }

    public var errorDescription: String? { message }

    /// Firebase Auth's `AuthErrorCode` raw values (`FirebaseAuth/Sources/Swift/Utilities/AuthErrors.swift`).
    public init(firebaseAuthCode code: Int) {
        switch code {
        case 17020, 17061: self = .offline // networkError, webNetworkRequestFailed
        case 17004, 17009, 17011: self = .wrongCredentials // invalidCredential, wrongPassword, userNotFound
        case 17007: self = .emailInUse
        case 17026: self = .weakPassword
        case 17008, 17034: self = .invalidEmail // invalidEmail, missingEmail
        case 17010, 17052: self = .tooManyAttempts // tooManyRequests, quotaExceeded
        case 17005: self = .disabled
        case 17012, 17025: self = .otherSignInMethod // accountExistsWithDifferentCredential, credentialAlreadyInUse
        case 17014, 17021, 17017: self = .needsRecentSignIn // requiresRecentLogin, userTokenExpired, invalidUserToken
        case 17023, 17028, 17006: self = .notConfigured // invalidAPIKey, appNotAuthorized, operationNotAllowed
        default: self = .failed
        }
    }
}
