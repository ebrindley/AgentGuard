import Foundation
import Testing
@testable import AgentGuardCore

@Suite struct UpdaterTests {
    @Test func requirementStringIsExact() {
        #expect(SelfUpdate.requirement(teamID: "ABCDE12345")
            == #"anchor apple generic and identifier "io.github.ebrindley.agentguard" and certificate leaf[subject.OU] = "ABCDE12345""#)
    }

    @Test func requirementRejectsAnythingButATeamID() {
        #expect(SelfUpdate.requirement(teamID: "") == nil)
        #expect(SelfUpdate.requirement(teamID: "abcde12345") == nil)
        #expect(SelfUpdate.requirement(teamID: "ABCDE1234") == nil)
        #expect(SelfUpdate.requirement(teamID: "ABCDE123456") == nil)
        #expect(SelfUpdate.requirement(teamID: #"ABCDE1234" or anchor apple"#) == nil)
        #expect(SelfUpdate.requirement(teamID: "ABCDE1234\n") == nil)
    }

    @Test func assetURLs() {
        #expect(SelfUpdate.zipURL(version: "2026.12.5")?.absoluteString
            == "https://github.com/ebrindley/AgentGuard/releases/download/v2026.12.5/Agent-Guard-2026.12.5.zip")
        #expect(SelfUpdate.checksumURL(version: "v2026.12.5.1")?.absoluteString
            == "https://github.com/ebrindley/AgentGuard/releases/download/v2026.12.5.1/Agent-Guard-2026.12.5.1.zip.sha256")
        #expect(SelfUpdate.zipURL(version: "1.0/../../x") == nil)
        #expect(SelfUpdate.zipURL(version: "1.0-rc1") == nil)
        #expect(SelfUpdate.zipURL(version: "") == nil)
    }

    @Test func checksumParsing() {
        let hash = String(repeating: "ab", count: 32)
        #expect(SelfUpdate.parseChecksum("\(hash)  Agent-Guard-1.0.0.zip\n") == hash)
        #expect(SelfUpdate.parseChecksum(hash.uppercased()) == hash)
        #expect(SelfUpdate.parseChecksum("") == nil)
        #expect(SelfUpdate.parseChecksum("zz" + hash.dropFirst(2)) == nil)
        #expect(SelfUpdate.parseChecksum(String(hash.dropFirst(2))) == nil)
        #expect(SelfUpdate.parseChecksum("<html>not found</html>") == nil)
    }

    @Test func sha256OfAFile() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "ag-sha-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        #expect(try SelfUpdate.sha256Hex(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data().write(to: file)
        #expect(try SelfUpdate.sha256Hex(of: file) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func unpackedAppChecks() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "ag-app-\(UUID().uuidString)/Agent Guard.app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        func write(id: String, version: String) throws {
            let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version]
            try (plist as NSDictionary).write(to: app.appending(path: "Contents/Info.plist"))
        }
        try write(id: AppPaths.bundleID, version: "2.0.0")
        try SelfUpdate.validateUnpacked(app, expectedVersion: "2.0.0", current: "1.0.0")
        #expect(throws: SelfUpdate.Failure.notNewer) { try SelfUpdate.validateUnpacked(app, expectedVersion: "2.0.0", current: "2.0.0") }
        #expect(throws: SelfUpdate.Failure.notNewer) { try SelfUpdate.validateUnpacked(app, expectedVersion: "2.0.0", current: "3.0.0") }
        #expect(throws: SelfUpdate.Failure.badArchive("wrong version")) { try SelfUpdate.validateUnpacked(app, expectedVersion: "2.0.1", current: "1.0.0") }
        try write(id: "com.example.other", version: "2.0.0")
        #expect(throws: SelfUpdate.Failure.badArchive("wrong bundle ID")) { try SelfUpdate.validateUnpacked(app, expectedVersion: "2.0.0", current: "1.0.0") }
    }

    @Test func anUnsignedAppFailsTheSignatureCheck() throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "ag-unsigned-\(UUID().uuidString)/Agent Guard.app")
        try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let plist: [String: Any] = ["CFBundleIdentifier": AppPaths.bundleID, "CFBundleExecutable": "AgentGuard", "CFBundlePackageType": "APPL"]
        try (plist as NSDictionary).write(to: app.appending(path: "Contents/Info.plist"))
        try Data("x".utf8).write(to: app.appending(path: "Contents/MacOS/AgentGuard"))
        let requirement = try #require(SelfUpdate.requirement(teamID: "ABCDE12345"))
        #expect(throws: SelfUpdate.Failure.self) { try SelfUpdate.verifySignature(of: app, requirement: requirement) }
    }

    @Test func installRefusesInvalidInputs() async {
        let bundle = FileManager.default.temporaryDirectory.appending(path: "Agent Guard.app")
        await #expect(throws: SelfUpdate.Failure.invalidInput("the version is not valid")) {
            try await SelfUpdate.install(version: "x", teamID: "ABCDE12345", replacing: bundle, currentVersion: "1.0.0")
        }
        await #expect(throws: SelfUpdate.Failure.invalidInput("the Team ID is not valid")) {
            try await SelfUpdate.install(version: "1.0.1", teamID: "", replacing: bundle, currentVersion: "1.0.0")
        }
    }

    private func makeApp(at app: URL, sign: Bool) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": AppPaths.bundleID, "CFBundleExecutable": "AgentGuard", "CFBundlePackageType": "APPL"]
        try (plist as NSDictionary).write(to: app.appending(path: "Contents/Info.plist"))
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appending(path: "Contents/MacOS/AgentGuard"))
        if sign {
            let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", app.path])
            #expect(result.status == 0)
        }
    }

    @Test func moverCopiesASignedAppAndReplacesAnOldOne() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-move-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "dmg/Agent Guard.app")
        let destination = root.appending(path: "home/Applications/Agent Guard.app")
        try await makeApp(at: source, sign: true)
        try await AppMover.install(from: source, to: destination)
        #expect(FileManager.default.fileExists(atPath: destination.appending(path: "Contents/MacOS/AgentGuard").path))
        // A second install replaces the first, and the source stays where it was.
        try Data("old".utf8).write(to: destination.appending(path: "Contents/stale"))
        try await AppMover.install(from: source, to: destination)
        #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "Contents/stale").path))
        #expect(FileManager.default.fileExists(atPath: source.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path)
        #expect(leftovers == ["Agent Guard.app"])
    }

    @Test func moverRefusesAnUnsignedCopyAndLeavesTheOldAppAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-move-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "dmg/Agent Guard.app")
        let destination = root.appending(path: "home/Applications/Agent Guard.app")
        try await makeApp(at: source, sign: false)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: destination.appending(path: "marker"))
        await #expect(throws: AppMover.Failure.self) { try await AppMover.install(from: source, to: destination) }
        #expect(FileManager.default.fileExists(atPath: destination.appending(path: "marker").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path) == ["Agent Guard.app"])
    }

    private func makeApp(at app: URL, sign: Bool, version: String) async throws {
        try await makeApp(at: app, sign: false)
        let plist: [String: Any] = [
            "CFBundleIdentifier": AppPaths.bundleID, "CFBundleExecutable": "AgentGuard", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
        ]
        try (plist as NSDictionary).write(to: app.appending(path: "Contents/Info.plist"))
        if sign {
            let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", app.path])
            #expect(result.status == 0)
        }
    }

    @Test func moverNeverReplacesANewerInstalledApp() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-move-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "dmg/Agent Guard.app")
        let destination = root.appending(path: "home/Applications/Agent Guard.app")
        try await makeApp(at: source, sign: true, version: "1.0.0")
        try await makeApp(at: destination, sign: true, version: "2.0.0")
        await #expect(throws: AppMover.Failure.refused(.newerInstalled("2.0.0"))) {
            try await AppMover.install(from: source, to: destination)
        }
        #expect(AppMover.Facts.read(destination).version == "2.0.0")
        // The same version, or an older one installed, is replaced.
        try FileManager.default.removeItem(at: destination)
        try await makeApp(at: destination, sign: true, version: "0.9.0")
        try await AppMover.install(from: source, to: destination)
        #expect(AppMover.Facts.read(destination).version == "1.0.0")
    }

    @Test func refusalRules() {
        let adHoc = AppMover.Facts(version: "1.0.0", adHoc: true, teamID: nil)
        let developer = AppMover.Facts(version: "1.0.0", adHoc: false, teamID: "ABCDE12345")
        #expect(AppMover.refusal(source: adHoc, installed: developer) == .developerIDInstalled)
        #expect(AppMover.refusal(source: developer, installed: developer) == nil)
        #expect(AppMover.refusal(source: developer, installed: adHoc) == nil)
        #expect(AppMover.refusal(source: adHoc, installed: adHoc) == nil)
        let newer = AppMover.Facts(version: "1.0.1", adHoc: false, teamID: "ABCDE12345")
        #expect(AppMover.refusal(source: developer, installed: newer) == .newerInstalled("1.0.1"))
        #expect(AppMover.refusal(source: AppMover.Facts(version: nil, adHoc: false, teamID: nil), installed: newer) == nil)
    }

    @Test func factsReadAnAdHocSignature() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-facts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Agent Guard.app")
        try await makeApp(at: app, sign: true, version: "3.1.4")
        let facts = AppMover.Facts.read(app)
        #expect(facts.version == "3.1.4")
        #expect(facts.adHoc)
        #expect(!facts.developerSigned)
    }

    private func marker(_ bundle: URL) -> String? { try? String(contentsOf: bundle.appending(path: "marker"), encoding: .utf8) }

    private func makeBundle(_ url: URL, marker text: String) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try text.write(to: url.appending(path: "marker"), atomically: true, encoding: .utf8)
    }

    @Test func aLinkAtTheDestinationIsNeverReplacedOrDeleted() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-swap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "elsewhere/Agent Guard.app")
        let apps = root.appending(path: "Applications")
        try makeBundle(target, marker: "mine")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let link = apps.appending(path: "Agent Guard.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let staged = root.appending(path: "work/new.app")
        try makeBundle(staged, marker: "new")
        #expect(throws: BundleSwap.Failure.self) { try BundleSwap.replace(link, with: staged) }
        #expect(BundleSwap.isLink(link))
        #expect(marker(target) == "mine")
        #expect(marker(staged) == "new")
    }

    @Test func aDanglingLinkAtTheDestinationCountsAsPresent() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-swap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appending(path: "Applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let link = apps.appending(path: "Agent Guard.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "nowhere"))
        let staged = root.appending(path: "work/new.app")
        try makeBundle(staged, marker: "new")
        #expect(BundleSwap.isPresent(link))
        #expect(!FileManager.default.fileExists(atPath: link.path))
        #expect(throws: BundleSwap.Failure.self) { try BundleSwap.replace(link, with: staged) }
        #expect(BundleSwap.isLink(link))
        #expect(marker(staged) == "new")
    }

    @Test func theMoverRefusesALinkAtTheDestination() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-move-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "dmg/Agent Guard.app")
        try await makeApp(at: source, sign: true)
        let apps = root.appending(path: "home/Applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let link = apps.appending(path: "Agent Guard.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "nowhere"))
        await #expect(throws: AppMover.Failure.self) { try await AppMover.install(from: source, to: link) }
        #expect(BundleSwap.isLink(link))
        #expect(try FileManager.default.contentsOfDirectory(atPath: apps.path) == ["Agent Guard.app"])
    }

    private struct Injected: Error, LocalizedError { var errorDescription: String? { "injected failure." } }

    @Test func swapPutsTheNewBundleInPlaceAndLeavesNoBackup() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-swap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "Applications/Agent Guard.app")
        let staged = root.appending(path: "work/new.app")
        try makeBundle(destination, marker: "old")
        try makeBundle(staged, marker: "new")
        try BundleSwap.replace(destination, with: staged)
        #expect(marker(destination) == "new")
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path) == ["Agent Guard.app"])
    }

    @Test func aFailedCheckRestoresTheOriginalBundle() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-swap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "Applications/Agent Guard.app")
        let staged = root.appending(path: "work/new.app")
        try makeBundle(destination, marker: "old")
        try makeBundle(staged, marker: "new")
        var seen: String?
        do {
            try BundleSwap.replace(destination, with: staged) { installed in
                seen = marker(installed)
                throw Injected()
            }
            Issue.record("the swap should have failed")
        } catch let failure as BundleSwap.Failure {
            #expect(failure.restored)
            #expect(failure.reason == "injected failure.")
        }
        #expect(seen == "new")
        #expect(marker(destination) == "old")
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path) == ["Agent Guard.app"])
    }

    @Test func aFailedCheckOnAFreshInstallRemovesTheNewBundle() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-swap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "Applications/Agent Guard.app")
        let staged = root.appending(path: "work/new.app")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try makeBundle(staged, marker: "new")
        #expect(throws: BundleSwap.Failure.self) {
            try BundleSwap.replace(destination, with: staged) { _ in throw Injected() }
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    private func zipFixture(files: Int, bytesEach: Int) async throws -> (root: URL, archive: URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-zip-\(UUID().uuidString)")
        let content = root.appending(path: "content")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        for i in 0..<files { try Data(repeating: 0x41, count: bytesEach).write(to: content.appending(path: "f\(i)")) }
        let archive = root.appending(path: "a.zip")
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", content.path, archive.path])
        #expect(result.status == 0)
        return (root, archive)
    }

    @Test func unpackAcceptsAnArchiveWithinTheLimits() async throws {
        let (root, archive) = try await zipFixture(files: 4, bytesEach: 1000)
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appending(path: "out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await SelfUpdate.unpack(archive, into: out, limits: .init(maxBytes: 1_000_000, maxEntries: 50))
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).count == 4)
    }

    @Test func zipSummaryParsing() {
        #expect(SelfUpdate.parseZipSummary("12 files, 3456 bytes uncompressed, 789 bytes compressed:  77.2%\n")?.entries == 12)
        #expect(SelfUpdate.parseZipSummary("1 file, 10 bytes uncompressed, 9 bytes compressed:  10.0%")?.bytes == 10)
        #expect(SelfUpdate.parseZipSummary("Archive:  x.zip\n2 files, 1,000 bytes uncompressed, 9 bytes compressed:  10.0%")?.bytes == 1000)
        #expect(SelfUpdate.parseZipSummary("not a summary") == nil)
        #expect(SelfUpdate.parseZipSummary("") == nil)
    }

    @Test func theCentralDirectoryIsReadBeforeAnythingIsExtracted() async throws {
        let (root, archive) = try await zipFixture(files: 30, bytesEach: 10)
        defer { try? FileManager.default.removeItem(at: root) }
        // Entries include the folder entry ditto writes, so this counts at least 30.
        try await SelfUpdate.preflight(archive, limits: .init(maxBytes: 1_000_000, maxEntries: 100))
        await #expect(throws: SelfUpdate.Failure.badArchive("it is too large when unpacked")) {
            try await SelfUpdate.preflight(archive, limits: .init(maxBytes: 1_000_000, maxEntries: 5))
        }
        await #expect(throws: SelfUpdate.Failure.badArchive("it is too large when unpacked")) {
            try await SelfUpdate.preflight(archive, limits: .init(maxBytes: 100, maxEntries: 100))
        }
        await #expect(throws: SelfUpdate.Failure.badArchive("its contents could not be read")) {
            try await SelfUpdate.preflight(root.appending(path: "content/f0"), limits: .standard)
        }
    }

    @Test func unpackRefusesTooManyEntries() async throws {
        let (root, archive) = try await zipFixture(files: 30, bytesEach: 10)
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appending(path: "out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await #expect(throws: SelfUpdate.Failure.badArchive("it is too large when unpacked")) {
            try await SelfUpdate.unpack(archive, into: out, limits: .init(maxBytes: 1_000_000, maxEntries: 10))
        }
        // Refused from the directory alone: nothing was written.
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    }

    @Test func unpackRefusesTooManyBytes() async throws {
        let (root, archive) = try await zipFixture(files: 4, bytesEach: 2_000_000)
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appending(path: "out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await #expect(throws: SelfUpdate.Failure.badArchive("it is too large when unpacked")) {
            try await SelfUpdate.unpack(archive, into: out, limits: .init(maxBytes: 1_000_000, maxEntries: 100))
        }
    }

    @Test func downloadsAreOverHTTPSOnly() async {
        let file = FileManager.default.temporaryDirectory.appending(path: "ag-dl-\(UUID().uuidString)")
        await #expect(throws: SelfUpdate.Failure.download("not an HTTPS address")) {
            try await SelfUpdate.download(URL(string: "http://example.com/x")!, to: file, maxBytes: 10)
        }
    }

    @Test func moverOffersOnlyOutsideApplications() {
        let paths = AppPaths(home: URL(fileURLWithPath: "/Users/me"))
        #expect(AppMover.shouldOffer(bundle: URL(fileURLWithPath: "/Volumes/Agent Guard/Agent Guard.app"), paths: paths))
        #expect(AppMover.shouldOffer(bundle: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Agent Guard.app"), paths: paths))
        #expect(!AppMover.shouldOffer(bundle: paths.userApp, paths: paths))
        #expect(!AppMover.shouldOffer(bundle: paths.systemApp, paths: paths))
        #expect(!AppMover.shouldOffer(bundle: URL(fileURLWithPath: "/tmp/.build/release/AgentGuard"), paths: paths))
    }

    @Test func installedLocation() {
        let paths = AppPaths(home: URL(fileURLWithPath: "/Users/me"))
        #expect(paths.isInstalledLocation(URL(fileURLWithPath: "/Users/me/Applications/Agent Guard.app")))
        #expect(paths.isInstalledLocation(URL(fileURLWithPath: "/Applications/Agent Guard.app")))
        #expect(!paths.isInstalledLocation(URL(fileURLWithPath: "/Users/me/Downloads/Agent Guard.app")))
        #expect(!paths.isInstalledLocation(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/Agent Guard.app")))
    }

    @Test func aNewCopyGoesToApplicationsWhenTheAccountCanWriteIt() {
        let paths = AppPaths(home: URL(fileURLWithPath: "/Users/me"))
        #expect(paths.preferredApp(writable: { _ in true }) == paths.systemApp)
        #expect(paths.preferredApp(writable: { _ in false }) == paths.userApp)
    }

    @Test func oneCopyStays() {
        let paths = AppPaths(home: URL(fileURLWithPath: "/Users/me"))
        let system = paths.systemApp, user = paths.userApp
        func release(_ v: String, team: String = "ABCDE12345") -> AppMover.Facts { .init(version: v, adHoc: false, teamID: team) }
        let applet = AppMover.Facts(version: nil, adHoc: true, teamID: nil, native: false)
        let dev = AppMover.Facts(version: "0.0.0", adHoc: true, teamID: nil)
        let other = AppMover.Facts(version: "9.0", adHoc: false, teamID: "ZZZZZ99999", bundleID: "com.example.other")
        // The older AppleScript app and a development build go; a newer copy runs instead.
        #expect(AppCopies.plan(running: system, facts: release("2.0"), others: [(user, applet)], preferred: system) == .keep(remove: [user]))
        #expect(AppCopies.plan(running: system, facts: release("2.0"), others: [(user, dev)], preferred: system) == .keep(remove: [user]))
        #expect(AppCopies.plan(running: system, facts: release("2.0"), others: [(user, release("1.0"))], preferred: system) == .keep(remove: [user]))
        #expect(AppCopies.plan(running: system, facts: release("1.0"), others: [(user, release("2.0"))], preferred: system) == .switchTo(user))
        // A tie goes to the preferred folder, whichever copy is running.
        #expect(AppCopies.plan(running: user, facts: release("2.0"), others: [(system, release("2.0"))], preferred: system) == .switchTo(system))
        #expect(AppCopies.plan(running: system, facts: release("2.0"), others: [(user, release("2.0"))], preferred: system) == .keep(remove: [user]))
        #expect(AppCopies.plan(running: system, facts: release("2.0"), others: [(user, release("2.0"))], preferred: user) == .switchTo(user))
        // Another team's newer build never runs instead, and an unrelated app is not removed.
        #expect(AppCopies.plan(running: system, facts: release("2.0"), others: [(user, release("3.0", team: "ZZZZZ99999"))], preferred: system) == .keep(remove: [user]))
        #expect(AppCopies.plan(running: system, facts: release("2.0"), others: [(user, other)], preferred: system) == .keep(remove: []))
    }

    @Test func theOtherCopiesAreFoundWithoutFollowingLinks() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ag-copies-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(home: root.appending(path: "home"), systemApplications: root.appending(path: "Applications"))
        try FileManager.default.createDirectory(at: paths.systemApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.applications, withIntermediateDirectories: true)
        #expect(AppCopies.others(than: paths.systemApp, paths: paths).isEmpty)
        try FileManager.default.createSymbolicLink(at: paths.userApp, withDestinationURL: paths.systemApp)
        #expect(AppCopies.others(than: paths.systemApp, paths: paths).isEmpty)
        try FileManager.default.removeItem(at: paths.userApp)
        try FileManager.default.createDirectory(at: paths.userApp, withIntermediateDirectories: true)
        #expect(AppCopies.others(than: paths.systemApp, paths: paths).map(\.url) == [paths.userApp])
        #expect(AppCopies.others(than: paths.userApp, paths: paths).map(\.url) == [paths.systemApp])
    }
}
