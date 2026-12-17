import Foundation

/// User-selectable release tracking stream for OpenStage GitHub Releases.
public enum UpdateChannel: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case stableOnly
    case stableAndRollingLatest

    public var id: String { rawValue }
}

/// Classification of an evaluated GitHub release entry.
public enum ReleaseKind: String, Codable, Sendable, Equatable, Hashable {
    case stable
    case rollingLatest
}

/// Strict `major.minor.patch` semantic version with optional leading `v`/`V`.
public struct SemanticVersion: Comparable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
    }

    public init?(_ rawString: String) {
        guard let parsed = Self.parse(rawString) else {
            return nil
        }
        self = parsed
    }

    public static func parse(_ rawString: String) -> SemanticVersion? {
        var trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        numbers.reserveCapacity(3)
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy(\.isASCII),
                  part.allSatisfy(\.isNumber),
                  let value = Int(part),
                  value >= 0 else {
                return nil
            }
            numbers.append(value)
        }
        return SemanticVersion(major: numbers[0], minor: numbers[1], patch: numbers[2])
    }

    public var normalizedString: String {
        "\(major).\(minor).\(patch)"
    }

    public var description: String {
        normalizedString
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

/// Embedded version and build identity read from `Bundle.infoDictionary`.
public struct BuildVersionStamp: Equatable, Sendable {
    public let shortVersion: String
    public let buildNumber: String
    public let commitSHA: String?
    public let buildTimestamp: Date?

    public init(
        shortVersion: String = "0.0.1",
        buildNumber: String = "1",
        commitSHA: String? = nil,
        buildTimestamp: Date? = nil
    ) {
        let trimmedVersion = shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortVersion = trimmedVersion.isEmpty ? "0.0.1" : trimmedVersion
        let trimmedBuild = buildNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        self.buildNumber = trimmedBuild.isEmpty ? "1" : trimmedBuild
        self.commitSHA = Self.normalizedHexSHA(commitSHA)
        self.buildTimestamp = buildTimestamp
    }

    public init(infoDictionary: [String: Any]) {
        let rawVersion = (infoDictionary["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBuild = (infoDictionary["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSHA = infoDictionary["OSBuildCommitSHA"] as? String
        let rawTimestamp = infoDictionary["OSBuildTimestamp"] as? String

        self.shortVersion = (rawVersion?.isEmpty == false) ? rawVersion! : "0.0.1"
        self.buildNumber = (rawBuild?.isEmpty == false) ? rawBuild! : "1"
        self.commitSHA = Self.normalizedHexSHA(rawSHA)
        self.buildTimestamp = rawTimestamp.flatMap(UpdateDateParser.parseISO8601)
    }

    public static func current(from bundle: Bundle = .main) -> BuildVersionStamp {
        BuildVersionStamp(infoDictionary: bundle.infoDictionary ?? [:])
    }

    public var shortCommitSHA: String? {
        commitSHA.map { String($0.prefix(7)) }
    }

    public var semanticVersion: SemanticVersion? {
        SemanticVersion.parse(shortVersion)
    }

    public static func normalizedHexSHA(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (7...40).contains(trimmed.count),
              trimmed.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        return trimmed
    }
}

/// Normalized snapshot of an eligible published GitHub release.
public struct ReleaseCandidate: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let kind: ReleaseKind
    public let tagName: String
    public let displayTitle: String
    public let commitSHA: String?
    public let publishedAt: Date
    public let summaryNotes: String
    public let htmlURL: URL

    public init(
        id: String,
        kind: ReleaseKind,
        tagName: String,
        displayTitle: String,
        commitSHA: String?,
        publishedAt: Date,
        summaryNotes: String,
        htmlURL: URL
    ) {
        self.id = id
        self.kind = kind
        self.tagName = tagName
        self.displayTitle = displayTitle
        self.commitSHA = commitSHA
        self.publishedAt = publishedAt
        self.summaryNotes = summaryNotes
        self.htmlURL = htmlURL
    }
}

/// Categorized failure reasons surfaced cleanly by `UpdateCheckState`.
public enum UpdateCheckErrorKind: String, Codable, Sendable, Equatable {
    case offline
    case rateLimited
    case httpError
    case invalidPayload
}

/// Observable status of the latest manual or automatic update check.
public enum UpdateCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case updateAvailable(ReleaseCandidate, checkedAt: Date)
    case failed(UpdateCheckErrorKind, message: String, checkedAt: Date)

    public var availableCandidate: ReleaseCandidate? {
        if case let .updateAvailable(candidate, _) = self {
            return candidate
        }
        return nil
    }

    public var checkedAt: Date? {
        switch self {
        case .idle, .checking:
            return nil
        case let .upToDate(date),
             let .updateAvailable(_, date),
             let .failed(_, _, date):
            return date
        }
    }
}

/// Raw GitHub Releases API v3 release asset timestamp metadata.
public struct GitHubReleaseAssetDTO: Codable, Sendable, Equatable {
    public let updatedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
    }

    public init(updatedAt: Date? = nil) {
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }
}

/// Raw GitHub Releases API v3 item DTO.
public struct GitHubReleaseDTO: Codable, Sendable, Equatable {
    public let tagName: String
    public let name: String?
    public let draft: Bool
    public let prerelease: Bool
    public let targetCommitish: String?
    public let publishedAt: Date?
    public let createdAt: Date?
    public let updatedAt: Date?
    public let assets: [GitHubReleaseAssetDTO]
    public let body: String?
    public let htmlURL: String

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case draft
        case prerelease
        case targetCommitish = "target_commitish"
        case publishedAt = "published_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case assets
        case body
        case htmlURL = "html_url"
    }

    public init(
        tagName: String,
        name: String? = nil,
        draft: Bool = false,
        prerelease: Bool = false,
        targetCommitish: String? = nil,
        publishedAt: Date? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        assets: [GitHubReleaseAssetDTO] = [],
        body: String? = nil,
        htmlURL: String
    ) {
        self.tagName = tagName
        self.name = name
        self.draft = draft
        self.prerelease = prerelease
        self.targetCommitish = targetCommitish
        self.publishedAt = publishedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.assets = assets
        self.body = body
        self.htmlURL = htmlURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tagName = try c.decode(String.self, forKey: .tagName)
        self.name = try c.decodeIfPresent(String.self, forKey: .name)
        self.draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        self.prerelease = try c.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        self.targetCommitish = try c.decodeIfPresent(String.self, forKey: .targetCommitish)
        self.publishedAt = try c.decodeIfPresent(Date.self, forKey: .publishedAt)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        self.assets = try c.decodeIfPresent([GitHubReleaseAssetDTO].self, forKey: .assets) ?? []
        self.body = try c.decodeIfPresent(String.self, forKey: .body)
        self.htmlURL = try c.decode(String.self, forKey: .htmlURL)
    }

    /// Effective timestamp for rolling in-place releases (`latest`), where GitHub freezes `published_at`
    /// at initial release creation while `created_at`/`updated_at` and asset timestamps advance.
    public var effectiveRollingTimestamp: Date {
        let dates = [publishedAt, createdAt, updatedAt].compactMap { $0 } + assets.compactMap(\.updatedAt)
        return dates.max() ?? .distantPast
    }
}

/// Strict allowlist ensuring browser download links target the official OpenStage GitHub repository.
public enum ReleaseURLValidator: Sendable {
    public static let repositoryURL = URL(string: "https://github.com/sbraveyoung/openstage")!
    public static let fallbackReleasesURL = URL(string: "https://github.com/sbraveyoung/openstage/releases")!

    public static func validatedReleaseURL(
        from rawString: String,
        allowRepositoryPage: Bool = false
    ) -> URL? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              let components = URLComponents(string: trimmed),
              components.user == nil,
              components.password == nil,
              let url = components.url else {
            return nil
        }
        return validatedReleaseURL(url, allowRepositoryPage: allowRepositoryPage)
    }

    public static func validatedReleaseURL(
        _ url: URL,
        allowRepositoryPage: Bool = false
    ) -> URL? {
        guard isAllowed(url, allowRepositoryPage: allowRepositoryPage) else {
            return nil
        }
        return url
    }

    public static func isAllowed(_ url: URL, allowRepositoryPage: Bool = false) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil,
              let scheme = components.scheme?.lowercased(),
              scheme == "https",
              let host = components.host?.lowercased(),
              host == "github.com",
              components.percentEncodedHost?.lowercased() == "github.com" else {
            return false
        }
        if let port = components.port, port != 443 {
            return false
        }

        let lowerAbsolute = url.absoluteString.lowercased()
        let rawEncodedPath = components.percentEncodedPath
        let lowerEncodedPath = rawEncodedPath.lowercased()
        guard !lowerAbsolute.contains("\\"),
              !lowerAbsolute.contains("%5c"),
              !lowerEncodedPath.contains("%2e"),
              !lowerEncodedPath.contains("%2f"),
              !lowerEncodedPath.contains("%5c"),
              !url.pathComponents.contains("."),
              !url.pathComponents.contains(".."),
              rawEncodedPath.hasPrefix("/") else {
            return false
        }

        var trimmedEncodedPath = String(rawEncodedPath.dropFirst())
        if trimmedEncodedPath.hasSuffix("/") {
            trimmedEncodedPath.removeLast()
        }
        guard !trimmedEncodedPath.isEmpty else { return false }

        let encodedSegments = trimmedEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        var canonicalSegments: [String] = []
        canonicalSegments.reserveCapacity(encodedSegments.count)
        for segment in encodedSegments {
            guard !segment.isEmpty,
                  let decoded = String(segment).removingPercentEncoding?.lowercased(),
                  decoded != ".",
                  decoded != "..",
                  !decoded.contains("/"),
                  !decoded.contains("\\") else {
                return false
            }
            canonicalSegments.append(decoded)
        }

        if canonicalSegments == ["sbraveyoung", "openstage"] {
            return allowRepositoryPage
        }
        return canonicalSegments.count >= 3
            && canonicalSegments[0] == "sbraveyoung"
            && canonicalSegments[1] == "openstage"
            && canonicalSegments[2] == "releases"
    }
}

/// Shared ISO-8601 date parser supporting both standard and fractional-second GitHub/local timestamps.
public enum UpdateDateParser: Sendable {
    public static func parseISO8601(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: trimmed) {
            return parsed
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }
}
