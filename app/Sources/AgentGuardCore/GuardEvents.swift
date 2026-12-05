import Foundation

public struct GuardEvent: Sendable, Equatable {
    /// Milliseconds since 1970, as the plugin writes it.
    public var timestamp: Int
    public var code: String

    public init(timestamp: Int, code: String) {
        self.timestamp = timestamp
        self.code = code
    }

    /// Codes that mean the guard stopped something the user may want to allow.
    public static let blockingCodes: Set<String> = ["path-denied", "path-protected", "path-not-writable", "command-denied"]

    public var isBlocking: Bool { Self.blockingCodes.contains(code) }
}

/// Reads ~/.cc-safety-net/logs/agent-guard-events.json. Guarded sessions can
/// write that file, so everything in it is untrusted: it is size capped, read
/// without following links, and anything that does not match the expected shape
/// is ignored.
public enum GuardEvents {
    public static let maxBytes = 262_144
    public static let maxEvents = 64
    /// Timestamps this far ahead of the clock are ignored, so a forged future
    /// timestamp cannot silence later notifications.
    public static let futureSlackMs = 60 * 1000

    public static func parse(_ data: Data, nowMs: Int) -> [GuardEvent] {
        guard data.count <= maxBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["schemaVersion"] as? NSNumber).map({ !isBool($0) && $0.intValue == 1 }) == true,
              let events = object["events"] as? [Any]
        else { return [] }
        var result: [GuardEvent] = []
        for item in events.suffix(maxEvents) {
            guard let dict = item as? [String: Any],
                  let stamp = dict["timestamp"] as? NSNumber, !isBool(stamp),
                  stamp.doubleValue == stamp.doubleValue.rounded(), stamp.doubleValue >= 0,
                  stamp.doubleValue <= Double(nowMs + futureSlackMs),
                  let code = dict["code"] as? String, !code.isEmpty, code.count <= 64
            else { continue }
            result.append(GuardEvent(timestamp: stamp.intValue, code: code))
        }
        return result
    }

    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

    /// Reads and parses the file; an absent, oversized, linked or non-regular file gives [].
    public static func read(_ url: URL, now: Date = Date()) -> [GuardEvent] {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return [] }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, Int(info.st_size) <= maxBytes else { return [] }
        guard let data = try? handle.read(upToCount: maxBytes + 1) else { return [] }
        return parse(data, nowMs: Int(now.timeIntervalSince1970 * 1000))
    }
}

/// At most one notification per `interval` seconds.
public struct NotificationRateLimiter: Sendable, Equatable {
    public let interval: TimeInterval
    private var last: Date?

    public init(interval: TimeInterval = 60) { self.interval = interval }

    /// True, and the call counts, when a notification may be posted at `now`.
    public mutating func allow(at now: Date) -> Bool {
        if let last, now >= last, now.timeIntervalSince(last) < interval { return false }
        last = now
        return true
    }
}

/// Decides which new events notify. Events present when the session starts are
/// the baseline and never notify. `lastSeen` never passes the clock, so a record
/// stamped ahead of now cannot hide the real events that follow it; such a record
/// is remembered by timestamp so it notifies once.
public struct BlockNotificationPolicy: Sendable, Equatable {
    public private(set) var lastSeen: Int
    private var ahead: Set<Int>
    private var limiter: NotificationRateLimiter

    public init(baseline: [GuardEvent], limiter: NotificationRateLimiter = NotificationRateLimiter(), now: Date = Date()) {
        let nowMs = Int(now.timeIntervalSince1970 * 1000)
        let newest = baseline.map(\.timestamp).max() ?? 0
        lastSeen = min(newest, nowMs)
        ahead = Set(baseline.map(\.timestamp).filter { $0 > nowMs })
        self.limiter = limiter
    }

    /// True when a notification should be posted for `events`, the file's current content.
    public mutating func shouldNotify(for events: [GuardEvent], now: Date = Date()) -> Bool {
        let nowMs = Int(now.timeIntervalSince1970 * 1000)
        let fresh = events.filter { $0.timestamp > lastSeen && !ahead.contains($0.timestamp) }
        guard let newest = fresh.map(\.timestamp).max() else { return false }
        lastSeen = min(max(lastSeen, newest), nowMs)
        ahead.formUnion(fresh.map(\.timestamp).filter { $0 > nowMs })
        ahead = ahead.filter { $0 > lastSeen }
        guard fresh.contains(where: \.isBlocking) else { return false }
        return limiter.allow(at: now)
    }
}
