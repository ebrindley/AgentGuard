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
                p.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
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

/// Counts plain output lines that have been queued and not yet read, so the
/// queue has a ceiling without ever evicting a protocol line.
final class PlainLineBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var waiting = 0

    init(limit: Int) { self.limit = limit }

    static func isProtocol(_ line: String) -> Bool {
        let text = line.drop { $0 == " " || $0 == "\t" }
        return text.hasPrefix(StageParser.stagePrefix) || text.hasPrefix(StageParser.errorPrefix)
    }

    /// True when `line` may be queued.
    func admit(_ line: String) -> Bool {
        if Self.isProtocol(line) { return true }
        lock.lock()
        defer { lock.unlock() }
        guard waiting < limit else { return false }
        waiting += 1
        return true
    }

    func consumed() {
        lock.lock()
        waiting = max(0, waiting - 1)
        lock.unlock()
    }

    /// `inner` as seen by the consumer; each plain line it reads frees a place.
    func stream(over inner: AsyncStream<ProcessEvent>) -> AsyncStream<ProcessEvent> {
        let reader = IteratorBox(inner.makeAsyncIterator())
        return AsyncStream(unfolding: { [self] in
            let event = await reader.next()
            switch event {
            case .stdout(let line), .stderr(let line):
                if !Self.isProtocol(line) { consumed() }
            default: break
            }
            return event
        })
    }
}

final class IteratorBox: @unchecked Sendable {
    private var iterator: AsyncStream<ProcessEvent>.Iterator
    init(_ iterator: AsyncStream<ProcessEvent>.Iterator) { self.iterator = iterator }
    func next() async -> ProcessEvent? { await iterator.next() }
}

/// A child whose output is read line by line, for the installer and the
/// launcher. The child is the app's own process, so macOS keeps the app as its
/// responsible process for privacy prompts.
public final class StreamingProcess: @unchecked Sendable {
    private let box = ProcessBox()

    /// Lines waiting for the consumer; older ones are dropped beyond this.
    public static let queuedLines = 500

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

        // A child that prints without end must not grow the queue. Plain output
        // lines beyond `queuedLines` waiting are dropped; protocol lines
        // (`agent-guard-stage:`, `agent-guard-error:`) and `.exited` never are.
        let (inner, continuation) = AsyncStream<ProcessEvent>.makeStream()
        let queue = PlainLineBudget(limit: Self.queuedLines)
        let readers = DispatchGroup()
        for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
            readers.enter()
            DispatchQueue.global().async {
                var lines = LineBuffer()
                let handle = pipe.fileHandleForReading
                func emit(_ line: String) {
                    guard queue.admit(line) else { return }
                    continuation.yield(isOut ? .stdout(line) : .stderr(line))
                }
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
                continuation.yield(.exited(finished.terminationStatus))
                continuation.finish()
            }
        }
        do {
            try p.run()
        } catch {
            // Closing the write ends lets the reader threads finish.
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            continuation.finish()
            throw error
        }
        return queue.stream(over: inner)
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
