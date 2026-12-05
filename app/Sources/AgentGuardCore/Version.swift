import Foundation

/// Release versions are numeric and dot separated (2026.12.5, 2026.12.5.1),
/// optionally written with a leading "v". Same rules as `older` in
/// engine/updates.zsh: a missing component is 0, and a version with a
/// non-numeric component compares as neither older nor newer.
public enum AGVersion {
    public static func components(_ text: String) -> [Int]? {
        var s = Substring(text)
        if s.hasPrefix("v") { s = s.dropFirst() }
        guard !s.isEmpty else { return nil }
        var parts: [Int] = []
        for piece in s.split(separator: ".", omittingEmptySubsequences: false) {
            guard !piece.isEmpty, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(piece) else { return nil }
            parts.append(n)
        }
        return parts
    }

    public static func isValid(_ text: String) -> Bool { components(text) != nil }

    /// True when `a` is strictly older than `b`.
    public static func isOlder(_ a: String, than b: String) -> Bool {
        guard let x = components(a), let y = components(b) else { return false }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r }
        }
        return false
    }

    /// The tag in the Location of GitHub's releases/latest redirect.
    public static func tag(fromRedirect location: String, repo: String = ReleaseSource.repo) -> String? {
        let prefix = "\(repo)/releases/tag/"
        guard location.hasPrefix(prefix) else { return nil }
        let tag = String(location.dropFirst(prefix.count))
        guard tag.hasPrefix("v"), isValid(tag) else { return nil }
        return tag
    }
}

public enum ReleaseSource {
    public static let repo = "https://github.com/ebrindley/AgentGuard"
}
