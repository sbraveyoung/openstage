import Foundation

/// Deterministic evaluator selecting the best eligible update candidate for the user's selected `UpdateChannel`.
public enum ReleaseComparisonEvaluator: Sendable {
    private static let maxSummaryLength = 1_200

    public static func evaluate(
        releases: [GitHubReleaseDTO],
        localStamp: BuildVersionStamp,
        channel: UpdateChannel
    ) -> ReleaseCandidate? {
        let localVersion = localStamp.semanticVersion ?? SemanticVersion(major: 0, minor: 0, patch: 1)

        var bestStable: (version: SemanticVersion, candidate: ReleaseCandidate)?
        var bestRolling: ReleaseCandidate?

        for dto in releases {
            guard !dto.draft else { continue }
            guard let safeURL = ReleaseURLValidator.validatedReleaseURL(from: dto.htmlURL) else { continue }

            let trimmedTag = dto.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTag.isEmpty else { continue }
            let publishedAt = dto.publishedAt ?? dto.createdAt ?? dto.updatedAt ?? .distantPast
            let notes = sanitizeSummaryNotes(dto.body)

            if let remoteVersion = SemanticVersion.parse(trimmedTag) {
                if channel == .stableOnly && dto.prerelease {
                    continue
                }
                guard remoteVersion > localVersion else { continue }

                let candidate = ReleaseCandidate(
                    id: "tag:\(remoteVersion.normalizedString)",
                    kind: .stable,
                    tagName: trimmedTag,
                    displayTitle: "v\(remoteVersion.normalizedString)",
                    commitSHA: BuildVersionStamp.normalizedHexSHA(dto.targetCommitish),
                    publishedAt: publishedAt,
                    summaryNotes: notes,
                    htmlURL: safeURL
                )
                if let currentBest = bestStable {
                    if remoteVersion > currentBest.version
                        || (remoteVersion == currentBest.version && publishedAt > currentBest.candidate.publishedAt) {
                        bestStable = (remoteVersion, candidate)
                    }
                } else {
                    bestStable = (remoteVersion, candidate)
                }
                continue
            }

            if channel == .stableAndRollingLatest,
               trimmedTag.caseInsensitiveCompare("latest") == .orderedSame {
                let effectiveRollingDate = dto.effectiveRollingTimestamp
                guard let candidate = evaluateRollingCandidate(
                    dto: dto,
                    trimmedTag: trimmedTag,
                    publishedAt: effectiveRollingDate,
                    notes: notes,
                    safeURL: safeURL,
                    localStamp: localStamp
                ) else {
                    continue
                }
                if let currentRolling = bestRolling {
                    if candidate.publishedAt > currentRolling.publishedAt {
                        bestRolling = candidate
                    }
                } else {
                    bestRolling = candidate
                }
            }
        }

        switch (bestStable?.candidate, bestRolling) {
        case let (stable?, rolling?):
            return rolling.publishedAt > stable.publishedAt ? rolling : stable
        case let (stable?, nil):
            return stable
        case let (nil, rolling?):
            return rolling
        case (nil, nil):
            return nil
        }
    }

    private static func evaluateRollingCandidate(
        dto: GitHubReleaseDTO,
        trimmedTag: String,
        publishedAt: Date,
        notes: String,
        safeURL: URL,
        localStamp: BuildVersionStamp
    ) -> ReleaseCandidate? {
        // Local/unbundled dev builds without embedded commit SHA fall back strictly to formal semver comparison
        // so rolling `latest` releases do not trigger false positives.
        guard let localSHA = localStamp.commitSHA else {
            return nil
        }
        guard let remoteSHA = extractRollingCommitSHA(from: dto) else {
            return nil
        }
        if shaPrefixesMatch(localSHA, remoteSHA) {
            return nil
        }
        if let localBuildTime = localStamp.buildTimestamp, publishedAt <= localBuildTime {
            return nil
        }

        let shortSHA = String(remoteSHA.prefix(7))
        return ReleaseCandidate(
            id: "rolling:\(shortSHA)",
            kind: .rollingLatest,
            tagName: trimmedTag,
            displayTitle: "Latest (\(shortSHA))",
            commitSHA: shortSHA,
            publishedAt: publishedAt,
            summaryNotes: notes,
            htmlURL: safeURL
        )
    }

    public static func extractRollingCommitSHA(from dto: GitHubReleaseDTO) -> String? {
        if let title = dto.name {
            let nsTitle = title as NSString
            let range = NSRange(location: 0, length: nsTitle.length)
            if let regex = try? NSRegularExpression(pattern: #"\(([0-9a-fA-F]{7,40})\)"#),
               let match = regex.firstMatch(in: title, options: [], range: range),
               let shaRange = Range(match.range(at: 1), in: title),
               let normalized = BuildVersionStamp.normalizedHexSHA(String(title[shaRange])) {
                return normalized
            }
        }
        if let target = dto.targetCommitish,
           let normalized = BuildVersionStamp.normalizedHexSHA(target) {
            return normalized
        }
        return nil
    }

    public static func shaPrefixesMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard a.count >= 7, b.count >= 7 else { return false }
        return a.hasPrefix(b) || b.hasPrefix(a)
    }

    public static func sanitizeSummaryNotes(_ rawBody: String?) -> String {
        guard let rawBody else { return "" }
        var cleanedScalars = String.UnicodeScalarView()
        cleanedScalars.reserveCapacity(rawBody.unicodeScalars.count)
        for scalar in rawBody.unicodeScalars {
            if scalar == "\r" { continue }
            if scalar == "\n" || scalar == "\t" || scalar.value >= 0x20 {
                cleanedScalars.append(scalar)
            }
        }
        var normalized = String(cleanedScalars)
        while normalized.contains("\n\n\n") {
            normalized = normalized.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        }
        normalized = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "" }
        if normalized.count > maxSummaryLength {
            let prefixEnd = normalized.index(normalized.startIndex, offsetBy: maxSummaryLength - 1)
            return String(normalized[..<prefixEnd]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return normalized
    }
}
