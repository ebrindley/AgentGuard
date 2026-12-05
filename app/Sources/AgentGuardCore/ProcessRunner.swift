import Foundation

public struct ProcessResult: Sendable, Equatable {
    public var status: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool
}

public enum ProcessRunnerError: Error, Sendable, Equatable {
    case launchFailed(String)
}

/// Thread-safe byte buffer with a cap, so a runaway child cannot grow the app.
final class CappedBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        if data.count < limit { data.append(chunk.prefix(limit - data.count)) }
    }

    var string: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Class box so a Process can be captured by Sendable closures; it is only
/// touched through its own thread-safe calls.
final class ProcessBox: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var timedOutFlag = false

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOutFlag
    }

    func markTimedOut() {
        lock.lock()
        timedOutFlag = true
        lock.unlock()
    }

    /// SIGTERM, then SIGKILL after `grace` seconds if it is still running.
    func stop(grace: TimeInterval = 2) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

public enum ProcessRunner {
    public static let outputLimit = 4 * 1024 * 1024

    /// Runs `executable` and returns its output. A child that outlives
    /// `timeout` is terminated and the result has `timedOut` set. Cancelling
    /// the calling task terminates the child.
    public static func run(
        _ executable: URL,
        _ arguments: [String] = [],
        environment: [String: String] = [:],
        inheritEnvironment: Bool = true,
        timeout: TimeInterval? = 30
    ) async throws -> ProcessResult {
        let box = ProcessBox()
        let out = CappedBuffer(limit: outputLimit)
        let err = CappedBuffer(limit: outputLimit)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
                let p = box.process
                p.executableURL = executable
                p.arguments = arguments
                p.environment = inheritEnvironment
                    ? ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
                    : environment
                p.standardInput = FileHandle.nullDevice
                let outPipe = Pipe(), errPipe = Pipe()
                p.standardOutput = outPipe
                p.standardError = errPipe

                let readers = DispatchGroup()
                for (pipe, buffer) in [(outPipe, out), (errPipe, err)] {
                    readers.enter()
                    DispatchQueue.global().async {
                        let handle = pipe.fileHandleForReading
                        while true {
                            let chunk = handle.availableData
                            if chunk.isEmpty { break }
                            buffer.append(chunk)
                        }
                        readers.leave()
                    }
                }

                var timer: DispatchSourceTimer?
                if let timeout {
                    let t = DispatchSource.makeTimerSource(queue: .global())
                    t.schedule(deadline: .now() + timeout)
                    t.setEventHandler { box.markTimedOut(); box.stop() }
                    t.resume()
                    timer = t
                }
                let timerBox = TimerBox(timer)

                p.terminationHandler = { finished in
                    timerBox.cancel()
                    // A grandchild may keep the pipes open; do not wait on it for long.
                    DispatchQueue.global().async {
                        _ = readers.wait(timeout: .now() + 1)
                        continuation.resume(returning: ProcessResult(
                            status: finished.terminationStatus, stdout: out.string,
                            stderr: err.string, timedOut: box.timedOut))
                    }
                }
                do {
                    try p.run()
                } catch {
                    timerBox.cancel()
                    try? outPipe.fileHandleForWriting.close()
                    try? errPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: ProcessRunnerError.launchFailed(error.localizedDescription))
                }
            }
        } onCancel: {
            box.stop()
        }
    }
}

final class TimerBox: @unchecked Sendable {
    private let timer: DispatchSourceTimer?
    init(_ timer: DispatchSourceTimer?) { self.timer = timer }
    func cancel() { timer?.cancel() }
}

// MARK: - Streaming

public enum ProcessEvent: Sendable, Equatable {
    case stdout(String)
    case stderr(String)
    case exited(Int32)
}

/// Splits a byte stream into lines. A line longer than `maxLine` is cut, so a
/// child that never prints a newline cannot grow the buffer.
public struct LineBuffer: Sendable {
    private var pending = Data()
    private let maxLine: Int

    public init(maxLine: Int = 16 * 1024) { self.maxLine = maxLine }

    public mutating func append(_ chunk: Data) -> [String] {
        var lines: [String] = []
        for byte in chunk {
            if byte == 0x0A {
                lines.append(String(decoding: pending, as: UTF8.self))
                pending.removeAll(keepingCapacity: true)
            } else if pending.count < maxLine {
                pending.append(byte)
            }
        }
        return lines
    }

    public mutating func flush() -> String? {
        defer { pending.removeAll() }
        return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self)
    }
}

/// The events waiting for the consumer of a `StreamingProcess`, with a hard
/// ceiling. Plain output lines beyond `plainLimit` waiting are dropped as they
/// arrive. Protocol lines (`agent-guard-stage:` and `agent-guard-error:`) are
/// kept up to `protocolLimit` waiting; past that the oldest are dropped, except
/// the latest error and the latest `opening` stage, which are always kept.
/// `.exited` is never counted or dropped.
final class EventQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ProcessEvent] = []
    private var plainWaiting = 0
    private var protocolWaiting = 0
    private var finished = false
    private var waiter: CheckedContinuation<ProcessEvent?, Never>?
    let plainLimit: Int
    let protocolLimit: Int

    init(plainLimit: Int, protocolLimit: Int) {
        self.plainLimit = plainLimit
        self.protocolLimit = protocolLimit
    }

    enum Kind: Equatable { case plain, stage, opening, error }

    static func kind(of line: String) -> Kind {
        let text = line.drop { $0 == " " || $0 == "\t" }
        if text.hasPrefix(StageParser.errorPrefix) { return .error }
        if text.hasPrefix(StageParser.stagePrefix) {
            let id = text.dropFirst(StageParser.stagePrefix.count).trimmingCharacters(in: .whitespaces)
            return id == "opening" ? .opening : .stage
        }
        return .plain
    }

    private static func line(of event: ProcessEvent) -> String? {
        switch event {
        case .stdout(let l), .stderr(let l): return l
        case .exited: return nil
        }
    }

    func push(_ event: ProcessEvent) {
        lock.lock()
        if let line = Self.line(of: event) {
            let kind = Self.kind(of: line)
            if kind == .plain {
                guard plainWaiting < plainLimit else { lock.unlock(); return }
                plainWaiting += 1
            } else {
                if protocolWaiting >= protocolLimit { evictOldestProtocolLine() }
                protocolWaiting += 1
            }
        }
        items.append(event)
        deliverLocked()
    }

    func finish() {
        lock.lock()
        finished = true
        if items.isEmpty, let w = waiter {
            waiter = nil
            lock.unlock()
            w.resume(returning: nil)
        } else {
            lock.unlock()
        }
    }

    func next() async -> ProcessEvent? {
        await withCheckedContinuation { (continuation: CheckedContinuation<ProcessEvent?, Never>) in
            lock.lock()
            if !items.isEmpty {
                let event = popLocked()
                lock.unlock()
                continuation.resume(returning: event)
            } else if finished {
                lock.unlock()
                continuation.resume(returning: nil)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    /// Called with the lock held; releases it.
    private func deliverLocked() {
        if let w = waiter, !items.isEmpty {
            waiter = nil
            let event = popLocked()
            lock.unlock()
            w.resume(returning: event)
        } else {
            lock.unlock()
        }
    }

    private func popLocked() -> ProcessEvent {
        let event = items.removeFirst()
        if let line = Self.line(of: event) {
            if Self.kind(of: line) == .plain { plainWaiting -= 1 } else { protocolWaiting -= 1 }
        }
        return event
    }

    /// Drops the oldest protocol line that is not the latest error or the latest `opening`.
    private func evictOldestProtocolLine() {
        var lastError: Int?
        var lastOpening: Int?
        for (i, event) in items.enumerated() {
            guard let line = Self.line(of: event) else { continue }
            switch Self.kind(of: line) {
            case .error: lastError = i
            case .opening: lastOpening = i
            default: break
            }
        }
        for (i, event) in items.enumerated() {
            guard let line = Self.line(of: event), Self.kind(of: line) != .plain, i != lastError, i != lastOpening else { continue }
            items.remove(at: i)
            protocolWaiting -= 1
            return
        }
    }

    /// The queue as an async stream.
    func stream() -> AsyncStream<ProcessEvent> {
        AsyncStream(unfolding: { [self] in await next() })
    }

    // For tests.
    var counts: (plain: Int, protocolLines: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (plainWaiting, protocolWaiting)
    }
}

/// A child whose output is read line by line, for the installer and the
/// launcher. The child is the app's own process, so macOS keeps the app as its
/// responsible process for privacy prompts.
public final class StreamingProcess: @unchecked Sendable {
    private let box = ProcessBox()

    /// Plain lines waiting for the consumer; more are dropped as they arrive.
    public static let queuedLines = 500
    /// Protocol lines waiting; past this the oldest go, but never the latest
    /// error or the `opening` stage.
    public static let queuedProtocolLines = 1000

    public init() {}

    public var isRunning: Bool { box.process.isRunning }
    public var processIdentifier: Int32 { box.process.processIdentifier }

    /// Starts the child and returns its events. The stream ends after `.exited`.
    public func start(
        _ executable: URL,
        _ arguments: [String] = [],
        environment: [String: String] = [:]
    ) throws -> AsyncStream<ProcessEvent> {
        let p = box.process
        p.executableURL = executable
        p.arguments = arguments
        p.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        p.standardInput = FileHandle.nullDevice
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        // A child that prints without end must not grow the queue (see EventQueue).
        let queue = EventQueue(plainLimit: Self.queuedLines, protocolLimit: Self.queuedProtocolLines)
        let readers = DispatchGroup()
        for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
            readers.enter()
            DispatchQueue.global().async {
                var lines = LineBuffer()
                let handle = pipe.fileHandleForReading
                func emit(_ line: String) { queue.push(isOut ? .stdout(line) : .stderr(line)) }
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    for line in lines.append(chunk) { emit(line) }
                }
                if let rest = lines.flush() { emit(rest) }
                readers.leave()
            }
        }
        p.terminationHandler = { finished in
            DispatchQueue.global().async {
                _ = readers.wait(timeout: .now() + 1)
                queue.push(.exited(finished.terminationStatus))
                queue.finish()
            }
        }
        do {
            try p.run()
        } catch {
            // Closing the write ends lets the reader threads finish.
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            queue.finish()
            throw error
        }
        return queue.stream()
    }

    /// Asks the child to stop (SIGTERM, then SIGKILL after two seconds).
    public func terminate() { box.stop() }

    /// SIGTERM, then waits up to `timeout` seconds for the child to exit (the
    /// launcher uses the time to stop OpenCode and its server), then SIGKILL.
    /// Returns true when the child exited on its own.
    @discardableResult
    public func stop(timeout: TimeInterval = 15) async -> Bool {
        let process = box.process
        guard process.isRunning else { return true }
        process.terminate()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard process.isRunning else { return true }
        kill(process.processIdentifier, SIGKILL)
        return false
    }
}
