import Foundation

public enum LocalStoreError: Error, Equatable, Sendable {
    /// The saved file could not be read. It was moved to `movedTo`, untouched, and nothing replaced it.
    case unreadable(movedTo: URL)
    case writeFailed(String)
}

/// The one file that holds everything the app keeps on the device (`AppSnapshot`, JSON).
///
/// Encryption at rest is iOS Data Protection: the file is written with
/// `completeUntilFirstUserAuthentication`, so an alert can still read it while the phone is locked after the
/// first unlock. It is included in device backups so the profile and circle come back on a new phone.
/// Writes are atomic. A file that cannot be decoded is moved aside and reported, never overwritten.
public actor LocalStore {
    public nonisolated let fileURL: URL
    /// Set when an unreadable file could not be moved aside; saving would destroy it.
    private var isBlocked = false

    public init(directory: URL) {
        fileURL = directory.appending(path: "rescuemate.json")
    }

    /// The store in Application Support.
    public static func applicationSupport() throws -> LocalStore {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        return LocalStore(directory: directory)
    }

    /// The saved snapshot, or `nil` when nothing has been saved yet.
    public func load() throws(LocalStoreError) -> AppSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else {
            if FileManager.default.fileExists(atPath: fileURL.path) { throw moveAside() }
            return nil
        }
        do {
            return try Self.decoder.decode(AppSnapshot.self, from: data)
        } catch {
            throw moveAside()
        }
    }

    public func save(_ snapshot: AppSnapshot) throws(LocalStoreError) {
        guard !isBlocked else { throw .writeFailed("Saving is paused so the unreadable saved data is not lost.") }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try Self.encoder.encode(snapshot)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = false
            var url = fileURL
            try url.setResourceValues(values)
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
    }

    private func moveAside() -> LocalStoreError {
        let stamp = Int(Date().timeIntervalSince1970)
        let aside = fileURL.deletingPathExtension().appendingPathExtension("unreadable-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: aside)
            return .unreadable(movedTo: aside)
        } catch {
            // Could not move it: leave it where it is and refuse to save rather than overwrite it.
            isBlocked = true
            return .writeFailed("The saved data could not be read or moved: \(error.localizedDescription)")
        }
    }

    // Default date coding (seconds as a Double) keeps sub-second deadlines exact across a save.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder = JSONDecoder()
}
