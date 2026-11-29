import Foundation

public enum LocalStoreError: Error, Equatable, Sendable {
    /// The saved file could not be decoded. It was moved to `movedTo`, untouched, and nothing replaced it.
    case unreadable(movedTo: URL)
    /// The file exists but cannot be opened now, typically before the first unlock after a restart.
    /// It is left alone and saving is paused until a later `load()` succeeds.
    case inaccessible(String)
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
    /// Set while the saved file exists but has not been read; saving would destroy it.
    private var isBlocked = false

    public init(directory: URL) {
        fileURL = directory.appending(path: "rescuemate.json")
    }

    /// The saved snapshot, or `nil` when nothing has been saved yet.
    public func load() throws(LocalStoreError) -> AppSnapshot? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            isBlocked = false
            return nil
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            isBlocked = true
            throw .inaccessible(error.localizedDescription)
        }
        do {
            let snapshot = try Self.decoder.decode(AppSnapshot.self, from: data)
            isBlocked = false
            return snapshot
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

    /// Forgets everything this store holds: the snapshot and every unreadable copy set aside, which still hold
    /// a person's profile and medical details. For signing out and deleting the account.
    public func erase() throws(LocalStoreError) {
        let folder = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        do {
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            } catch CocoaError.fileReadNoSuchFile {
                names = [] // Nothing was ever saved here. Any other failure means the copies may still be there.
            }
            for name in names where name == fileURL.lastPathComponent
                || (name.hasPrefix("\(stem).unreadable-") && name.hasSuffix(".json")) {
                try FileManager.default.removeItem(at: folder.appending(path: name))
            }
            isBlocked = false
        } catch {
            throw .writeFailed(error.localizedDescription)
        }
    }

    private func moveAside() -> LocalStoreError {
        let stamp = Int(Date().timeIntervalSince1970)
        let aside = fileURL.deletingPathExtension().appendingPathExtension("unreadable-\(stamp).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: aside)
            isBlocked = false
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
