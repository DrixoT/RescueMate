import AuthenticationServices
import Foundation
import RescueMateCore

/// Maps authentication failures into one calm, plain sentence with what happened and what to do (DESIGN.md §8).
/// Returns `nil` when the person deliberately cancelled the sign-in flow.
enum AuthErrorMapper {
    static func message(for error: Error) -> String? {
        if error is CancellationError {
            return nil
        }

        if let authError = error as? ASAuthorizationError {
            switch authError.code {
            case .canceled:
                return nil
            case .notHandled, .failed:
                return "Apple sign-in didn't finish. Try again or continue with email."
            case .notInteractive:
                return "Apple sign-in needs your confirmation. Unlock your iPhone and try again."
            case .invalidResponse, .unknown, .matchedExcludedCredential, .credentialImport, .credentialExport, .preferSignInWithApple, .deviceNotConfiguredForPasskeyCreation:
                return "Apple sign-in isn't available right now. Try again or continue with email."
            @unknown default:
                return "Apple sign-in didn't go through. Try again or continue with email."
            }
        }

        if let unavailable = error as? ServiceUnavailable {
            return unavailable.message
        }

        // The account service already says what happened and what to do.
        if let account = error as? AccountError {
            return account.message
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "You appear to be offline. Connect to the internet and try again."
            case .timedOut:
                return "That took too long to connect. Check your connection and try again."
            default:
                return "Couldn't reach RescueMate right now. Check your connection and try again."
            }
        }

        let lower = error.localizedDescription.lowercased()

        if lower.contains("cancel") {
            return nil
        }
        if lower.contains("network") || lower.contains("offline") || lower.contains("internet") {
            return "You appear to be offline. Connect to the internet and try again."
        }
        if lower.contains("wrong password") || lower.contains("invalid credential")
            || lower.contains("user not found") || lower.contains("no user record") {
            return "That email and password didn't match. Check them or reset your password."
        }
        if lower.contains("already in use") || lower.contains("already exists") {
            return "An account with that email already exists. Switch to Sign in to continue."
        }
        if lower.contains("too many") || lower.contains("throttl") || lower.contains("rate") {
            return "Too many sign-in attempts. Wait a minute and try again."
        }
        if lower.contains("weak password") {
            return "Choose a password with at least 8 characters."
        }
        if lower.contains("invalid email") || lower.contains("badly formatted") {
            return "Enter an email address like name@example.com."
        }
        if lower.contains("disabled") {
            return "This account is currently disabled. Contact support for help."
        }

        return "Signing in didn't go through. Try again in a moment."
    }
}
