import CoreMotion
import Foundation
import RescueMateCore
import Synchronization
import UIKit

final class LiveMotionService: MotionService {
    private nonisolated struct Delivery {
        var listeners: [UUID: AsyncStream<AccelerationSample>.Continuation] = [:]
        var run: UUID?
        var lastTime: TimeInterval?
    }

    private let manager = CMMotionManager()
    private let delivery = Mutex(Delivery())
    private let errors = LiveStreams<LiveServiceError>()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "RescueMate accelerometer"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var activeObserver: (any NSObjectProtocol)?

    var isAvailable: Bool { manager.isAccelerometerAvailable }

    /// The first subscriber starts the sensor and the last cancellation stops it.
    /// The queue converts and delivers samples in order. A slow consumer drops old samples.
    func accelerations() -> AsyncStream<AccelerationSample> {
        let (stream, continuation) = AsyncStream<AccelerationSample>.makeStream(bufferingPolicy: .bufferingNewest(25))
        guard isAvailable else {
            errors.send(.motionUnavailable)
            continuation.finish()
            return stream
        }
        let id = UUID()
        delivery.withLock { $0.listeners[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.removeListener(id) }
        }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAuthorization() }
            }
        }
        refreshAuthorization()
        return stream
    }

    /// Observes sensor failures without starting the sensor. The samples protocol has no error channel.
    func failures() -> AsyncStream<LiveServiceError> { errors.stream() }

    private func removeListener(_ id: UUID) {
        let empty = delivery.withLock {
            $0.listeners.removeValue(forKey: id)
            return $0.listeners.isEmpty
        }
        if empty, let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
        refreshAuthorization()
    }

    func refreshAuthorization() {
        let authorization = CMMotionActivityManager.authorizationStatus()
        let canRun = isAvailable && authorization == .authorized
        let hasListeners = delivery.withLock { !$0.listeners.isEmpty }
        guard canRun, hasListeners else {
            delivery.withLock { $0.run = nil }
            if manager.isAccelerometerActive { manager.stopAccelerometerUpdates() }
            if hasListeners, authorization == .denied || authorization == .restricted {
                errors.send(.motionDenied)
            }
            return
        }
        guard !manager.isAccelerometerActive else { return }
        let run = UUID()
        delivery.withLock {
            $0.run = run
            $0.lastTime = nil
        }
        manager.accelerometerUpdateInterval = 1.0 / 50
        manager.startAccelerometerUpdates(to: queue, withHandler: makeHandler(run: run))
    }

    private nonisolated func makeHandler(run: UUID) -> CMAccelerometerHandler {
        { [weak self] reading, error in
            guard let self else { return }
            if error != nil {
                Task { @MainActor in self.endFailedRun(run) }
                return
            }
            guard let reading else { return }
            let a = reading.acceleration
            guard let sample = Self.sample(x: a.x, y: a.y, z: a.z, time: reading.timestamp) else { return }
            self.delivery.withLock {
                guard $0.run == run, $0.lastTime.map({ sample.time > $0 }) ?? true else { return }
                $0.lastTime = sample.time
                for listener in $0.listeners.values { listener.yield(sample) }
            }
        }
    }

    private func endFailedRun(_ run: UUID) {
        let failed = delivery.withLock {
            guard $0.run == run else { return false }
            $0.run = nil
            return true
        }
        guard failed else { return }
        manager.stopAccelerometerUpdates()
        errors.send(.motionUnavailable)
    }

    private nonisolated static func sample(x: Double, y: Double, z: Double, time: TimeInterval)
        -> AccelerationSample? {
        guard x.isFinite, y.isFinite, z.isFinite, time.isFinite, time >= 0 else { return nil }
        return AccelerationSample(x: x * FallDetector.gravity, y: y * FallDetector.gravity,
                                  z: z * FallDetector.gravity, time: time)
    }

    #if DEBUG
    static func checkConversion() {
        let sample = sample(x: 0, y: -1, z: 2, time: 17)
        precondition(sample == AccelerationSample(x: 0, y: -9.80665, z: 19.6133, time: 17))
        precondition(Self.sample(x: .nan, y: 0, z: 1, time: 17) == nil)
        precondition(Self.sample(x: 0, y: 0, z: 1, time: -1) == nil)
    }
    #endif
}
