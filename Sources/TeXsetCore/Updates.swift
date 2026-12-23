import Foundation

/// A published version of the app, read from GitHub's "latest release" answer.
public struct ReleaseInfo: Equatable, Sendable {
    /// Without the tag's leading "v".
    public var version: String
    /// The release's page, where it can be downloaded.
    public var page: URL

    /// Nil when the answer isn't a release of `repository` ("owner/name"): only that repository's
    /// own pages are ever opened.
    public init?(json: Data, repository: String) {
        struct Answer: Decodable { var tag_name: String; var html_url: URL }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: json),
              answer.html_url.absoluteString.hasPrefix("https://github.com/\(repository)/releases/") else { return nil }
        let version = answer.tag_name.hasPrefix("v") ? String(answer.tag_name.dropFirst()) : answer.tag_name
        guard Self.numbers(version) != nil else { return nil }
        self.version = version
        page = answer.html_url
    }

    public func isNewer(than current: String) -> Bool {
        guard var new = Self.numbers(version), var old = Self.numbers(current) else { return false }
        let count = max(new.count, old.count)
        new += Array(repeating: 0, count: count - new.count)
        old += Array(repeating: 0, count: count - old.count)
        return old.lexicographicallyPrecedes(new)
    }

    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.isEmpty || parts.contains(where: { $0 == nil }) ? nil : parts.compactMap(\.self)
    }
}
