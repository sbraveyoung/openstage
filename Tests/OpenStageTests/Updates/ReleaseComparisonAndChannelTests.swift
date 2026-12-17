@testable import OpenStageCore
import Foundation
import Testing

@Suite("Feature 001: Release Comparison, SemVer, Rolling SHA & URL Validation", .serialized)
struct ReleaseComparisonAndChannelTests {

    // MARK: - SemanticVersion

    @Test("SemanticVersion parses valid tags and compares major.minor.patch deterministically")
    func semanticVersionParsingAndComparison() {
        let v001 = SemanticVersion.parse("0.0.1")
        let v002 = SemanticVersion.parse("v0.0.2")
        let v010 = SemanticVersion.parse("V0.1.0")
        let v100 = SemanticVersion.parse("  v1.0.0  ")

        #expect(v001 == SemanticVersion(major: 0, minor: 0, patch: 1))
        #expect(v002 == SemanticVersion(major: 0, minor: 0, patch: 2))
        #expect(v010 == SemanticVersion(major: 0, minor: 1, patch: 0))
        #expect(v100 == SemanticVersion(major: 1, minor: 0, patch: 0))

        #expect(v001! < v002!)
        #expect(v002! < v010!)
        #expect(v010! < v100!)
        #expect(v002?.normalizedString == "0.0.2")

        // Reject invalid / non-semver tags
        for invalid in ["", "   ", "latest", "v", "1.2", "1.2.3.4", "v0.0.2-beta", "-1.0.0", "v0.0.x"] {
            #expect(SemanticVersion.parse(invalid) == nil, "Expected nil for invalid semver '\(invalid)'")
        }
    }

    // MARK: - BuildVersionStamp

    @Test("BuildVersionStamp extracts Info.plist version, normalized commit SHA, and ISO-8601 build timestamp")
    func buildVersionStampExtractionAndFallbacks() {
        let fullSHA = "52F52CBE1DA08E5B3511597FA0DA25F13EF96646"
        let stamp = BuildVersionStamp(infoDictionary: [
            "CFBundleShortVersionString": "0.0.1",
            "CFBundleVersion": "42",
            "OSBuildCommitSHA": "  \(fullSHA)  ",
            "OSBuildTimestamp": "2026-12-17T03:00:00Z"
        ])

        #expect(stamp.shortVersion == "0.0.1")
        #expect(stamp.buildNumber == "42")
        #expect(stamp.commitSHA == fullSHA.lowercased())
        #expect(stamp.shortCommitSHA == "52f52cb")
        #expect(stamp.buildTimestamp == Date(timeIntervalSince1970: 1_797_476_400))

        // Unbundled / invalid metadata falls back cleanly without crashing
        let unbundled = BuildVersionStamp(infoDictionary: [
            "OSBuildCommitSHA": "not-a-sha",
            "OSBuildTimestamp": "invalid-date"
        ])
        #expect(unbundled.shortVersion == "0.0.1")
        #expect(unbundled.buildNumber == "1")
        #expect(unbundled.commitSHA == nil)
        #expect(unbundled.shortCommitSHA == nil)
        #expect(unbundled.buildTimestamp == nil)
    }

    // MARK: - Dual-Channel ReleaseComparisonEvaluator

    private static func makeDTO(
        tagName: String,
        name: String? = nil,
        draft: Bool = false,
        prerelease: Bool = false,
        targetCommitish: String? = "main",
        publishedAt: Date? = Date(timeIntervalSince1970: 1_797_500_000),
        createdAt: Date? = nil,
        body: String? = "Release notes",
        htmlURL: String = "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2"
    ) -> GitHubReleaseDTO {
        GitHubReleaseDTO(
            tagName: tagName,
            name: name,
            draft: draft,
            prerelease: prerelease,
            targetCommitish: targetCommitish,
            publishedAt: publishedAt,
            createdAt: createdAt,
            body: body,
            htmlURL: htmlURL
        )
    }

    @Test("stableOnly picks newer formal semver even when a newer rolling latest release appears first")
    func stableOnlyPrefersFormalSemverAndIgnoresRollingDraftAndNonRelease() {
        let local = BuildVersionStamp(
            shortVersion: "0.0.1",
            buildNumber: "1",
            commitSHA: "1111111222222233333334444444555555566666",
            buildTimestamp: Date(timeIntervalSince1970: 1_797_400_000)
        )

        let releases: [GitHubReleaseDTO] = [
            Self.makeDTO(
                tagName: "latest",
                name: "OpenStage Latest (9999999)",
                publishedAt: Date(timeIntervalSince1970: 1_797_600_000),
                htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/latest"
            ),
            Self.makeDTO(
                tagName: "v0.0.9",
                name: "OpenStage v0.0.9 Draft",
                draft: true,
                publishedAt: Date(timeIntervalSince1970: 1_797_590_000),
                htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.9"
            ),
            Self.makeDTO(
                tagName: "v0.0.4",
                name: "OpenStage v0.0.4 Beta",
                prerelease: true,
                publishedAt: Date(timeIntervalSince1970: 1_797_580_000),
                htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.4"
            ),
            Self.makeDTO(
                tagName: "nightly-artifact",
                name: "Nightly Artifact",
                publishedAt: Date(timeIntervalSince1970: 1_797_570_000),
                htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/nightly-artifact"
            ),
            Self.makeDTO(
                tagName: "v0.0.3",
                name: "Untrusted URL",
                publishedAt: Date(timeIntervalSince1970: 1_797_560_000),
                htmlURL: "https://evil.example.com/sbraveyoung/openstage/releases/tag/v0.0.3"
            ),
            Self.makeDTO(
                tagName: "v0.0.2",
                name: "OpenStage v0.0.2",
                publishedAt: Date(timeIntervalSince1970: 1_797_500_000),
                body: "Added update reminder.",
                htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2"
            )
        ]

        let candidate = ReleaseComparisonEvaluator.evaluate(
            releases: releases,
            localStamp: local,
            channel: .stableOnly
        )

        #expect(candidate != nil)
        #expect(candidate?.kind == .stable)
        #expect(candidate?.id == "tag:0.0.2")
        #expect(candidate?.displayTitle == "v0.0.2")
        #expect(candidate?.tagName == "v0.0.2")
        #expect(candidate?.htmlURL.absoluteString == "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2")

        // When no newer formal semver exists, stableOnly ignores rolling-only builds
        let rollingOnly = [releases[0], releases[1], releases[2], releases[3]]
        let stableOnRollingOnly = ReleaseComparisonEvaluator.evaluate(
            releases: rollingOnly,
            localStamp: local,
            channel: .stableOnly
        )
        #expect(stableOnRollingOnly == nil)
    }

    @Test("stableAndRollingLatest detects newer rolling SHA, suppresses same SHA or older timestamp, and avoids unbundled false positives")
    func stableAndRollingLatestCommitAndTimestampGuards() {
        let localDate = Date(timeIntervalSince1970: 1_797_400_000)
        let localWithSHA = BuildVersionStamp(
            shortVersion: "0.0.1",
            buildNumber: "1",
            commitSHA: "52f52cbe1da08e5b3511597fa0da25f13ef96646",
            buildTimestamp: localDate
        )

        // 1. Newer rolling build with different SHA and newer timestamp -> eligible
        let newerRolling = Self.makeDTO(
            tagName: "latest",
            name: "OpenStage Latest (abcdef1)",
            publishedAt: localDate.addingTimeInterval(3_600),
            body: "Fresh main build",
            htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/latest"
        )
        let detectedRolling = ReleaseComparisonEvaluator.evaluate(
            releases: [newerRolling],
            localStamp: localWithSHA,
            channel: .stableAndRollingLatest
        )
        #expect(detectedRolling?.kind == .rollingLatest)
        #expect(detectedRolling?.id == "rolling:abcdef1")
        #expect(detectedRolling?.displayTitle == "Latest (abcdef1)")
        #expect(detectedRolling?.commitSHA == "abcdef1")

        // 2. Same commit SHA prefix -> suppressed even if publishedAt is slightly later
        let sameCommitRolling = Self.makeDTO(
            tagName: "latest",
            name: "OpenStage Latest (52f52cb)",
            publishedAt: localDate.addingTimeInterval(600),
            htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/latest"
        )
        #expect(
            ReleaseComparisonEvaluator.evaluate(
                releases: [sameCommitRolling],
                localStamp: localWithSHA,
                channel: .stableAndRollingLatest
            ) == nil
        )

        // 3. Different commit SHA but publishedAt <= local buildTimestamp -> suppressed
        let olderRolling = Self.makeDTO(
            tagName: "latest",
            name: "OpenStage Latest (9998887)",
            publishedAt: localDate,
            htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/latest"
        )
        #expect(
            ReleaseComparisonEvaluator.evaluate(
                releases: [olderRolling],
                localStamp: localWithSHA,
                channel: .stableAndRollingLatest
            ) == nil
        )

        // 4. Unbundled local build lacking OSBuildCommitSHA -> avoids rolling false positives, still detects newer formal semver
        let unbundledLocal = BuildVersionStamp(
            shortVersion: "0.0.1",
            buildNumber: "1",
            commitSHA: nil,
            buildTimestamp: nil
        )
        #expect(
            ReleaseComparisonEvaluator.evaluate(
                releases: [newerRolling],
                localStamp: unbundledLocal,
                channel: .stableAndRollingLatest
            ) == nil
        )

        let formalUpdate = Self.makeDTO(
            tagName: "v0.0.2",
            name: "OpenStage v0.0.2",
            publishedAt: localDate.addingTimeInterval(1_800),
            htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2"
        )
        let unbundledFormal = ReleaseComparisonEvaluator.evaluate(
            releases: [newerRolling, formalUpdate],
            localStamp: unbundledLocal,
            channel: .stableAndRollingLatest
        )
        #expect(unbundledFormal?.id == "tag:0.0.2")

        // 5. When both formal and rolling exist on dual channel, pick whichever is strictly newer
        let rollingAfterFormal = ReleaseComparisonEvaluator.evaluate(
            releases: [newerRolling, formalUpdate],
            localStamp: localWithSHA,
            channel: .stableAndRollingLatest
        )
        #expect(rollingAfterFormal?.id == "rolling:abcdef1")

        let formalAfterRolling = Self.makeDTO(
            tagName: "v0.0.2",
            name: "OpenStage v0.0.2",
            publishedAt: localDate.addingTimeInterval(7_200),
            htmlURL: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2"
        )
        let formalWins = ReleaseComparisonEvaluator.evaluate(
            releases: [newerRolling, formalAfterRolling],
            localStamp: localWithSHA,
            channel: .stableAndRollingLatest
        )
        #expect(formalWins?.id == "tag:0.0.2")

        // 6. Release notes sanitization strips control characters, bounds length, and preserves empty notes
        let noisyNotes = "\u{0007}Line 1\r\n\r\n\r\n\r\nLine 2\t" + String(repeating: "a", count: 1_500)
        let sanitized = ReleaseComparisonEvaluator.sanitizeSummaryNotes(noisyNotes)
        #expect(!sanitized.contains("\u{0007}"))
        #expect(!sanitized.contains("\r"))
        #expect(sanitized.count <= 1_200)
        #expect(sanitized.hasSuffix("…"))
        #expect(ReleaseComparisonEvaluator.sanitizeSummaryNotes("  \n\t ") == "")
    }

    // MARK: - ReleaseURLValidator

    @Test("ReleaseURLValidator enforces strict HTTPS GitHub repository allowlist")
    func releaseURLValidatorAllowlist() {
        let validURLs = [
            "https://github.com/sbraveyoung/openstage/releases",
            "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2",
            "https://github.com/sbraveyoung/openstage/releases/tag/latest",
            "https://github.com/sbraveyoung/openstage/releases/download/v0.0.2/OpenStage-0.0.2.dmg"
        ]
        for raw in validURLs {
            let validated = ReleaseURLValidator.validatedReleaseURL(from: raw)
            #expect(validated != nil, "Expected valid release URL for '\(raw)'")
        }

        let rejectedURLs = [
            "",
            "http://github.com/sbraveyoung/openstage/releases",
            "javascript:alert(1)",
            "file:///Applications/OpenStage.app",
            "https://evil.com/sbraveyoung/openstage/releases",
            "https://github.com.evil.com/sbraveyoung/openstage/releases",
            "https://github.com/otheruser/openstage/releases",
            "https://github.com/sbraveyoung/otherrepo/releases",
            "https://github.com/sbraveyoung/openstage/../../otheruser/evil",
            "https://github.com/sbraveyoung/openstage/%2e%2e/%2e%2e/other/evil",
            "https://github.com/sbraveyoung/openstage/%2E%2E/%2E%2E/other/evil",
            "https://github.com/sbraveyoung/openstage/releases/%2e%2e/%2e%2e/other/evil",
            "https://github.com/sbraveyoung/openstage/releases/tag/%2e%2e",
            "https://github.com/sbraveyoung/openstage/releases/..%2f..%2fevil",
            "https://github.com/sbraveyoung/openstage/releases/..%5cevil",
            "https://github.com/sbraveyoung/openstage/wiki/Evil",
            "https://github.com/sbraveyoung/openstage/issues/1",
            "https://github.com/sbraveyoung/openstage",
            "https://github.com:8443/sbraveyoung/openstage/releases",
            "https://attacker@github.com/sbraveyoung/openstage/releases",
            "https://api.github.com/repos/sbraveyoung/openstage/releases"
        ]
        for raw in rejectedURLs {
            #expect(
                ReleaseURLValidator.validatedReleaseURL(from: raw) == nil,
                "Expected rejection for untrusted URL '\(raw)'"
            )
        }

        // Canonical release URLs succeed, and repository root is allowed only with allowRepositoryPage: true
        #expect(ReleaseURLValidator.isAllowed(ReleaseURLValidator.repositoryURL, allowRepositoryPage: true) == true)
        #expect(ReleaseURLValidator.validatedReleaseURL(from: "https://github.com/sbraveyoung/openstage", allowRepositoryPage: true) != nil)
        #expect(ReleaseURLValidator.validatedReleaseURL(from: "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2") != nil)
    }

    @Test("Rolling latest release uses max(published_at, created_at, updated_at) so updated in-place latest beats frozen published_at")
    func rollingLatestUsesUpdatedTimestampOverFrozenPublishedAt() throws {
        // Real GitHub Releases JSON shape where softprops/action-gh-release updates `latest` in-place:
        // published_at remains frozen on Dec 8 while created_at / updated_at advance on Dec 16.
        let json = """
        [
          {
            "tag_name": "latest",
            "name": "OpenStage Latest (abcdef1)",
            "draft": false,
            "prerelease": true,
            "target_commitish": "main",
            "published_at": "2026-12-08T02:54:07Z",
            "created_at": "2026-12-16T02:33:31Z",
            "updated_at": "2026-12-16T02:48:12Z",
            "body": "Rolling main update",
            "html_url": "https://github.com/sbraveyoung/openstage/releases/tag/latest",
            "assets": [
              { "updated_at": "2026-12-16T02:48:12Z" }
            ]
          },
          {
            "tag_name": "v0.0.2",
            "name": "OpenStage v0.0.2",
            "draft": false,
            "prerelease": false,
            "target_commitish": "main",
            "published_at": "2026-12-16T01:00:00Z",
            "created_at": "2026-12-16T01:00:00Z",
            "updated_at": "2026-12-16T01:00:00Z",
            "body": "Formal release earlier on Dec 16",
            "html_url": "https://github.com/sbraveyoung/openstage/releases/tag/v0.0.2"
          }
        ]
        """

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let raw = try c.decode(String.self)
            guard let date = UpdateDateParser.parseISO8601(raw) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Invalid date")
            }
            return date
        }
        let releases = try decoder.decode([GitHubReleaseDTO].self, from: Data(json.utf8))

        // Local build packaged on Dec 15 (after Dec 8 published_at, before Dec 16 updated_at)
        let localBuild = BuildVersionStamp(
            shortVersion: "0.0.1",
            buildNumber: "1",
            commitSHA: "52f52cbe1da08e5b3511597fa0da25f13ef96646",
            buildTimestamp: UpdateDateParser.parseISO8601("2026-12-15T12:00:00Z")
        )

        // Rolling-only check: must detect `rolling:abcdef1` with effective timestamp 2026-12-16T02:48:12Z
        let rollingOnly = ReleaseComparisonEvaluator.evaluate(
            releases: [releases[0]],
            localStamp: localBuild,
            channel: .stableAndRollingLatest
        )
        #expect(rollingOnly?.id == "rolling:abcdef1")
        #expect(rollingOnly?.publishedAt == UpdateDateParser.parseISO8601("2026-12-16T02:48:12Z"))

        // Rolling vs stable ordering: Dec 16 02:48:12 rolling wins over Dec 16 01:00:00 formal release
        let rollingVsStable = ReleaseComparisonEvaluator.evaluate(
            releases: releases,
            localStamp: localBuild,
            channel: .stableAndRollingLatest
        )
        #expect(rollingVsStable?.id == "rolling:abcdef1")
    }
}
