import CryptoKit
import Foundation
import Security

/// GitHub's releases/latest redirect, read the way engine/updates.zsh does: HTTPS
/// only, two seconds in all, and nothing downloaded for execution.
public enum ReleaseLookup {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) { completionHandler(nil) }
    }

    /// The newest release tag ("v2026.12.5"), or nil when the lookup failed.
    public static func latestTag(timeout: TimeInterval = 2, repo: String = ReleaseSource.repo) async -> String? {
        guard let url = URL(string: "\(repo)/releases/latest"), url.scheme == "https" else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let request = URLRequest(url: url)
        guard let (_, response) = try? await session.data(for: request, delegate: NoRedirect()),
              let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location")
        else { return nil }
        return AGVersion.tag(fromRedirect: location, repo: repo)
    }
}

/// Replaces the running app with a release that passed every check below. A
/// release is trusted only when all of these hold, in this order: the SHA-256 in
/// Agent-Guard-<V>.zip.sha256 matches the download; the archive holds
/// "Agent Guard.app"; that app's bundle ID and version are the expected ones and
/// the version is newer than the running one; and the app's code signature
/// satisfies the requirement for this app's Team ID (`requirement(teamID:)`).
public enum SelfUpdate {
    public enum Failure: Error, LocalizedError, Equatable {
        case invalidInput(String)
        case download(String)
        case checksumMismatch
        case badArchive(String)
        case notNewer
        case signature(String)
        case replace(String)

        public var errorDescription: String? {
            switch self {
            case .invalidInput(let m): "The update could not start: \(m)"
            case .download(let m): "The update could not be downloaded: \(m)"
            case .checksumMismatch: "The downloaded update does not match its checksum."
            case .badArchive(let m): "The downloaded update is not a valid app: \(m)"
            case .notNewer: "The downloaded update is not newer than this version."
            case .signature(let m): "The downloaded update is not signed by Agent Guard: \(m)"
            case .replace(let m): "The update could not be installed: \(m)"
            }
        }
    }

    public static let appName = "Agent Guard.app"
    public static let maxDownloadBytes = 300 * 1024 * 1024

    /// "1.2.3" or "v1.2.3" -> "1.2.3", or nil when it is not a release version.
    public static func bareVersion(_ text: String) -> String? {
        guard AGVersion.isValid(text) else { return nil }
        return text.hasPrefix("v") ? String(text.dropFirst()) : text
    }

    public static func assetURL(version: String, suffix: String, repo: String = ReleaseSource.repo) -> URL? {
        guard let v = bareVersion(version) else { return nil }
        return URL(string: "\(repo)/releases/download/v\(v)/Agent-Guard-\(v)\(suffix)")
    }

    public static func zipURL(version: String) -> URL? { assetURL(version: version, suffix: ".zip") }
    public static func checksumURL(version: String) -> URL? { assetURL(version: version, suffix: ".zip.sha256") }

    /// The code requirement a downloaded app must satisfy. nil unless the Team ID
    /// is ten capital letters or digits, so the text cannot carry other syntax.
    public static func requirement(teamID: String) -> String? {
        guard teamID.count == 10, teamID.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
        return "anchor apple generic and identifier \"\(AppPaths.bundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    /// The hash in `shasum -a 256` output ("<64 hex>  <name>"), lowercased.
    public static func parseChecksum(_ text: String) -> String? {
        guard let first = text.split(whereSeparator: \.isWhitespace).first, first.count == 64,
              first.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { return nil }
        return first.lowercased()
    }

    public static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Throws unless `app`'s signature is valid, strictly, and satisfies `requirement`.
    public static func verifySignature(of app: URL, requirement text: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure.signature("the app cannot be read")
        }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure.signature("the requirement is invalid")
        }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode))
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
        guard status == errSecSuccess else {
            let message = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "status \(status)"
            throw Failure.signature(message)
        }
    }

    private static func fetch(_ url: URL, maxBytes: Int, to file: URL? = nil) async throws -> (Data?, URL?) {
        guard url.scheme == "https" else { throw Failure.download("not an HTTPS address") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        do {
            if let file {
                let (temp, response) = try await URLSession.shared.download(for: request)
                try checkStatus(response)
                let size = (try FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? Int) ?? 0
                guard size <= maxBytes else { throw Failure.download("the file is too large") }
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: temp, to: file)
                return (nil, file)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            try checkStatus(response)
            guard data.count <= maxBytes else { throw Failure.download("the file is too large") }
            return (data, nil)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.download(error.localizedDescription)
        }
    }

    private static func checkStatus(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw Failure.download("the server answered with an error")
        }
    }

    /// Checks an unpacked app: its bundle ID, its version, and that it is newer than `current`.
    public static func validateUnpacked(_ app: URL, expectedVersion: String, current: String) throws {
        let plist = app.appending(path: "Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist) as? [String: Any] else { throw Failure.badArchive("no Info.plist") }
        guard info["CFBundleIdentifier"] as? String == AppPaths.bundleID else { throw Failure.badArchive("wrong bundle ID") }
        guard info["CFBundleShortVersionString"] as? String == expectedVersion else { throw Failure.badArchive("wrong version") }
        guard AGVersion.isOlder(current, than: expectedVersion) else { throw Failure.notNewer }
    }

    /// Downloads, verifies and swaps in `version`. The caller relaunches.
    public static func install(version: String, teamID: String, replacing bundle: URL, currentVersion: String) async throws {
        guard let version = bareVersion(version), let zip = zipURL(version: version), let sum = checksumURL(version: version) else {
            throw Failure.invalidInput("the version is not valid")
        }
        guard let requirement = requirement(teamID: teamID) else { throw Failure.invalidInput("the Team ID is not valid") }
        let fm = FileManager.default
        // A folder on the same volume as the app, so the final swap is one rename.
        let work: URL
        do {
            work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        } catch { throw Failure.replace(error.localizedDescription) }
        defer { try? fm.removeItem(at: work) }

        let (sumData, _) = try await fetch(sum, maxBytes: 4096)
        guard let expected = sumData.flatMap({ parseChecksum(String(decoding: $0, as: UTF8.self)) }) else {
            throw Failure.download("the checksum file is not valid")
        }
        let archive = work.appending(path: "Agent-Guard-\(version).zip")
        _ = try await fetch(zip, maxBytes: maxDownloadBytes, to: archive)
        guard try sha256Hex(of: archive) == expected else { throw Failure.checksumMismatch }

        let unpacked = work.appending(path: "unpacked", directoryHint: .isDirectory)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let ditto = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", archive.path, unpacked.path], timeout: 120)
        guard ditto.status == 0 else { throw Failure.badArchive("it could not be unpacked") }
        let app = unpacked.appending(path: appName, directoryHint: .isDirectory)
        guard fm.fileExists(atPath: app.path) else { throw Failure.badArchive("\(appName) is missing") }

        try validateUnpacked(app, expectedVersion: version, current: currentVersion)
        try verifySignature(of: app, requirement: requirement)

        do {
            _ = try fm.replaceItemAt(bundle, withItemAt: app, backupItemName: nil, options: [])
        } catch { throw Failure.replace(error.localizedDescription) }
    }
}
