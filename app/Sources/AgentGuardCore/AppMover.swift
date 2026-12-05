import Foundation
import Security

/// Puts a copy of the app in ~/Applications. The release DMG holds only the app,
/// so this is the install path. It copies and never moves, because the source may
/// be a read-only disk image or an App Translocation mount.
public enum AppMover {
    public enum Failure: Error, LocalizedError, Equatable {
        case copy(String)
        case verify(String)
        case replace(String)
        case refused(Refusal)

        public var errorDescription: String? {
            switch self {
            case .copy(let m): "Agent Guard could not be copied: \(m)"
            case .verify(let m): "The copy of Agent Guard did not pass its signature check: \(m)"
            case .replace(let m): "Agent Guard could not be put in place: \(m)"
            case .refused(let r): r.message
            }
        }
    }

    /// Why an installed copy is left alone.
    public enum Refusal: Sendable, Equatable {
        case newerInstalled(String)
        case developerIDInstalled

        public var message: String {
            switch self {
            case .newerInstalled(let v): "Version \(v) of Agent Guard is already in your Applications folder, and it is newer than this one."
            case .developerIDInstalled: "The Agent Guard in your Applications folder is signed by its developer, and this copy is not."
            }
        }
    }

    /// What decides whether one copy may replace another.
    public struct Facts: Sendable, Equatable {
        public var version: String?
        public var adHoc: Bool
        public var teamID: String?

        public init(version: String?, adHoc: Bool, teamID: String?) {
            self.version = version
            self.adHoc = adHoc
            self.teamID = teamID
        }

        public var developerSigned: Bool { teamID != nil && !adHoc }

        public static func read(_ bundle: URL) -> Facts {
            let info = NSDictionary(contentsOf: bundle.appending(path: "Contents/Info.plist")) as? [String: Any]
            let version = info?["CFBundleShortVersionString"] as? String
            var adHoc = false
            var team: String?
            var code: SecStaticCode?
            if SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code {
                var signing: CFDictionary?
                let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
                if SecCodeCopySigningInformation(code, flags, &signing) == errSecSuccess, let dict = signing as? [String: Any] {
                    if let raw = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value {
                        adHoc = raw & SecCodeSignatureFlags.adhoc.rawValue != 0
                    }
                    team = dict[kSecCodeInfoTeamIdentifier as String] as? String
                }
            }
            return Facts(version: version, adHoc: adHoc, teamID: team)
        }
    }

    /// A copy never replaces a newer one, and an ad hoc copy never replaces one
    /// signed with a Developer ID.
    public static func refusal(source: Facts, installed: Facts) -> Refusal? {
        if let new = source.version, let old = installed.version, AGVersion.isOlder(new, than: old) {
            return .newerInstalled(old)
        }
        if installed.developerSigned, source.adHoc { return .developerIDInstalled }
        return nil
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
        if BundleSwap.isLink(destination) {
            throw Failure.replace("\(destination.lastPathComponent) is a link, and Agent Guard does not replace links.")
        }
        if BundleSwap.isPresent(destination),
           let refusal = refusal(source: Facts.read(source), installed: Facts.read(destination)) {
            throw Failure.refused(refusal)
        }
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
        do { try BundleSwap.replace(destination, with: staged) }
        catch { throw Failure.replace(error.localizedDescription) }
    }
}
