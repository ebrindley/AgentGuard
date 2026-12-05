import Darwin
import Foundation

/// Facts about other processes, read with proc_pidinfo. Used to tell the
/// OpenCode that Agent Guard's launcher started from one that was already open.
public enum ProcessQuery {
    private static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    /// When the process began, or nil when it cannot be read.
    public static func startTime(of pid: Int32) -> Date? {
        guard let info = bsdInfo(pid), info.pbi_start_tvsec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    public static func parent(of pid: Int32) -> Int32? {
        bsdInfo(pid).map { Int32(bitPattern: $0.pbi_ppid) }
    }

    /// The session ID, or nil when the process is gone.
    public static func session(of pid: Int32) -> Int32? {
        let sid = getsid(pid)
        return sid < 0 ? nil : sid
    }

    /// True when `ancestor` is a parent, grandparent and so on of `pid`.
    public static func descends(_ pid: Int32, from ancestor: Int32, maxDepth: Int = 32) -> Bool {
        var current = pid
        for _ in 0..<maxDepth {
            guard let next = parent(of: current), next > 1 else { return false }
            if next == ancestor { return true }
            current = next
        }
        return false
    }
}
