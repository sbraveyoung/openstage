import Foundation
import Observation
import OpenStageSystem

/// Trigger source for an update check.
public enum UpdateCheckTrigger: Sendable, Equatable {
    case automatic
    case manual
}

/// Raw HTTP response returned by `ReleaseHTTPFetching`.
public struct ReleaseHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let data: Data
    public let etag: String?

    public init(statusCode: Int, data: Data, etag: String? = nil) {
        self.statusCode = statusCode
        self.data = data
        self.etag = etag
    }
}

/// Transport abstraction enabling deterministic offline testing of `GitHubReleaseUpdateChecker`.
public protocol ReleaseHTTPFetching: Sendable {
    func fetch(request: URLRequest) async throws -> ReleaseHTTPResponse
}

private final class EphemeralReleaseRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              nextURL.scheme?.lowercased() == "https",
              let host = nextURL.host?.lowercased(),
              host == "api.github.com" else {
            OpenStageLog.app.warning("Blocked cross-origin or insecure redirect during release update check.")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Ephemeral zero-cookie, zero-cache `URLSession` transport for read-only public GitHub Releases lookups.
public struct URLSessionReleaseFetcher: ReleaseHTTPFetching, Sendable {
    private static let redirectGuardDelegate = EphemeralReleaseRedirectGuardDelegate()
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: redirectGuardDelegate, delegateQueue: nil)
    }()

    private let session: URLSession

    public init(session: URLSession? = nil) {
        self.session = session ?? Self.sharedSession
    }

    public func fetch(request: URLRequest) async throws -> ReleaseHTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return ReleaseHTTPResponse(
            statusCode: httpResponse.statusCode,
            data: data,
            etag: httpResponse.value(forHTTPHeaderField: "ETag")
        )
    }
}

/// Narrow `@MainActor` persistence contract connecting `ReleaseUpdateCoordinator` to `SettingsPreferencesStore`.
@MainActor
public protocol ReleaseUpdatePreferencesStoring: AnyObject {
    var autoCheckUpdates: Bool { get set }
    var updateChannel: UpdateChannel { get set }
    var skippedUpdateIdentifier: String? { get set }
    var updateRemindLaterUntil: Date? { get set }
    var cachedUpdateETag: String? { get set }
    var lastUpdateCheckDate: Date? { get set }
    var cachedUpdateCandidate: ReleaseCandidate? { get set }
}

/// Stateless GitHub Releases v3 fetch and evaluation client.
public struct GitHubReleaseUpdateChecker: Sendable {
    public static let releasesEndpointURL = URL(
        string: "https://api.github.com/repos/sbraveyoung/openstage/releases?per_page=10"
    )!

    public let fetcher: any ReleaseHTTPFetching

    public init(fetcher: any ReleaseHTTPFetching = URLSessionReleaseFetcher()) {
        self.fetcher = fetcher
    }

    public static func makeRequest(
        localStamp: BuildVersionStamp,
        cachedETag: String?
    ) -> URLRequest {
        var request = URLRequest(url: releasesEndpointURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("OpenStage/\(localStamp.shortVersion)", forHTTPHeaderField: "User-Agent")
        if let trimmedETag = cachedETag?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedETag.isEmpty {
            request.setValue(trimmedETag, forHTTPHeaderField: "If-None-Match")
        }
        return request
    }

    public enum FetchOutcome: Sendable, Equatable {
        case evaluated(candidate: ReleaseCandidate?, etag: String?)
        case notModified(etag: String?)
        case failed(kind: UpdateCheckErrorKind, message: String)
    }

    public func check(
        localStamp: BuildVersionStamp,
        channel: UpdateChannel,
        cachedETag: String?
    ) async -> FetchOutcome {
        let request = Self.makeRequest(localStamp: localStamp, cachedETag: cachedETag)
        let response: ReleaseHTTPResponse
        do {
            response = try await fetcher.fetch(request: request)
        } catch is CancellationError {
            return .failed(kind: .offline, message: "Cancelled")
        } catch let urlError as URLError {
            if urlError.code == .cancelled {
                return .failed(kind: .offline, message: "Cancelled")
            }
            return .failed(kind: .offline, message: urlError.localizedDescription)
        } catch {
            return .failed(kind: .offline, message: error.localizedDescription)
        }

        switch response.statusCode {
        case 200:
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { decoder in
                let container = try decoder.singleValueContainer()
                let raw = try container.decode(String.self)
                if let date = UpdateDateParser.parseISO8601(raw) {
                    return date
                }
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO-8601 date: \(raw)"
                )
            }
            do {
                let dtos = try decoder.decode([GitHubReleaseDTO].self, from: response.data)
                let candidate = ReleaseComparisonEvaluator.evaluate(
                    releases: dtos,
                    localStamp: localStamp,
                    channel: channel
                )
                return .evaluated(candidate: candidate, etag: response.etag)
            } catch {
                return .failed(kind: .invalidPayload, message: error.localizedDescription)
            }

        case 304:
            return .notModified(etag: response.etag)

        case 403, 429:
            return .failed(
                kind: .rateLimited,
                message: "GitHub API rate limit exceeded (HTTP \(response.statusCode))."
            )

        default:
            return .failed(
                kind: .httpError,
                message: "Unexpected HTTP status \(response.statusCode)."
            )
        }
    }
}

/// `@MainActor` single-flight update coordinator managing 24h scheduling, ETag caching,
/// skip/snooze suppression, and verified browser download handoff.
@MainActor
@Observable
public final class ReleaseUpdateCoordinator {
    public static let defaultStartupDelay: Duration = .seconds(15)
    public static let defaultCheckInterval: Duration = .seconds(86_400)
    public static let remindLaterCooldownSeconds: TimeInterval = 86_400

    public private(set) var state: UpdateCheckState = .idle
    public private(set) var isChecking: Bool = false
    public private(set) var lastTrigger: UpdateCheckTrigger?

    @ObservationIgnored
    public let preferences: any ReleaseUpdatePreferencesStoring
    @ObservationIgnored
    public let buildStamp: BuildVersionStamp
    @ObservationIgnored
    public let checker: GitHubReleaseUpdateChecker
    @ObservationIgnored
    public let startupDelay: Duration
    @ObservationIgnored
    public let checkInterval: Duration
    @ObservationIgnored
    public let clock: @Sendable () -> Date
    @ObservationIgnored
    public let urlOpener: @MainActor (URL) -> Bool

    @ObservationIgnored
    public var onStateChanged: (@MainActor (UpdateCheckState) -> Void)?
    @ObservationIgnored
    public var onPresentReminder: (@MainActor (ReleaseCandidate) -> Void)?
    @ObservationIgnored
    public var onDismissReminder: (@MainActor () -> Void)?

    @ObservationIgnored
    private var inFlightTask: Task<UpdateCheckState, Never>?
    @ObservationIgnored
    private var inFlightTrigger: UpdateCheckTrigger?
    @ObservationIgnored
    private var activeCheckGeneration: UInt64 = 0
    @ObservationIgnored
    private var activeChannel: UpdateChannel
    @ObservationIgnored
    private var automaticLoopTask: Task<Void, Never>?
    @ObservationIgnored
    private var automaticSchedulingAllowed: Bool = false

    public init(
        preferences: any ReleaseUpdatePreferencesStoring,
        buildStamp: BuildVersionStamp = .current(),
        fetcher: any ReleaseHTTPFetching = URLSessionReleaseFetcher(),
        startupDelay: Duration = ReleaseUpdateCoordinator.defaultStartupDelay,
        checkInterval: Duration = ReleaseUpdateCoordinator.defaultCheckInterval,
        clock: @escaping @Sendable () -> Date = { Date() },
        urlOpener: @escaping @MainActor (URL) -> Bool = { _ in false }
    ) {
        self.preferences = preferences
        self.activeChannel = preferences.updateChannel
        self.buildStamp = buildStamp
        self.checker = GitHubReleaseUpdateChecker(fetcher: fetcher)
        self.startupDelay = startupDelay
        self.checkInterval = checkInterval
        self.clock = clock
        self.urlOpener = urlOpener

        if let cached = preferences.cachedUpdateCandidate,
           let checkedAt = preferences.lastUpdateCheckDate,
           Self.isCandidateStillEligible(cached, against: buildStamp, channel: preferences.updateChannel) {
            self.state = .updateAvailable(cached, checkedAt: checkedAt)
        } else if let checkedAt = preferences.lastUpdateCheckDate {
            self.state = .upToDate(checkedAt: checkedAt)
        }
    }

    deinit {
        automaticLoopTask?.cancel()
        inFlightTask?.cancel()
    }

    /// Candidate surfaced in persistent passive indicators (Menu Bar badge & Settings row).
    /// "Remind Me Later" keeps Settings & Menu Bar visible, while "Skip This Version" hides passive
    /// auto-detected reminders unless the user explicitly ran a manual check.
    public var visibleAvailableCandidate: ReleaseCandidate? {
        guard case let .updateAvailable(candidate, _) = state else {
            return nil
        }
        if candidate.id == preferences.skippedUpdateIdentifier && lastTrigger != .manual {
            return nil
        }
        return candidate
    }

    public func startAutomaticScheduling() {
        automaticSchedulingAllowed = true
        guard preferences.autoCheckUpdates else {
            stopAutomaticSchedulingLoopOnly()
            return
        }
        restartAutomaticLoop()
    }

    public func stopAutomaticScheduling() {
        automaticSchedulingAllowed = false
        stopAutomaticSchedulingLoopOnly()
    }

    public func handleAutoCheckSettingChanged(_ enabled: Bool) {
        preferences.autoCheckUpdates = enabled
        if !enabled {
            stopAutomaticSchedulingLoopOnly()
            if inFlightTrigger == .automatic {
                activeCheckGeneration &+= 1
                inFlightTask?.cancel()
                inFlightTask = nil
                inFlightTrigger = nil
                isChecking = false
                state = persistedIdleOrCachedState()
            }
        } else if automaticSchedulingAllowed {
            restartAutomaticLoop()
        }
        onStateChanged?(state)
    }

    public func handleChannelChanged(_ channel: UpdateChannel) {
        let didChange = (activeChannel != channel) || (preferences.updateChannel != channel)
        activeChannel = channel
        if preferences.updateChannel != channel {
            preferences.updateChannel = channel
        }
        guard didChange else {
            syncPreferencesFromStore()
            return
        }
        if isChecking {
            activeCheckGeneration &+= 1
            inFlightTask?.cancel()
            inFlightTask = nil
            inFlightTrigger = nil
            isChecking = false
        }
        preferences.cachedUpdateETag = nil
        preferences.cachedUpdateCandidate = nil
        preferences.lastUpdateCheckDate = nil
        lastTrigger = nil
        state = .idle
        onDismissReminder?()
        if automaticSchedulingAllowed && preferences.autoCheckUpdates {
            restartAutomaticLoop()
        }
        onStateChanged?(state)
    }

    /// Reconciles live coordinator state and UI visibility after external preference mutations
    /// such as Settings backup import or factory reset.
    public func syncPreferencesFromStore() {
        activeChannel = preferences.updateChannel
        if preferences.lastUpdateCheckDate == nil && !isChecking {
            state = .idle
            lastTrigger = nil
            onDismissReminder?()
            onStateChanged?(state)
            return
        }
        if case let .updateAvailable(existing, _) = state {
            if !Self.isCandidateStillEligible(existing, against: buildStamp, channel: preferences.updateChannel) {
                state = preferences.lastUpdateCheckDate.map { .upToDate(checkedAt: $0) } ?? .idle
                lastTrigger = nil
                onDismissReminder?()
            } else if let skippedID = preferences.skippedUpdateIdentifier, skippedID == existing.id {
                if lastTrigger == .manual {
                    lastTrigger = .automatic
                }
                onDismissReminder?()
            }
        }
        onStateChanged?(state)
    }

    @discardableResult
    public func checkForUpdates(trigger: UpdateCheckTrigger) async -> UpdateCheckState {
        if trigger == .automatic && !preferences.autoCheckUpdates {
            return state
        }

        if let existingTask = inFlightTask {
            if trigger == .manual {
                inFlightTrigger = .manual
            }
            return await existingTask.value
        }

        let previousCandidate: ReleaseCandidate? = {
            if case let .updateAvailable(candidate, _) = state {
                return candidate
            }
            if let cached = preferences.cachedUpdateCandidate,
               Self.isCandidateStillEligible(cached, against: buildStamp, channel: preferences.updateChannel) {
                return cached
            }
            return nil
        }()

        activeCheckGeneration &+= 1
        let generation = activeCheckGeneration
        inFlightTrigger = trigger
        isChecking = true
        state = .checking
        onStateChanged?(state)

        let task = Task { @MainActor [weak self] () -> UpdateCheckState in
            guard let self else { return .idle }
            let channel = self.preferences.updateChannel
            let etag = self.preferences.cachedUpdateETag
            let outcome = await self.checker.check(
                localStamp: self.buildStamp,
                channel: channel,
                cachedETag: etag
            )
            guard self.activeCheckGeneration == generation else {
                return self.state
            }
            guard !Task.isCancelled else {
                self.isChecking = false
                self.inFlightTask = nil
                self.inFlightTrigger = nil
                self.state = self.persistedIdleOrCachedState()
                self.onStateChanged?(self.state)
                return self.state
            }

            let now = self.clock()
            let resolvedTrigger = self.inFlightTrigger ?? trigger
            let nextState: UpdateCheckState

            switch outcome {
            case let .evaluated(candidate, newETag):
                if let newETag = newETag?.trimmingCharacters(in: .whitespacesAndNewlines), !newETag.isEmpty {
                    self.preferences.cachedUpdateETag = newETag
                }
                self.preferences.lastUpdateCheckDate = now
                self.preferences.cachedUpdateCandidate = candidate
                if let candidate {
                    nextState = .updateAvailable(candidate, checkedAt: now)
                } else {
                    nextState = .upToDate(checkedAt: now)
                }

            case let .notModified(newETag):
                if let newETag = newETag?.trimmingCharacters(in: .whitespacesAndNewlines), !newETag.isEmpty {
                    self.preferences.cachedUpdateETag = newETag
                }
                self.preferences.lastUpdateCheckDate = now
                if let preserved = previousCandidate {
                    self.preferences.cachedUpdateCandidate = preserved
                    nextState = .updateAvailable(preserved, checkedAt: now)
                } else {
                    nextState = .upToDate(checkedAt: now)
                }

            case let .failed(kind, message):
                nextState = .failed(kind, message: message, checkedAt: now)
            }

            self.lastTrigger = resolvedTrigger
            self.isChecking = false
            self.state = nextState
            self.inFlightTask = nil
            self.inFlightTrigger = nil
            self.onStateChanged?(nextState)

            if case let .updateAvailable(candidate, _) = nextState {
                if resolvedTrigger == .manual {
                    self.onPresentReminder?(candidate)
                } else if self.shouldPresentAutomaticReminder(for: candidate, at: now) {
                    self.onPresentReminder?(candidate)
                }
            } else if case .upToDate = nextState {
                self.onDismissReminder?()
            }

            return nextState
        }

        inFlightTask = task
        return await task.value
    }

    public func shouldPresentAutomaticReminder(for candidate: ReleaseCandidate, at now: Date) -> Bool {
        if preferences.skippedUpdateIdentifier == candidate.id {
            return false
        }
        if let snoozedUntil = preferences.updateRemindLaterUntil, now < snoozedUntil {
            return false
        }
        return true
    }

    @discardableResult
    public func openDownload(for candidate: ReleaseCandidate) -> Bool {
        guard let validatedURL = ReleaseURLValidator.validatedReleaseURL(candidate.htmlURL) else {
            OpenStageLog.app.warning("Rejected unverified update download URL: \(candidate.htmlURL.absoluteString)")
            return false
        }
        let opened = urlOpener(validatedURL)
        onDismissReminder?()
        return opened
    }

    public func skipVersion(_ identifier: String) {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        preferences.skippedUpdateIdentifier = trimmed
        preferences.updateRemindLaterUntil = nil
        if lastTrigger == .manual {
            lastTrigger = .automatic
        }
        onDismissReminder?()
        onStateChanged?(state)
    }

    public func clearSkippedVersion() {
        preferences.skippedUpdateIdentifier = nil
        onStateChanged?(state)
    }

    public func remindMeLater(cooldownSeconds: TimeInterval = ReleaseUpdateCoordinator.remindLaterCooldownSeconds) {
        preferences.updateRemindLaterUntil = clock().addingTimeInterval(max(0, cooldownSeconds))
        onDismissReminder?()
        onStateChanged?(state)
    }

    // MARK: - Private Scheduling Helpers

    private func stopAutomaticSchedulingLoopOnly() {
        automaticLoopTask?.cancel()
        automaticLoopTask = nil
    }

    private func restartAutomaticLoop() {
        stopAutomaticSchedulingLoopOnly()
        guard preferences.autoCheckUpdates else { return }

        let startupWait = startupDelay
        let interval = checkInterval
        automaticLoopTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: startupWait)
            } catch {
                return
            }
            while !Task.isCancelled {
                guard let self, self.preferences.autoCheckUpdates else { break }
                if let remaining = self.remainingIntervalBeforeNextAutoCheck() {
                    do {
                        try await Task.sleep(for: remaining)
                    } catch {
                        return
                    }
                    continue
                }
                _ = await self.checkForUpdates(trigger: .automatic)
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
            }
        }
    }

    private func remainingIntervalBeforeNextAutoCheck() -> Duration? {
        guard let lastCheck = preferences.lastUpdateCheckDate else {
            return nil
        }
        let intervalSeconds = Double(checkInterval.components.seconds)
            + Double(checkInterval.components.attoseconds) / 1_000_000_000_000_000_000.0
        let elapsed = clock().timeIntervalSince(lastCheck)
        if elapsed < 0 || elapsed >= intervalSeconds {
            return nil
        }
        let remaining = max(0.05, intervalSeconds - elapsed)
        return .seconds(remaining)
    }

    private func persistedIdleOrCachedState() -> UpdateCheckState {
        if let cached = preferences.cachedUpdateCandidate,
           let checkedAt = preferences.lastUpdateCheckDate,
           Self.isCandidateStillEligible(cached, against: buildStamp, channel: preferences.updateChannel) {
            return .updateAvailable(cached, checkedAt: checkedAt)
        }
        return preferences.lastUpdateCheckDate.map { .upToDate(checkedAt: $0) } ?? .idle
    }

    private static func isCandidateStillEligible(
        _ candidate: ReleaseCandidate,
        against localStamp: BuildVersionStamp,
        channel: UpdateChannel
    ) -> Bool {
        switch candidate.kind {
        case .stable:
            guard let candidateVersion = SemanticVersion.parse(candidate.tagName) else { return false }
            let localVersion = localStamp.semanticVersion ?? SemanticVersion(major: 0, minor: 0, patch: 1)
            return candidateVersion > localVersion
        case .rollingLatest:
            guard channel == .stableAndRollingLatest,
                  let localSHA = localStamp.commitSHA,
                  let candidateSHA = candidate.commitSHA else {
                return false
            }
            if ReleaseComparisonEvaluator.shaPrefixesMatch(localSHA, candidateSHA) {
                return false
            }
            if let localBuildTime = localStamp.buildTimestamp, candidate.publishedAt <= localBuildTime {
                return false
            }
            return true
        }
    }
}
