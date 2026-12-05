import Foundation

/// Puts a new app bundle where an old one is, and puts the old one back if
/// anything goes wrong. The old bundle is kept under a backup name beside the
/// destination until `check` has accepted the new one.
public enum BundleSwap {
    public struct Failure: Error, LocalizedError, Equatable {
        public var reason: String
        /// True when the previous bundle is back at its path (or there was none).
        public var restored: Bool
        public var backup: URL?

        public var errorDescription: String? {
            if restored { return "\(reason) The previous version is still in place." }
            if let backup { return "\(reason) The previous version could not be put back; it is at \(backup.path)." }
            return "\(reason) The previous version could not be put back."
        }
    }

    /// Replaces `destination` with `staged` (a bundle on the same volume).
    /// `check` runs on the bundle at `destination` after the swap; if it throws,
    /// or the swap itself fails, the original is restored and `Failure` is thrown.
    public static func replace(_ destination: URL, with staged: URL, check: (URL) throws -> Void = { _ in }) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else {
            do {
                try fm.moveItem(at: staged, to: destination)
                try check(destination)
            } catch {
                try? fm.removeItem(at: destination)
                throw Failure(reason: error.localizedDescription, restored: !fm.fileExists(atPath: destination.path), backup: nil)
            }
            return
        }
        let backupName = ".\(destination.deletingPathExtension().lastPathComponent).backup-\(UUID().uuidString).app"
        let backup = destination.deletingLastPathComponent().appending(path: backupName, directoryHint: .isDirectory)
        do {
            _ = try fm.replaceItemAt(destination, withItemAt: staged, backupItemName: backupName, options: [.withoutDeletingBackupItem])
            try check(destination)
        } catch {
            let restored = restore(destination, from: backup)
            throw Failure(reason: error.localizedDescription, restored: restored, backup: restored ? nil : backup)
        }
        try? fm.removeItem(at: backup)
    }

    /// Puts `backup` back at `destination` and confirms it is there. When the
    /// swap never got as far as making a backup, the original is still at
    /// `destination` and counts as restored.
    private static func restore(_ destination: URL, from backup: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backup.path) else { return fm.fileExists(atPath: destination.path) }
        do {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: backup, to: destination)
        } catch { return false }
        return fm.fileExists(atPath: destination.path) && !fm.fileExists(atPath: backup.path)
    }
}
