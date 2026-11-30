import FirebaseAppCheck
import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import FirebaseFunctions
import Foundation
import os
import RescueMateCore

/// Firebase runs only in a build that carries the owner's `GoogleService-Info.plist` (git-ignored, added
/// locally). Without it every cloud service stays `Unavailable…` and the app works on this phone alone.
enum FirebaseCloud {
    nonisolated static let log = Logger(subsystem: "com.drixot.rescuemate.ios", category: "cloud")

    /// Configures App Check, then Firebase, the first time it is read. `false` without the plist.
    static let isConfigured: Bool = {
        guard Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist") != nil else {
            #if DEBUG
            log.notice("Cloud is not configured: no GoogleService-Info.plist in this build.")
            #endif
            return false
        }
        // App Check before anything else touches Firebase. The debug provider exists only in Debug builds.
        #if DEBUG
        AppCheck.setAppCheckProviderFactory(AppCheckDebugProviderFactory())
        #else
        AppCheck.setAppCheckProviderFactory(AttestProviderFactory())
        #endif
        FirebaseApp.configure()
        let settings = Firestore.firestore().settings
        settings.cacheSettings = PersistentCacheSettings()
        Firestore.firestore().settings = settings
        return true
    }()

    /// The signed-in uid, or a transient error: an alert waits for sign-in rather than being refused.
    nonisolated static func uid() throws -> String {
        guard let uid = Auth.auth().currentUser?.uid else { throw NotReady.signedOut }
        return uid
    }

    /// Firestore values with timestamps turned into `Date`s, so Core can read them.
    nonisolated static func plain(_ fields: [String: Any]) -> [String: Any] {
        fields.mapValues(plain)
    }

    nonisolated private static func plain(_ value: Any) -> Any {
        switch value {
        case let timestamp as Timestamp: timestamp.dateValue()
        case let map as [String: Any]: plain(map)
        case let list as [Any]: list.map(plain)
        default: value
        }
    }

    /// A Firestore document's fields as JSON, then a Core model: Android writes the same shapes, and the Core
    /// decoders are lenient field by field. Timestamps become epoch milliseconds.
    nonisolated static func decode<T: Decodable>(_ type: T.Type, from fields: [String: Any]) throws -> T {
        let json = fields.compactMapValues(jsonValue)
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }

    nonisolated static func fields(_ value: some Encodable) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
    }

    nonisolated private static func jsonValue(_ value: Any) -> Any? {
        switch value {
        case let timestamp as Timestamp: (timestamp.dateValue().timeIntervalSince1970 * 1000).rounded()
        case let map as [String: Any]: map.compactMapValues(jsonValue)
        case let list as [Any]: list.compactMap(jsonValue)
        case is String, is NSNumber, is NSNull: value
        default: nil // Geo points and references: nothing the app reads.
        }
    }
}

/// App Attest where the device supports it, DeviceCheck where it does not (older devices).
nonisolated final class AttestProviderFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> (any AppCheckProvider)? {
        AppAttestProvider(app: app) ?? DeviceCheckProvider(app: app)
    }
}

/// Transient: the call was not sent because the app is not ready to make it yet.
enum NotReady: LocalizedError {
    case signedOut, appCheck, timedOut
    /// Signed in as another account than the one the call belongs to: it waits for that account.
    case otherAccount

    var errorDescription: String? {
        switch self {
        case .signedOut: "Not signed in yet."
        case .appCheck: "This app couldn't be verified yet."
        case .timedOut: "The server took too long to answer."
        case .otherAccount: "Waiting for the account this emergency belongs to."
        }
    }
}

/// The callable functions in `functions/`, with the contract's error handling: a permanent refusal becomes
/// `AlertDispatchError.refused`, anything else stays a transient error to retry with the same id.
nonisolated struct Backend: Sendable {
    private let functions = Functions.functions(region: "us-central1")

    /// `sendsAs` is asked about the signed-in uid just before the call goes out; `false` makes it the transient
    /// `NotReady.otherAccount`, so work that belongs to one account never runs as another.
    func call<Request: Encodable & Sendable, Response: Decodable & Sendable>(
        _ name: String, _ request: Request, timeout: TimeInterval = 20,
        sendsAs: @Sendable (String) -> Bool = { _ in true }
    ) async throws -> Response {
        _ = try FirebaseCloud.uid()
        // Without a token the server refuses with "app-check", which the contract calls permanent. When
        // the token could not even be fetched here, that refusal only means "not ready yet".
        let hasAppCheckToken = (try? await AppCheck.appCheck().token(forcingRefresh: false)) != nil
        // Checked after the wait for the token: the account can change meanwhile.
        guard sendsAs(try FirebaseCloud.uid()) else { throw NotReady.otherAccount }
        var callable: Callable<Request, Response> = functions.httpsCallable(name)
        callable.timeoutInterval = timeout
        do {
            return try await callable.call(request)
        } catch {
            let ns = error as NSError
            guard ns.domain == FunctionsErrorDomain else { throw error }
            let reason = (ns.userInfo[FunctionsErrorDetailsKey] as? [String: Any])?["reason"] as? String
            if reason == "app-check" && (!hasAppCheckToken || Refusal.appCheckIsTransient(for: name)) {
                // The cached token may have gone stale: an emergency fetches a fresh one and tries again.
                if hasAppCheckToken { _ = try? await AppCheck.appCheck().token(forcingRefresh: true) }
                throw NotReady.appCheck
            }
            guard let refusal = Refusal(reason: reason, message: ns.localizedDescription) else { throw error }
            FirebaseCloud.log.error("\(name, privacy: .public) refused: \(refusal.code, privacy: .public)")
            throw AlertDispatchError.refused(code: refusal.code, message: refusal.message)
        }
    }
}

/// `{}` for callables that take no arguments, and a reply whose fields the app does not need.
nonisolated struct Empty: Codable, Sendable {}

/// Runs `work`, or throws `NotReady.timedOut` after `seconds`, even when `work` never returns (`withDeadline`).
/// For Firestore writes, which wait for the server while offline instead of failing: a write abandoned at the
/// deadline may still land later.
nonisolated func withTimeout<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T)
    async throws -> T {
    try await withDeadline(seconds: seconds, orThrow: NotReady.timedOut, work)
}
