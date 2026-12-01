import CoreLocation
import Foundation
import RescueMateCore
import UIKit

/// The manager and its delegate run on the main run loop.
final class LiveLocationService: NSObject, LocationService, @preconcurrency CLLocationManagerDelegate {
    private struct FixRequest {
        let reply: CheckedContinuation<Coordinate, any Error>
        let timeout: Task<Void, Never>
    }

    private let manager = CLLocationManager()
    private let accessUpdates = LiveStreams<LocationAccess>()
    private let precisionUpdates = LiveStreams<CLAccuracyAuthorization?>()
    private let fixes = LiveStreams<Coordinate>()
    private let errors = LiveStreams<LiveServiceError>()
    private var requests: [UUID: FixRequest] = [:]
    private var candidates: [Coordinate] = []
    private var lastUpdate: Coordinate?
    private var tracking = false
    private var updating = false
    private var authorizationRequest: Task<LocationAccess, Never>?
    private var attemptedAlwaysUpgrade = false
    private let backgroundMode = (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?
        .contains("location") == true

    override init() {
        super.init()
        manager.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(reconcileUpdates),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    var authorization: LocationAccess {
        switch manager.authorizationStatus {
        case .notDetermined: .notDetermined
        case .authorizedWhenInUse: .whileUsing
        case .authorizedAlways: .always
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    private var hasAccess: Bool { authorization == .whileUsing || authorization == .always }

    /// Authorization observers stay open through Settings changes without starting GPS.
    func access() -> AsyncStream<LocationAccess> { accessUpdates.stream(initial: authorization) }

    /// Reports Precise Location changes, clearing the value if authorization is lost.
    func precision() -> AsyncStream<CLAccuracyAuthorization?> {
        precisionUpdates.stream(initial: .some(hasAccess ? manager.accuracyAuthorization : nil))
    }

    func isPrecise() -> AsyncStream<Bool> {
        let updates = precision()
        return AsyncStream { continuation in
            let task = Task {
                for await accuracy in updates { continuation.yield(accuracy != .reducedAccuracy) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func requestAccess(always: Bool) async -> LocationAccess {
        if let authorizationRequest { return await authorizationRequest.value }
        guard UIApplication.shared.applicationState == .active else { return authorization }
        let before = authorization
        switch before {
        case .notDetermined:
            guard Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") != nil else {
                return before
            }
        case .whileUsing:
            guard always, !attemptedAlwaysUpgrade,
                  Bundle.main.object(forInfoDictionaryKey: "NSLocationAlwaysAndWhenInUseUsageDescription") != nil else {
                return before
            }
            attemptedAlwaysUpgrade = true
        case .always, .denied:
            return before
        }

        let updates = access()
        let request = Task {
            let observation = Task {
                for await status in updates where status != before { return }
            }
            let timeout = Task {
                // Keeping while-in-use or having Allow Once may produce no delegate callback.
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                observation.cancel()
            }
            await observation.value
            timeout.cancel()
            return authorization
        }
        authorizationRequest = request
        if before == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else {
            manager.requestAlwaysAuthorization()
        }
        let status = await request.value
        authorizationRequest = nil
        return status
    }

    /// Runs GPS for up to 10 seconds. A fresh fix within 50 m can complete early.
    /// Otherwise returns the most accurate fix still within the 30-second freshness bound.
    func currentLocation() async throws -> Coordinate {
        try Task.checkCancellation()
        guard hasAccess else { throw LiveServiceError.locationAccess }
        guard updating || canStartUpdates else { throw LiveServiceError.locationNeedsForeground }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                if let cached = manager.location { record([Self.coordinate(cached)], now: .now) }
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    self?.finishFix(id)
                }
                requests[id] = FixRequest(reply: reply, timeout: timeout)
                if let best = bestFix(at: .now, maximumAge: 5), best.accuracy <= 50 {
                    finish(id, with: .success(best))
                }
                reconcileUpdates()
            }
        } onCancel: {
            Task { @MainActor in self.finish(id, with: .failure(CancellationError())) }
        }
    }

    /// Each listener retains foreground updates; cancellation releases its demand.
    /// A live emergency retains background updates independently of the listeners.
    func locations() -> AsyncStream<Coordinate> {
        let recent = hasAccess ? lastUpdate.flatMap { Self.isValid($0, now: .now) ? $0 : nil } : nil
        let stream = fixes.stream(initial: recent) { [weak self] in self?.reconcileUpdates() }
        reconcileUpdates()
        return stream
    }

    func setEmergencyTracking(_ isOn: Bool) {
        guard tracking != isOn else { return }
        tracking = isOn
        if tracking && !hasAccess {
            errors.send(.locationAccess)
        } else if tracking && !backgroundMode {
            errors.send(.locationBackgroundUnavailable)
        } else if tracking && !updating && !canStartUpdates {
            errors.send(.locationNeedsForeground)
        }
        reconcileUpdates()
    }

    func trackingFailures() -> AsyncStream<LiveServiceError> { errors.stream() }

    private var canStartUpdates: Bool {
        authorization == .always || UIApplication.shared.applicationState != .background
    }

    @objc private func reconcileUpdates() {
        if requests.isEmpty { candidates.removeAll() }
        let shouldUpdate = hasAccess && (updating || canStartUpdates)
            && (tracking || fixes.hasListeners || !requests.isEmpty)
        manager.allowsBackgroundLocationUpdates = shouldUpdate && tracking && backgroundMode
        manager.showsBackgroundLocationIndicator = shouldUpdate && tracking && backgroundMode
        manager.pausesLocationUpdatesAutomatically = !tracking
        manager.desiredAccuracy = tracking || !requests.isEmpty
            ? kCLLocationAccuracyBest : kCLLocationAccuracyNearestTenMeters
        guard shouldUpdate != updating else { return }
        updating = shouldUpdate
        if shouldUpdate {
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
            lastUpdate = nil
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        accessUpdates.send(authorization)
        precisionUpdates.send(hasAccess ? manager.accuracyAuthorization : nil)
        if !hasAccess {
            attemptedAlwaysUpgrade = false
            if tracking || fixes.hasListeners { errors.send(.locationAccess) }
            for id in Array(requests.keys) { finish(id, with: .failure(LiveServiceError.locationAccess)) }
        }
        reconcileUpdates()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard updating, hasAccess else { return }
        let now = Date.now
        let valid = locations.map(Self.coordinate).filter { Self.isValid($0, now: now) }
        if let newest = valid.max(by: { $0.timestamp < $1.timestamp }),
           lastUpdate.map({ !Self.isValid($0, now: now) || newest.timestamp > $0.timestamp }) ?? true {
            lastUpdate = newest
            fixes.send(newest)
        }
        guard !requests.isEmpty else { return }
        record(valid, now: now)
        if let best = bestFix(at: now, maximumAge: 5), best.accuracy <= 50 {
            for id in Array(requests.keys) { finish(id, with: .success(best)) }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        if (error as? CLError)?.code == .locationUnknown { return }
        let failure: LiveServiceError = (error as? CLError)?.code == .denied ? .locationAccess : .locationUnavailable
        if tracking || fixes.hasListeners { errors.send(failure) }
        for id in Array(requests.keys) { finish(id, with: .failure(failure)) }
        reconcileUpdates()
    }

    private func record(_ fixes: [Coordinate], now: Date) {
        candidates.removeAll { !Self.isValid($0, now: now) }
        candidates.append(contentsOf: fixes.filter { Self.isValid($0, now: now) })
    }

    private func bestFix(at now: Date, maximumAge: TimeInterval = 30) -> Coordinate? {
        candidates.filter { Self.isValid($0, now: now, maximumAge: maximumAge) }.min {
            if $0.accuracy == $1.accuracy { return $0.timestamp > $1.timestamp }
            return $0.accuracy < $1.accuracy
        }
    }

    private func finishFix(_ id: UUID) {
        guard hasAccess else {
            finish(id, with: .failure(LiveServiceError.locationAccess))
            return
        }
        if let best = bestFix(at: .now) {
            finish(id, with: .success(best))
        } else {
            finish(id, with: .failure(LiveServiceError.locationTimedOut))
        }
    }

    private func finish(_ id: UUID, with result: Result<Coordinate, any Error>) {
        guard let request = requests.removeValue(forKey: id) else { return }
        request.timeout.cancel()
        request.reply.resume(with: result)
        reconcileUpdates()
    }

    private static func coordinate(_ location: CLLocation) -> Coordinate {
        Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
                   accuracy: location.horizontalAccuracy, timestamp: location.timestamp)
    }

    private static func isValid(_ fix: Coordinate, now: Date, maximumAge: TimeInterval = 30) -> Bool {
        let age = now.timeIntervalSince(fix.timestamp)
        return (0...maximumAge).contains(age) && fix.accuracy.isFinite && fix.accuracy >= 0
            && (-90...90).contains(fix.latitude) && (-180...180).contains(fix.longitude)
            && (fix.latitude != 0 || fix.longitude != 0)
    }

    #if DEBUG
    static func checkFixValidity() {
        let now = Date(timeIntervalSince1970: 100)
        var fix = Coordinate(latitude: 0, longitude: 12, accuracy: 10, timestamp: now.addingTimeInterval(-30))
        precondition(isValid(fix, now: now))
        fix.timestamp = now.addingTimeInterval(-31)
        precondition(!isValid(fix, now: now))
        fix.timestamp = now.addingTimeInterval(1)
        precondition(!isValid(fix, now: now))
        fix.timestamp = now
        fix.accuracy = -1
        precondition(!isValid(fix, now: now))
        fix.accuracy = .infinity
        precondition(!isValid(fix, now: now))
        fix.accuracy = 10
        fix.longitude = 0
        precondition(!isValid(fix, now: now))
        fix.latitude = 91
        precondition(!isValid(fix, now: now))
    }
    #endif
}
