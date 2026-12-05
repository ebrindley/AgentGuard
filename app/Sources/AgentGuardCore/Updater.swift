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
    /// The archive is about 20 MB; anything near these numbers is not a release.
    public static let maxDownloadBytes: Int64 = 200 * 1024 * 1024
    public static let maxChecksumBytes: Int64 = 4096

    public struct ExtractionLimits: Sendable, Equatable {
        public var maxBytes: Int64
        public var maxEntries: Int
        public init(maxBytes: Int64, maxEntries: Int) {
            self.maxBytes = maxBytes
            self.maxEntries = maxEntries
        }
        public static let standard = ExtractionLimits(maxBytes: 600 * 1024 * 1024, maxEntries: 20_000)
    }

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

    /// Downloads `url` to `file`, stopping the transfer as soon as it passes
    /// `maxBytes` (the size is enforced while the bytes arrive, not after).
    static func download(_ url: URL, to file: URL, maxBytes: Int64) async throws {
        guard url.scheme == "https" else { throw Failure.download("not an HTTPS address") }
        let delegate = CappedDownload(limit: maxBytes, destination: file)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.start(session.downloadTask(with: request), continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    /// Throws unless the volume holding `directory` has `bytes` free.
    static func requireFreeSpace(at directory: URL, bytes: Int64) throws {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage, free < bytes {
            throw Failure.download("there is not enough free space")
        }
    }

    /// Total size and entry count under `directory`, counting up to `limits` only.
    static func measure(_ directory: URL, limits: ExtractionLimits) -> (bytes: Int64, entries: Int, over: Bool) {
        var bytes: Int64 = 0
        var entries = 0
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return (0, 0, false) }
        for case let item as URL in walker {
            entries += 1
            let values = try? item.resourceValues(forKeys: Set(keys))
            bytes += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
            if bytes > limits.maxBytes || entries > limits.maxEntries { return (bytes, entries, true) }
        }
        return (bytes, entries, false)
    }

    /// Entry count and total uncompressed size from the last line of
    /// `zipinfo -t`: "12 files, 3456 bytes uncompressed, 789 bytes compressed:  77.2%".
    static func parseZipSummary(_ output: String) -> (entries: Int, bytes: Int64)? {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.contains("bytes uncompressed") }) else { return nil }
        let words = line.split(separator: " ").map(String.init)
        guard let files = words.firstIndex(where: { $0.hasPrefix("file") }), files >= 1, let entries = Int(words[files - 1]),
              let marker = words.firstIndex(of: "bytes"), marker >= 1, let bytes = Int64(words[marker - 1].replacingOccurrences(of: ",", with: ""))
        else { return nil }
        return (entries, bytes)
    }

    /// The environment for the archive tools: nothing inherited, so ZIPINFO,
    /// ZIPINFOOPT and the like cannot change what they print or do.
    static let archiveToolEnvironment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]

    /// Reads the ZIP's central directory (nothing is extracted) and refuses an
    /// archive whose entry count or uncompressed size is over `limits`.
    static func preflight(_ archive: URL, limits: ExtractionLimits) async throws {
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zipinfo"), ["-t", archive.path],
            environment: archiveToolEnvironment, inheritEnvironment: false, timeout: 30)
        guard result.status == 0, let summary = parseZipSummary(result.stdout) else {
            throw Failure.badArchive("its contents could not be read")
        }
        guard summary.entries <= limits.maxEntries, summary.bytes <= limits.maxBytes else {
            throw Failure.badArchive("it is too large when unpacked")
        }
    }

    /// Expands `archive` into `directory`. The central directory is checked
    /// first; ditto then runs while the folder is watched, as a backstop for an
    /// archive whose directory understates what it holds.
    static func unpack(_ archive: URL, into directory: URL, limits: ExtractionLimits = .standard) async throws {
        try await preflight(archive, limits: limits)
        let tooBig = Failure.badArchive("it is too large when unpacked")
        let ok = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                let result = try await ProcessRunner.run(
                    URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", archive.path, directory.path],
                    environment: archiveToolEnvironment, inheritEnvironment: false, timeout: 300)
                return result.status == 0
            }
            group.addTask {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    if measure(directory, limits: limits).over { throw tooBig }
                }
                return true
            }
            let first = try await group.next() ?? false
            group.cancelAll()
            return first
        }
        guard ok else { throw Failure.badArchive("it could not be unpacked") }
        guard !measure(directory, limits: limits).over else { throw tooBig }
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

        // Room for the archive and what it expands to, before anything is fetched.
        try requireFreeSpace(at: work, bytes: maxDownloadBytes + ExtractionLimits.standard.maxBytes)
        let sumFile = work.appending(path: "checksum.txt")
        try await download(sum, to: sumFile, maxBytes: maxChecksumBytes)
        guard let expected = (try? Data(contentsOf: sumFile)).flatMap({ parseChecksum(String(decoding: $0, as: UTF8.self)) }) else {
            throw Failure.download("the checksum file is not valid")
        }
        let archive = work.appending(path: "Agent-Guard-\(version).zip")
        try await download(zip, to: archive, maxBytes: maxDownloadBytes)
        guard try sha256Hex(of: archive) == expected else { throw Failure.checksumMismatch }

        let unpacked = work.appending(path: "unpacked", directoryHint: .isDirectory)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try await unpack(archive, into: unpacked)
        let app = unpacked.appending(path: appName, directoryHint: .isDirectory)
        guard fm.fileExists(atPath: app.path) else { throw Failure.badArchive("\(appName) is missing") }

        try validateUnpacked(app, expectedVersion: version, current: currentVersion)
        try verifySignature(of: app, requirement: requirement)

        // The old bundle is put back if the swap or the check of the new one at
        // its final path fails.
        do {
            try BundleSwap.replace(bundle, with: app) { try verifySignature(of: $0, requirement: requirement) }
        } catch { throw Failure.replace(error.localizedDescription) }
    }
}

/// URLSession download delegate that enforces a byte cap while the transfer runs
/// and refuses redirects away from HTTPS.
private final class CappedDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let limit: Int64
    private let destination: URL
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: SelfUpdate.Failure?
    private var task: URLSessionDownloadTask?

    init(limit: Int64, destination: URL) {
        self.limit = limit
        self.destination = destination
    }

    func start(_ task: URLSessionDownloadTask, _ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        self.task = task
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }

    func cancel() {
        fail(.download("it was cancelled"))
    }

    private func fail(_ failure: SelfUpdate.Failure) {
        lock.lock()
        if self.failure == nil { self.failure = failure }
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    private func statusFailure(_ response: URLResponse?) -> SelfUpdate.Failure? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return .download("the server answered with an error")
        }
        return nil
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if let problem = statusFailure(downloadTask.response) { fail(problem); return }
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit { fail(.download("the file is too large")) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let problem = statusFailure(downloadTask.response) { fail(problem); return }
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
        guard size <= limit else { fail(.download("the file is too large")); return }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            fail(.download(error.localizedDescription))
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if request.url?.scheme == "https" {
            completionHandler(request)
        } else {
            completionHandler(nil)
            fail(.download("it was redirected away from HTTPS"))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let failure = self.failure
        lock.unlock()
        if let failure { continuation?.resume(throwing: failure) }
        else if let error { continuation?.resume(throwing: SelfUpdate.Failure.download(error.localizedDescription)) }
        else { continuation?.resume() }
    }
}
