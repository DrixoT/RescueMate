import AVFAudio
import Contacts
import CoreBluetooth
import CoreMotion
import Foundation
import Speech

struct LivePermissionsService: PermissionsService {
    let location: LiveLocationService
    let motion: LiveMotionService
    let notifications: LiveNotificationService
    let heartRate: LiveHeartRateService

    /// Reads OS state without initiating requests or creating a Bluetooth central.
    func status(of permission: Permission) async -> PermissionStatus {
        switch permission {
        case .location: Self.locationStatus(location.authorization)
        case .notifications: Self.notificationStatus(await notifications.access())
        case .motion: motionStatus()
        case .microphone:
            switch AVAudioApplication.shared.recordPermission {
            case .undetermined: .notDetermined
            case .denied: .denied
            case .granted: .granted
            @unknown default: .unavailable
            }
        case .speech: speechStatus()
        case .bluetooth: heartRate.permissionStatus
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .notDetermined: .notDetermined
            case .restricted, .denied: .denied
            case .authorized, .limited: .granted
            @unknown default: .unavailable
            }
        }
    }

    /// A prompt can follow only an explicit request while authorization is undetermined.
    func request(_ permission: Permission) async -> PermissionStatus {
        let existing = await status(of: permission)
        guard existing == .notDetermined else { return existing }
        switch permission {
        case .location:
            return Self.locationStatus(await location.requestAccess(always: false))
        case .notifications:
            return Self.notificationStatus(await notifications.requestAccess())
        case .motion:
            guard hasUsageString("NSMotionUsageDescription") else { return .unavailable }
            let activity = CMMotionActivityManager()
            let now = Date.now
            let completed = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
                activity.queryActivityStarting(from: now.addingTimeInterval(-60), to: now, to: .main) { _, error in
                    reply.resume(returning: error == nil)
                }
            }
            motion.refreshAuthorization()
            let observed = motionStatus()
            return !completed && observed == .notDetermined ? .unavailable : observed
        case .microphone:
            guard hasUsageString("NSMicrophoneUsageDescription") else { return .unavailable }
            _ = await AVAudioApplication.requestRecordPermission()
        case .speech:
            return await requestSpeech()
        case .bluetooth:
            return await heartRate.requestBluetoothPermission()
        case .contacts:
            guard hasUsageString("NSContactsUsageDescription") else { return .unavailable }
            do { _ = try await CNContactStore().requestAccess(for: .contacts) } catch {
                let observed = await status(of: .contacts)
                return observed == .notDetermined ? .unavailable : observed
            }
        }
        return await status(of: permission)
    }

    func speechStatus() -> PermissionStatus {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined: .notDetermined
        case .restricted, .denied: .denied
        case .authorized: .granted
        @unknown default: .unavailable
        }
    }

    func requestSpeech() async -> PermissionStatus {
        let existing = speechStatus()
        guard existing == .notDetermined else { return existing }
        guard hasUsageString("NSSpeechRecognitionUsageDescription") else { return .unavailable }
        await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable _ in reply.resume() }
        }
        return speechStatus()
    }

    private func hasUsageString(_ key: String) -> Bool {
        Bundle.main.object(forInfoDictionaryKey: key) != nil
    }

    private func motionStatus() -> PermissionStatus {
        guard CMMotionActivityManager.isActivityAvailable() else { return .unavailable }
        switch CMMotionActivityManager.authorizationStatus() {
        case .notDetermined: return .notDetermined
        case .restricted, .denied: return .denied
        case .authorized: return .granted
        @unknown default: return .unavailable
        }
    }

    private static func locationStatus(_ access: LocationAccess) -> PermissionStatus {
        switch access {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .whileUsing, .always: .granted
        }
    }

    private static func notificationStatus(_ access: NotificationAccess) -> PermissionStatus {
        switch access {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .allowed: .granted
        }
    }
}
