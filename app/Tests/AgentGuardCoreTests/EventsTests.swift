import Foundation
import Testing
@testable import AgentGuardCore

private func fileJSON(_ events: String, schema: String = "1") -> Data {
    Data(#"{"schemaVersion":\#(schema),"advisory":true,"events":[\#(events)]}"#.utf8)
}

private func event(_ t: Int, _ code: String) -> String {
    #"{"timestamp":\#(t),"layer":"guard","stage":"tool-hook","code":"\#(code)","tool":"read"}"#
}

@Suite struct GuardEventsTests {
    let now = 1_700_000_000_000

    @Test func parsesEvents() {
        let events = GuardEvents.parse(fileJSON(event(now - 10, "path-denied") + "," + event(now - 5, "unguarded")), nowMs: now)
        #expect(events == [GuardEvent(timestamp: now - 10, code: "path-denied"), GuardEvent(timestamp: now - 5, code: "unguarded")])
        #expect(events[0].isBlocking && !events[1].isBlocking)
    }

    @Test func everyBlockingCodeCounts() {
        for code in ["path-denied", "path-protected", "path-not-writable", "command-denied"] {
            #expect(GuardEvent(timestamp: 1, code: code).isBlocking)
        }
        #expect(!GuardEvent(timestamp: 1, code: "path-invalid").isBlocking)
    }

    @Test func malformedInputGivesNothing() {
        #expect(GuardEvents.parse(Data("not json".utf8), nowMs: now).isEmpty)
        #expect(GuardEvents.parse(Data("[]".utf8), nowMs: now).isEmpty)
        #expect(GuardEvents.parse(Data(), nowMs: now).isEmpty)
        #expect(GuardEvents.parse(fileJSON(event(now, "path-denied"), schema: "2"), nowMs: now).isEmpty)
        #expect(GuardEvents.parse(fileJSON(event(now, "path-denied"), schema: "\"1\""), nowMs: now).isEmpty)
        #expect(GuardEvents.parse(fileJSON(event(now, "path-denied"), schema: "true"), nowMs: now).isEmpty)
        #expect(GuardEvents.parse(Data(#"{"schemaVersion":1,"events":"x"}"#.utf8), nowMs: now).isEmpty)
    }

    @Test func badEventsAreSkippedAndGoodOnesKept() {
        let body = [
            #"{"timestamp":"5","code":"path-denied"}"#,
            #"{"timestamp":-1,"code":"path-denied"}"#,
            #"{"timestamp":1.5,"code":"path-denied"}"#,
            #"{"timestamp":true,"code":"path-denied"}"#,
            #"{"timestamp":10}"#,
            #"{"timestamp":10,"code":""}"#,
            #"{"timestamp":10,"code":"\#(String(repeating: "x", count: 65))"}"#,
            #"7"#, #"null"#,
            event(now - 1, "command-denied"),
        ].joined(separator: ",")
        #expect(GuardEvents.parse(fileJSON(body), nowMs: now) == [GuardEvent(timestamp: now - 1, code: "command-denied")])
    }

    @Test func futureTimestampsAreIgnored() {
        let far = now + 24 * 3600 * 1000
        #expect(GuardEvents.parse(fileJSON(event(far, "path-denied")), nowMs: now).isEmpty)
        #expect(GuardEvents.parse(fileJSON(event(now + 61_000, "path-denied")), nowMs: now).isEmpty)
        #expect(GuardEvents.parse(fileJSON(event(now + 59_000, "path-denied")), nowMs: now).count == 1)
    }

    @Test func sizeCapAndEventCap() {
        let padding = String(repeating: " ", count: GuardEvents.maxBytes)
        #expect(GuardEvents.parse(Data((#"{"schemaVersion":1,"events":[]}"# + padding).utf8), nowMs: now).isEmpty)
        let many = (0..<200).map { event(now - 1000 + $0, "path-denied") }.joined(separator: ",")
        let parsed = GuardEvents.parse(fileJSON(many), nowMs: now)
        #expect(parsed.count == GuardEvents.maxEvents)
        #expect(parsed.last?.timestamp == now - 1000 + 199)
    }

    @Test func readFileRefusesLinksAndBigFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ag-events-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let nowDate = Date(timeIntervalSince1970: Double(now) / 1000)
        let file = dir.appending(path: "events.json")
        try fileJSON(event(now - 1, "path-denied")).write(to: file)
        #expect(GuardEvents.read(file, now: nowDate).count == 1)
        let link = dir.appending(path: "link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(GuardEvents.read(link, now: nowDate).isEmpty)
        #expect(GuardEvents.read(dir.appending(path: "absent.json"), now: nowDate).isEmpty)
        let big = dir.appending(path: "big.json")
        try Data(repeating: 0x20, count: GuardEvents.maxBytes + 10).write(to: big)
        #expect(GuardEvents.read(big, now: nowDate).isEmpty)
        #expect(GuardEvents.read(dir, now: nowDate).isEmpty)
    }
}

// The testing macros treat a call on a local value as non-mutating, so mutating
// calls go through these helpers.
private func allow(_ limiter: inout NotificationRateLimiter, _ at: Date) -> Bool { limiter.allow(at: at) }
private func notify(_ policy: inout BlockNotificationPolicy, _ events: [GuardEvent], _ now: Date = Date()) -> Bool {
    policy.shouldNotify(for: events, now: now)
}

@Suite struct NotificationTests {
    @Test func limiterAllowsOnePerMinute() {
        var l = NotificationRateLimiter(interval: 60)
        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(allow(&l, t0))
        #expect(!allow(&l, t0.addingTimeInterval(1)))
        #expect(!allow(&l, t0.addingTimeInterval(59.9)))
        #expect(allow(&l, t0.addingTimeInterval(60)))
        #expect(!allow(&l, t0.addingTimeInterval(61)))
    }

    @Test func limiterRecoversFromAClockMovingBackwards() {
        var l = NotificationRateLimiter(interval: 60)
        #expect(allow(&l, Date(timeIntervalSince1970: 5000)))
        #expect(allow(&l, Date(timeIntervalSince1970: 100)))
    }

    @Test func baselineEventsNeverNotify() {
        let old = [GuardEvent(timestamp: 100, code: "path-denied"), GuardEvent(timestamp: 200, code: "path-denied")]
        var p = BlockNotificationPolicy(baseline: old)
        #expect(!notify(&p, old))
        #expect(p.lastSeen == 200)
    }

    @Test func newBlockingEventNotifiesOnceAndRateLimits() {
        let t0 = Date(timeIntervalSince1970: 1000)
        var p = BlockNotificationPolicy(baseline: [GuardEvent(timestamp: 100, code: "path-denied")])
        var events = [GuardEvent(timestamp: 100, code: "path-denied")]
        events.append(GuardEvent(timestamp: 300, code: "path-protected"))
        #expect(notify(&p, events, t0))
        #expect(!notify(&p, events, t0.addingTimeInterval(1)))
        events.append(GuardEvent(timestamp: 400, code: "command-denied"))
        #expect(!notify(&p, events, t0.addingTimeInterval(30)))
        events.append(GuardEvent(timestamp: 500, code: "path-not-writable"))
        #expect(notify(&p, events, t0.addingTimeInterval(61)))
    }

    @Test func nonBlockingEventsDoNotNotifyOrUseTheBudget() {
        let t0 = Date(timeIntervalSince1970: 1000)
        var p = BlockNotificationPolicy(baseline: [])
        #expect(!notify(&p, [GuardEvent(timestamp: 10, code: "unguarded")], t0))
        #expect(notify(&p, [GuardEvent(timestamp: 10, code: "unguarded"), GuardEvent(timestamp: 20, code: "path-denied")], t0))
    }

    @Test func lastSeenNeverPassesTheClockAndAnAheadRecordNotifiesOnce() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let nowMs = 1_700_000_000_000
        var p = BlockNotificationPolicy(baseline: [], now: t0)
        let ahead = GuardEvent(timestamp: nowMs + 30_000, code: "path-denied")
        #expect(notify(&p, [ahead], t0))
        #expect(p.lastSeen == nowMs)
        // The same record again, after the rate limit: not a new event.
        #expect(!notify(&p, [ahead], t0.addingTimeInterval(61)))
        // A real event just after it is still seen.
        let real = GuardEvent(timestamp: nowMs + 62_000, code: "command-denied")
        #expect(notify(&p, [ahead, real], t0.addingTimeInterval(120)))
    }

    @Test func aBaselineAheadOfTheClockDoesNotHideLaterEvents() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let nowMs = 1_700_000_000_000
        var p = BlockNotificationPolicy(baseline: [GuardEvent(timestamp: nowMs + 50_000, code: "path-denied")], now: t0)
        #expect(p.lastSeen == nowMs)
        #expect(notify(&p, [GuardEvent(timestamp: nowMs + 50_000, code: "path-denied"),
                            GuardEvent(timestamp: nowMs + 1_000, code: "path-denied")], t0.addingTimeInterval(5)))
    }

    @Test func emptyAndOlderContentDoesNothing() {
        var p = BlockNotificationPolicy(baseline: [GuardEvent(timestamp: 500, code: "path-denied")])
        #expect(!notify(&p, []))
        #expect(!notify(&p, [GuardEvent(timestamp: 400, code: "path-denied")]))
        #expect(p.lastSeen == 500)
    }
}

@Suite struct FileChangeMonitorTests {
    @Test func reportsAReplacedFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "ag-monitor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "list.txt")
        try "one".write(to: file, atomically: true, encoding: .utf8)

        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let monitor = FileChangeMonitor(path: file.path, interval: 0.05) { continuation.yield() }
        monitor.start()
        defer { monitor.stop() }
        try await Task.sleep(for: .milliseconds(150))
        try "two, longer".write(to: file, atomically: true, encoding: .utf8)
        var changed = false
        for await _ in stream { changed = true; break }
        #expect(changed)
    }
}
