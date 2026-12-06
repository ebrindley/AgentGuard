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
        /// The native app (`AGNativeApp`), not the older AppleScript app.
        public var native: Bool
        public var bundleID: String?

        public init(version: String?, adHoc: Bool, teamID: String?, native: Bool = true, bundleID: String? = AppPaths.bundleID) {
            self.version = version
            self.adHoc = adHoc
            self.teamID = teamID
            self.native = native
            self.bundleID = bundleID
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
            return Facts(version: version, adHoc: adHoc, teamID: team, native: info?["AGNativeApp"] as? Bool == true,
                         bundleID: info?["CFBundleIdentifier"] as? String)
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

    /// True for an app bundle that is not a copy in /Applications or ~/Applications.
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

/// Keeps one installed copy. A release build that runs from /Applications or
/// ~/Applications looks at the other folder: a newer copy signed by the same team
/// runs instead, and any other bundle with the app's bundle ID there (an older
/// copy, the older AppleScript app, a development build) goes to the Trash.
public enum AppCopies {
    public enum Plan: Equatable {
        /// This copy stays; these go to the Trash.
        case keep(remove: [URL])
        /// This installed copy is newer and runs instead.
        case switchTo(URL)
    }

    /// `others` are the bundles in the other locations. A tie in version goes to
    /// `preferred`, then to the running copy.
    public static func plan(running: URL, facts: AppMover.Facts, others: [(url: URL, facts: AppMover.Facts)], preferred: URL) -> Plan {
        func rivals(_ f: AppMover.Facts) -> Bool { f.native && f.developerSigned && f.teamID == facts.teamID && f.version != nil }
        var best = (url: running, facts: facts)
        for other in others where rivals(other.facts) {
            guard let new = other.facts.version, let old = best.facts.version else { continue }
            if AGVersion.isOlder(old, than: new) || (!AGVersion.isOlder(new, than: old) && other.url == preferred) {
                best = other
            }
        }
        if best.url != running { return .switchTo(best.url) }
        // An unrelated app that happens to have the name is not ours to remove.
        return .keep(remove: others.filter { $0.facts.bundleID == AppPaths.bundleID }.map(\.url))
    }

    /// The bundles at the other install locations, without following links: a link
    /// there is left alone.
    public static func others(than running: URL, paths: AppPaths) -> [(url: URL, facts: AppMover.Facts)] {
        let here = running.resolvingSymlinksInPath().standardizedFileURL.path
        return paths.appLocations.compactMap { url in
            guard url.resolvingSymlinksInPath().standardizedFileURL.path != here,
                  BundleSwap.isPresent(url), !BundleSwap.isLink(url) else { return nil }
            return (url, AppMover.Facts.read(url))
        }
    }

    /// Moves each bundle to the Trash; returns the ones that could not be moved.
    public static func trash(_ urls: [URL]) -> [URL] {
        urls.filter { url in
            guard !BundleSwap.isLink(url) else { return true }
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); return false }
            catch { return true }
        }
    }

    /// Where a translocated bundle really is (macOS runs a quarantined app from a
    /// private read-only copy); the URL itself otherwise.
    public static func originalURL(of bundle: URL) -> URL {
        typealias IsTranslocated = @convention(c) (CFURL, UnsafeMutablePointer<DarwinBoolean>, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> DarwinBoolean
        typealias Original = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY) else { return bundle }
        defer { dlclose(security) }
        guard let isSym = dlsym(security, "SecTranslocateIsTranslocatedURL"),
              let origSym = dlsym(security, "SecTranslocateCreateOriginalPathForURL") else { return bundle }
        var translocated: DarwinBoolean = false
        guard unsafeBitCast(isSym, to: IsTranslocated.self)(bundle as CFURL, &translocated, nil).boolValue, translocated.boolValue,
              let original = unsafeBitCast(origSym, to: Original.self)(bundle as CFURL, nil)?.takeRetainedValue() else { return bundle }
        return original as URL
    }

    /// True when the bundle is on a disk image or another volume that cannot
    /// lose it, so it is ejected rather than moved to the Trash.
    public static func onOtherVolume(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix("/Volumes/")
    }
}
