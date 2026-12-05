import Foundation

/// Calls `onChange` (off the main thread) when the file at `path` changes: it
/// appears, disappears, is replaced by a rename, or is written. A directory
/// watch gives a fast answer and a one second poll covers what it misses, such as
/// a write through a symbolic link into another folder.
public final class FileChangeMonitor: @unchecked Sendable {
    struct Signature: Equatable {
        var exists = false
        var size: Int64 = 0
        var mtimeSec: Int = 0
        var mtimeNsec: Int = 0
        var inode: UInt64 = 0
    }

    private let path: String
    private let interval: TimeInterval
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "agent-guard.file-monitor")
    private var timer: DispatchSourceTimer?
    private var dirSource: DispatchSourceFileSystemObject?
    private var last = Signature()

    public init(path: String, interval: TimeInterval = 1, onChange: @escaping @Sendable () -> Void) {
        self.path = path
        self.interval = interval
        self.onChange = onChange
    }

    deinit {
        timer?.cancel()
        dirSource?.cancel()
    }

    private static func signature(of path: String) -> Signature {
        var info = stat()
        guard stat(path, &info) == 0 else { return Signature() }
        return Signature(exists: true, size: Int64(info.st_size), mtimeSec: info.st_mtimespec.tv_sec,
                         mtimeNsec: info.st_mtimespec.tv_nsec, inode: UInt64(info.st_ino))
    }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            last = Self.signature(of: path)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + interval, repeating: interval)
            t.setEventHandler { [weak self] in self?.check() }
            t.resume()
            timer = t
            let dir = (path as NSString).deletingLastPathComponent
            let fd = open(dir, O_EVTONLY)
            if fd >= 0 {
                let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
                s.setEventHandler { [weak self] in self?.check() }
                s.setCancelHandler { close(fd) }
                s.resume()
                dirSource = s
            }
        }
    }

    public func stop() {
        queue.async { [self] in
            timer?.cancel(); timer = nil
            dirSource?.cancel(); dirSource = nil
        }
    }

    private func check() {
        let now = Self.signature(of: path)
        guard now != last else { return }
        last = now
        onChange()
    }
}
