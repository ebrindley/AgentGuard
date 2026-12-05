import Foundation

/// Puts a copy of the app in ~/Applications. The release DMG holds only the app,
/// so this is the install path. It copies and never moves, because the source may
/// be a read-only disk image or an App Translocation mount.
public enum AppMover {
    public enum Failure: Error, LocalizedError, Equatable {
        case copy(String)
        case verify(String)
        case replace(String)

        public var errorDescription: String? {
            switch self {
            case .copy(let m): "Agent Guard could not be copied: \(m)"
            case .verify(let m): "The copy of Agent Guard did not pass its signature check: \(m)"
            case .replace(let m): "Agent Guard could not be put in place: \(m)"
            }
        }
    }

    /// True for an app bundle that is not the copy in ~/Applications.
    public static func shouldOffer(bundle: URL, paths: AppPaths) -> Bool {
        bundle.pathExtension == "app" && !paths.isInstalledLocation(bundle)
    }

    /// Copies `source` to `destination`, replacing what is there. Quarantine is
    /// removed from the copy (the running app has already been opened by the
    /// user) so it is not translocated again, and the copy must pass
    /// `codesign --verify --strict` before it replaces anything.
    public static func install(from source: URL, to destination: URL) async throws {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        do { try fm.createDirectory(at: parent, withIntermediateDirectories: true) }
        catch { throw Failure.copy(error.localizedDescription) }
        let staged = parent.appending(path: ".Agent Guard.\(UUID().uuidString).app", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staged) }
        do { try fm.copyItem(at: source, to: staged) }
        catch { throw Failure.copy(error.localizedDescription) }

        _ = try? await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/xattr"), ["-dr", "com.apple.quarantine", staged.path], timeout: 60)
        let check = try await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--strict", staged.path], timeout: 60)
        guard check.status == 0 else {
            throw Failure.verify(check.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        do {
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staged, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: staged, to: destination)
            }
        } catch { throw Failure.replace(error.localizedDescription) }
    }
}
