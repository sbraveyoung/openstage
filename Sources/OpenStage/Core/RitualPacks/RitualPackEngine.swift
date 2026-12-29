import Foundation
import Observation
import OpenStagePersistence
import OpenStageSystem

// MARK: - Surface Payloads (Shared Across Core Engine & UI Overlays)

public struct SurfaceCardPayload: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let packID: UUID?
    public let packSlug: String?
    public let title: String
    public let body: String
    public let symbolName: String
    public let sourceLabel: String
    public let todayCount: Int?
    public let snoozeMinutes: Int
    public let hasPacer: Bool
    public let autoDismissSeconds: Int?
    public let isExternal: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        packID: UUID? = nil,
        packSlug: String? = nil,
        title: String,
        body: String,
        symbolName: String = "sparkles",
        sourceLabel: String = "",
        todayCount: Int? = nil,
        snoozeMinutes: Int = 5,
        hasPacer: Bool = false,
        autoDismissSeconds: Int? = nil,
        isExternal: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.packID = packID
        self.packSlug = packSlug
        self.title = title
        self.body = body
        self.symbolName = symbolName
        self.sourceLabel = sourceLabel
        self.todayCount = todayCount
        self.snoozeMinutes = snoozeMinutes
        self.hasPacer = hasPacer
        self.autoDismissSeconds = autoDismissSeconds
        self.isExternal = isExternal
        self.createdAt = createdAt
    }
}

public struct SurfaceRimPayload: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let packID: UUID?
    public let text: String
    public let tone: RitualRimTone
    public let durationSeconds: Int
    public let endsAt: Date
    public let isExternal: Bool

    public init(
        id: UUID = UUID(),
        packID: UUID? = nil,
        text: String,
        tone: RitualRimTone = .accent,
        durationSeconds: Int = 15,
        endsAt: Date,
        isExternal: Bool = false
    ) {
        self.id = id
        self.packID = packID
        self.text = text
        self.tone = tone
        self.durationSeconds = max(3, min(durationSeconds, 120))
        self.endsAt = endsAt
        self.isExternal = isExternal
    }
}

public struct SurfacePacerPayload: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let packID: UUID?
    public let packSlug: String?
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let phases: [PacerPhaseStepRecord]
    public let cycles: Int
    public let enableAudioCue: Bool
    public let placement: RitualPacerPlacement
    public let todayCount: Int?
    public let snoozeMinutes: Int
    public let isExternal: Bool

    public init(
        id: UUID = UUID(),
        packID: UUID? = nil,
        packSlug: String? = nil,
        title: String,
        subtitle: String = "",
        symbolName: String = "circle.dotted.circle",
        phases: [PacerPhaseStepRecord],
        cycles: Int = 6,
        enableAudioCue: Bool = false,
        placement: RitualPacerPlacement = .screenCenter,
        todayCount: Int? = nil,
        snoozeMinutes: Int = 5,
        isExternal: Bool = false
    ) {
        self.id = id
        self.packID = packID
        self.packSlug = packSlug
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.phases = phases
        self.cycles = RitualPacerConfigRecord.clampCycles(cycles)
        self.enableAudioCue = enableAudioCue
        self.placement = placement
        self.todayCount = todayCount
        self.snoozeMinutes = snoozeMinutes
        self.isExternal = isExternal
    }
}

public struct ExternalStatusPillPayload: Sendable, Equatable {
    public let text: String
    public let symbolName: String?
    public let sourceLabel: String?
    public let updatedAt: Date

    public init(
        text: String,
        symbolName: String? = nil,
        sourceLabel: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.text = text
        self.symbolName = symbolName
        self.sourceLabel = sourceLabel
        self.updatedAt = updatedAt
    }
}

public struct RitualEvaluationContext: Sendable, Equatable {
    public var now: Date
    public var activeStageID: UUID?
    public var isMeetingActive: Bool
    public var isFormalSleepCurfewActive: Bool
    public var isSystemLockedOrAsleep: Bool
    public var idleSeconds: TimeInterval

    public init(
        now: Date = Date(),
        activeStageID: UUID? = nil,
        isMeetingActive: Bool = false,
        isFormalSleepCurfewActive: Bool = false,
        isSystemLockedOrAsleep: Bool = false,
        idleSeconds: TimeInterval = 0
    ) {
        self.now = now
        self.activeStageID = activeStageID
        self.isMeetingActive = isMeetingActive
        self.isFormalSleepCurfewActive = isFormalSleepCurfewActive
        self.isSystemLockedOrAsleep = isSystemLockedOrAsleep
        self.idleSeconds = idleSeconds
    }
}

public enum RitualPackEngineError: Error, Sendable, Equatable, LocalizedError {
    case packNotFound(String)
    case cannotDeleteBuiltIn(String)
    case controlPlaneDisabled
    case externalUISurfacesDisabled
    case curfewBlocked(String)
    case invalidExternalInput(String)
    case importFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .packNotFound(query):
            return "Ritual pack not found: '\(query)'."
        case let .cannotDeleteBuiltIn(name):
            return "Built-in module '\(name)' cannot be deleted; disable or reset it instead."
        case .controlPlaneDisabled:
            return "External control plane is disabled in Settings."
        case .externalUISurfacesDisabled:
            return "External UI surfaces are disabled in Settings."
        case let .curfewBlocked(reason):
            return reason
        case let .invalidExternalInput(reason):
            return reason
        case let .importFailed(reason):
            return "Failed to import ritual pack: \(reason)"
        }
    }
}

public enum RitualSurfaceSlot: Sendable, Equatable {
    case card
    case rim
    case pacer
    case any
}

// MARK: - RitualPackEngine

@MainActor
@Observable
public final class RitualPackEngine {
    public static let maxExternalTitleLength = 80
    public static let maxExternalBodyLength = 240
    public static let maxExternalPillLength = 40
    public static let continuousWorkIdleResetSeconds: TimeInterval = 300
    public static let dailyGraceWindowMinutes = 15
    public static let stageTransitionCooldownSeconds: TimeInterval = 60

    public private(set) var packs: [RitualPackRecord] = RitualPackRecord.builtInDefaults()
    public private(set) var journal: RitualPackJournalRecord = .empty
    public var controlPlaneEnabled: Bool = true
    public var externalUISurfacesEnabled: Bool = true
    public private(set) var pendingTransitionPackIDs: [UUID] = []

    public private(set) var activeCard: SurfaceCardPayload?
    public private(set) var activeRim: SurfaceRimPayload?
    public private(set) var activePacer: SurfacePacerPayload?
    public private(set) var externalStatusPill: ExternalStatusPillPayload?

    public private(set) var revision: UInt64 = 0
    public private(set) var lastLoadWarning: String?

    @ObservationIgnored
    public let store: any RitualPackStoring
    @ObservationIgnored
    private let calendar: Calendar
    @ObservationIgnored
    private let nowProvider: @Sendable () -> Date

    @ObservationIgnored
    public var onPresentationChanged: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onActionHookTriggered: (@MainActor (RitualActionHookRecord) -> Void)?
    @ObservationIgnored
    public var onEvent: (@MainActor (String, String, [String: String]) -> Void)?

    @ObservationIgnored
    private var lastTriggerAtByPackID: [UUID: Date] = [:]
    @ObservationIgnored
    private var lastDailyCycleKeyByPackID: [UUID: String] = [:]
    @ObservationIgnored
    private var snoozedUntilByPackID: [UUID: Date] = [:]
    @ObservationIgnored
    private var continuousWorkSecondsByPackID: [UUID: TimeInterval] = [:]
    @ObservationIgnored
    private var meetingDeferredPackIDs: Set<UUID> = []
    @ObservationIgnored
    private var lastSampleDate: Date?

    public var hasAnyActiveSurface: Bool {
        activeCard != nil || activeRim != nil || activePacer != nil
    }

    public init(
        store: any RitualPackStoring,
        calendar: Calendar = .current,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.calendar = calendar
        self.nowProvider = nowProvider
    }

    // MARK: - Load & Persist

    public func load() {
        let libResult = store.loadLibrary()
        let library = libResult.value
        packs = library.packs
        controlPlaneEnabled = library.controlPlaneEnabled
        externalUISurfacesEnabled = library.externalUISurfacesEnabled
        lastLoadWarning = libResult.warning

        let journalResult = store.loadJournal()
        journal = journalResult.value
        if lastLoadWarning == nil {
            lastLoadWarning = journalResult.warning
        }

        let now = nowProvider()
        lastSampleDate = now
        for pack in packs where lastTriggerAtByPackID[pack.id] == nil {
            lastTriggerAtByPackID[pack.id] = now
        }
        bumpRevision()
    }

    public func currentLibraryRecord() -> RitualPackLibraryRecord {
        RitualPackLibraryRecord(
            schemaVersion: RitualPackLibraryRecord.currentSchemaVersion,
            packs: packs,
            controlPlaneEnabled: controlPlaneEnabled,
            externalUISurfacesEnabled: externalUISurfacesEnabled
        )
    }

    public func applyLibrary(
        _ record: RitualPackLibraryRecord,
        persist: Bool = true,
        notifyPresentation: Bool = true
    ) {
        let merged = RitualPackLibraryRecord.mergingMissingBuiltIns(into: record.packs)
        packs = merged
        controlPlaneEnabled = record.controlPlaneEnabled
        externalUISurfacesEnabled = record.externalUISurfacesEnabled

        let enabledIDs = Set(merged.filter(\.enabled).map(\.id))
        let allIDs = Set(merged.map(\.id))

        // Prune stale scheduler state & active overlays for removed or disabled packs.
        pendingTransitionPackIDs.removeAll { !enabledIDs.contains($0) }
        meetingDeferredPackIDs = meetingDeferredPackIDs.intersection(enabledIDs)
        snoozedUntilByPackID = snoozedUntilByPackID.filter { enabledIDs.contains($0.key) }
        continuousWorkSecondsByPackID = continuousWorkSecondsByPackID.filter { enabledIDs.contains($0.key) }
        lastTriggerAtByPackID = lastTriggerAtByPackID.filter { allIDs.contains($0.key) }
        lastDailyCycleKeyByPackID = lastDailyCycleKeyByPackID.filter { allIDs.contains($0.key) }

        if let id = activeCard?.packID, !enabledIDs.contains(id) { activeCard = nil }
        if let id = activeRim?.packID, !enabledIDs.contains(id) { activeRim = nil }
        if let id = activePacer?.packID, !enabledIDs.contains(id) { activePacer = nil }

        if !controlPlaneEnabled || !externalUISurfacesEnabled {
            clearExternalSurfacesOnly()
        }
        if persist {
            persistLibraryFailSoft()
        }
        bumpRevision()
        if notifyPresentation {
            onPresentationChanged?()
        }
    }

    public func setControlPlanePolicies(
        controlPlaneEnabled: Bool,
        externalUISurfacesEnabled: Bool
    ) {
        self.controlPlaneEnabled = controlPlaneEnabled
        self.externalUISurfacesEnabled = externalUISurfacesEnabled
        if !controlPlaneEnabled || !externalUISurfacesEnabled {
            clearExternalSurfacesOnly()
        }
        persistLibraryFailSoft()
        bumpRevision()
        onPresentationChanged?()
    }

    // MARK: - Queries & CRUD

    public func pack(matching idOrSlug: String) -> RitualPackRecord? {
        let trimmed = idOrSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let uuid = UUID(uuidString: trimmed),
           let byID = packs.first(where: { $0.id == uuid }) {
            return byID
        }
        let lower = trimmed.lowercased()
        if let bySlug = packs.first(where: { $0.slug.lowercased() == lower }) {
            return bySlug
        }
        return packs.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
    }

    @discardableResult
    public func upsertPack(_ pack: RitualPackRecord) throws -> RitualPackRecord {
        var sanitized = try pack.validated()
        // Keep slug unique among distinct packs.
        if packs.contains(where: { $0.id != sanitized.id && $0.slug.lowercased() == sanitized.slug.lowercased() }) {
            sanitized.slug = makeUniqueSlug(base: sanitized.slug, excludingID: sanitized.id)
        }
        if let idx = packs.firstIndex(where: { $0.id == sanitized.id }) {
            packs[idx] = sanitized
        } else {
            packs.append(sanitized)
            lastTriggerAtByPackID[sanitized.id] = nowProvider()
        }
        persistLibraryFailSoft()
        bumpRevision()
        return sanitized
    }

    public func deletePack(id: UUID) throws {
        guard let target = packs.first(where: { $0.id == id }) else {
            throw RitualPackEngineError.packNotFound(id.uuidString)
        }
        guard !target.isBuiltIn else {
            throw RitualPackEngineError.cannotDeleteBuiltIn(target.name)
        }
        packs.removeAll { $0.id == id }
        pendingTransitionPackIDs.removeAll { $0 == id }
        meetingDeferredPackIDs.remove(id)
        lastTriggerAtByPackID.removeValue(forKey: id)
        lastDailyCycleKeyByPackID.removeValue(forKey: id)
        snoozedUntilByPackID.removeValue(forKey: id)
        continuousWorkSecondsByPackID.removeValue(forKey: id)
        let cleared = clearSurfaces(forPackID: id)
        persistLibraryFailSoft()
        bumpRevision()
        if cleared {
            onPresentationChanged?()
        }
    }

    @discardableResult
    public func setPackEnabled(_ enabled: Bool, matching idOrSlug: String) throws -> RitualPackRecord {
        guard let existing = pack(matching: idOrSlug),
              let idx = packs.firstIndex(where: { $0.id == existing.id }) else {
            throw RitualPackEngineError.packNotFound(idOrSlug)
        }
        packs[idx].enabled = enabled
        let now = nowProvider()
        var cleared = false
        if enabled {
            lastTriggerAtByPackID[existing.id] = now
            continuousWorkSecondsByPackID[existing.id] = 0
        } else {
            pendingTransitionPackIDs.removeAll { $0 == existing.id }
            meetingDeferredPackIDs.remove(existing.id)
            snoozedUntilByPackID.removeValue(forKey: existing.id)
            continuousWorkSecondsByPackID[existing.id] = 0
            cleared = clearSurfaces(forPackID: existing.id)
        }
        persistLibraryFailSoft()
        bumpRevision()
        if cleared {
            onPresentationChanged?()
        }
        onEvent?(
            enabled ? "pack.enabled" : "pack.disabled",
            "\(packs[idx].name) \(enabled ? "enabled" : "disabled")",
            ["slug": packs[idx].slug, "id": packs[idx].id.uuidString]
        )
        return packs[idx]
    }

    @discardableResult
    public func resetBuiltInPack(id: UUID) -> RitualPackRecord? {
        guard let builtIn = RitualPackRecord.builtInDefaults().first(where: { $0.id == id }),
              let idx = packs.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        packs[idx] = builtIn
        pendingTransitionPackIDs.removeAll { $0 == id }
        meetingDeferredPackIDs.remove(id)
        snoozedUntilByPackID.removeValue(forKey: id)
        continuousWorkSecondsByPackID[id] = 0
        let cleared = clearSurfaces(forPackID: id)
        persistLibraryFailSoft()
        bumpRevision()
        if cleared {
            onPresentationChanged?()
        }
        return builtIn
    }

    // MARK: - Portable Export / Import (256 KB Cap)

    public func exportPacksJSON(packID: UUID? = nil) throws -> Data {
        let selected: [RitualPackRecord]
        if let packID {
            guard let matched = packs.first(where: { $0.id == packID }) else {
                throw RitualPackEngineError.packNotFound(packID.uuidString)
            }
            selected = [matched]
        } else {
            selected = packs
        }
        let envelope = RitualPackExportEnvelope(exportedAt: nowProvider(), packs: selected)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }

    @discardableResult
    public func importPacksJSON(_ data: Data) throws -> [RitualPackRecord] {
        guard data.count <= RitualPackRecord.maxImportBytes else {
            throw RitualPackValidationError.payloadTooLarge(maxBytes: RitualPackRecord.maxImportBytes)
        }
        let decoder = DurableFile.makeISO8601Decoder()
        let rawPacks: [RitualPackRecord]
        if let envelope = try? decoder.decode(RitualPackExportEnvelope.self, from: data) {
            rawPacks = envelope.packs
        } else if let single = try? decoder.decode(RitualPackRecord.self, from: data) {
            rawPacks = [single]
        } else if let array = try? decoder.decode([RitualPackRecord].self, from: data) {
            rawPacks = array
        } else {
            throw RitualPackEngineError.importFailed("Invalid JSON structure.")
        }

        guard !rawPacks.isEmpty else {
            throw RitualPackValidationError.emptyImportList
        }

        var validated: [RitualPackRecord] = []
        for raw in rawPacks {
            validated.append(try raw.validated())
        }

        var imported: [RitualPackRecord] = []
        let now = nowProvider()
        for var candidate in validated {
            candidate.isBuiltIn = false
            if packs.contains(where: { $0.id == candidate.id }) {
                candidate.id = UUID()
            }
            if packs.contains(where: { $0.slug.lowercased() == candidate.slug.lowercased() }) {
                candidate.slug = makeUniqueSlug(base: candidate.slug, excludingID: candidate.id)
            }
            packs.append(candidate)
            lastTriggerAtByPackID[candidate.id] = now
            imported.append(candidate)
        }
        persistLibraryFailSoft()
        bumpRevision()
        return imported
    }

    // MARK: - Context-Aware Scheduler

    public func evaluateTick(context: RitualEvaluationContext) {
        let now = context.now
        let delta: TimeInterval
        if let previous = lastSampleDate {
            delta = min(max(0, now.timeIntervalSince(previous)), 300)
        } else {
            delta = 0
        }
        lastSampleDate = now

        // Sleep Curfew hard stop: clear non-sleep pack surfaces immediately and skip triggering.
        if context.isFormalSleepCurfewActive {
            let cleared = clearCurfewRestrictedSurfaces()
            if cleared {
                onPresentationChanged?()
            }
            return
        }

        // Expire finished rim glow automatically.
        if let rim = activeRim, now >= rim.endsAt {
            activeRim = nil
            bumpRevision()
            onPresentationChanged?()
        }

        // Pause continuous-work accumulation while locked or asleep.
        if context.isSystemLockedOrAsleep {
            return
        }

        // Accumulate or reset continuous work timers (pausing outside scoped Stages).
        for pack in packs where pack.enabled {
            if case .continuousWork = pack.trigger {
                if !pack.contextGuard.scopedStageIDs.isEmpty {
                    guard let activeStageID = context.activeStageID,
                          pack.contextGuard.scopedStageIDs.contains(activeStageID) else {
                        continue
                    }
                }
                if context.idleSeconds >= Self.continuousWorkIdleResetSeconds {
                    continuousWorkSecondsByPackID[pack.id] = 0
                } else {
                    continuousWorkSecondsByPackID[pack.id, default: 0] += delta
                }
            }
        }

        guard !hasAnyActiveSurface else { return }

        for pack in packs where pack.enabled {
            guard isEligibleNow(pack: pack, context: context) else { continue }
            guard isTriggerReady(pack: pack, now: now) else { continue }
            dispatchPackWithGuards(pack, context: context, source: "schedule")
            if hasAnyActiveSurface {
                break
            }
        }
    }

    public func handleStageSwitched(to stageID: UUID?, context: RitualEvaluationContext) {
        guard !context.isFormalSleepCurfewActive else {
            if clearCurfewRestrictedSurfaces() {
                onPresentationChanged?()
            }
            return
        }

        var updatedContext = context
        updatedContext.activeStageID = stageID

        // Flush first eligible queued pack awaiting stage transition.
        if !hasAnyActiveSurface {
            for queuedID in pendingTransitionPackIDs {
                guard let pack = packs.first(where: { $0.id == queuedID && $0.enabled }) else {
                    pendingTransitionPackIDs.removeAll { $0 == queuedID }
                    continue
                }
                guard isEligibleNow(pack: pack, context: updatedContext) else { continue }
                if pack.contextGuard.deferDuringMeeting && updatedContext.isMeetingActive {
                    meetingDeferredPackIDs.insert(pack.id)
                    continue
                }
                pendingTransitionPackIDs.removeAll { $0 == queuedID }
                meetingDeferredPackIDs.remove(queuedID)
                activatePack(pack, now: updatedContext.now, source: "stage_transition")
                return
            }
        }

        // Fire enabled .stageTransition packs (respecting 60s cooldown).
        if !hasAnyActiveSurface {
            for pack in packs where pack.enabled {
                guard case .stageTransition = pack.trigger else { continue }
                guard isEligibleNow(pack: pack, context: updatedContext) else { continue }
                if let last = lastTriggerAtByPackID[pack.id],
                   updatedContext.now.timeIntervalSince(last) < Self.stageTransitionCooldownSeconds {
                    continue
                }
                if pack.contextGuard.deferDuringMeeting && updatedContext.isMeetingActive {
                    meetingDeferredPackIDs.insert(pack.id)
                    continue
                }
                activatePack(pack, now: updatedContext.now, source: "stage_transition")
                return
            }
        }
    }

    public func handleMeetingEnded(context: RitualEvaluationContext) {
        guard !context.isFormalSleepCurfewActive, !context.isMeetingActive else { return }
        guard !hasAnyActiveSurface else { return }

        let deferred = Array(meetingDeferredPackIDs)
        for packID in deferred {
            guard let pack = packs.first(where: { $0.id == packID && $0.enabled }) else {
                meetingDeferredPackIDs.remove(packID)
                continue
            }
            guard isEligibleNow(pack: pack, context: context) else { continue }
            meetingDeferredPackIDs.remove(packID)
            pendingTransitionPackIDs.removeAll { $0 == packID }
            activatePack(pack, now: context.now, source: "meeting_end")
            return
        }
    }

    // MARK: - Explicit Trigger & Check-in

    @discardableResult
    public func triggerPack(
        matching idOrSlug: String,
        context: RitualEvaluationContext,
        source: String = "manual"
    ) throws -> RitualPackRecord {
        if context.isFormalSleepCurfewActive {
            throw RitualPackEngineError.curfewBlocked("Curfew active: ritual packs are blocked during Sleep Curfew.")
        }
        guard let matched = pack(matching: idOrSlug) else {
            throw RitualPackEngineError.packNotFound(idOrSlug)
        }
        activatePack(matched, now: context.now, source: source)
        return matched
    }

    public func startPacerFromActiveCard() {
        guard let card = activeCard,
              let packID = card.packID,
              let pack = packs.first(where: { $0.id == packID }),
              let pacer = pack.pacer,
              !pacer.phases.isEmpty else {
            return
        }
        activeCard = nil
        activePacer = SurfacePacerPayload(
            packID: pack.id,
            packSlug: pack.slug,
            title: pack.name,
            subtitle: pack.detail,
            symbolName: pack.symbolName,
            phases: pacer.phases,
            cycles: pacer.cycles,
            enableAudioCue: pacer.enableAudioCue,
            placement: pacer.placement,
            todayCount: todayCompletionCount(for: pack.id, now: nowProvider()),
            snoozeMinutes: pack.snoozeMinutes,
            isExternal: false
        )
        bumpRevision()
        onPresentationChanged?()
    }

    public func completeActivePack(
        surface: RitualSurfaceSlot = .any,
        source: String = "manual",
        at date: Date? = nil
    ) {
        let now = date ?? nowProvider()
        let resolved = resolveTargetSurface(surface)
        let packID = resolved.packID
        let packSlug = resolved.packSlug

        if let packID {
            let entry = RitualPackCompletionEntry(
                packID: packID,
                packSlug: packSlug,
                completedAt: now,
                source: source
            )
            journal.append(entry, now: now)
            persistJournalFailSoft()
            onEvent?(
                "pack.completed",
                "Completed \(packSlug)",
                ["slug": packSlug, "id": packID.uuidString, "todayCount": "\(todayCompletionCount(for: packID, now: now))"]
            )
        } else {
            onEvent?("ui.surface_completed", "Dismissed active surface", ["source": source])
        }

        clearSurfaceSlot(surface)
        bumpRevision()
        onPresentationChanged?()
    }

    public func snoozeActivePack(
        surface: RitualSurfaceSlot = .any,
        minutes: Int? = nil,
        at date: Date? = nil
    ) {
        let now = date ?? nowProvider()
        let resolved = resolveTargetSurface(surface)
        let snoozeMins = min(max(1, minutes ?? resolved.snoozeMinutes), 60)
        if let packID = resolved.packID {
            snoozedUntilByPackID[packID] = now.addingTimeInterval(TimeInterval(snoozeMins * 60))
            let slug = packs.first(where: { $0.id == packID })?.slug ?? packID.uuidString
            onEvent?(
                "pack.deferred",
                "Snoozed \(slug) for \(snoozeMins)m",
                ["slug": slug, "reason": "snoozed", "minutes": "\(snoozeMins)"]
            )
        }
        clearSurfaceSlot(surface)
        bumpRevision()
        onPresentationChanged?()
    }

    public func dismissCard(source: String = "manual") {
        guard activeCard != nil else { return }
        activeCard = nil
        onEvent?("ui.surface_dismissed", "Cleared active card", ["surface": "card", "source": source])
        bumpRevision()
        onPresentationChanged?()
    }

    public func dismissRim(source: String = "manual") {
        guard activeRim != nil else { return }
        activeRim = nil
        onEvent?("ui.surface_dismissed", "Cleared active rim", ["surface": "rim", "source": source])
        bumpRevision()
        onPresentationChanged?()
    }

    public func dismissPacer(source: String = "manual") {
        guard activePacer != nil else { return }
        activePacer = nil
        onEvent?("ui.surface_dismissed", "Cleared active pacer", ["surface": "pacer", "source": source])
        bumpRevision()
        onPresentationChanged?()
    }

    public func dismissActiveSurface(source: String = "manual") {
        let hadSurface = hasAnyActiveSurface
        activeCard = nil
        activePacer = nil
        activeRim = nil
        if hadSurface {
            onEvent?("ui.surface_dismissed", "Cleared active overlay", ["source": source])
            bumpRevision()
            onPresentationChanged?()
        }
    }

    private func resolveTargetSurface(_ slot: RitualSurfaceSlot) -> (packID: UUID?, packSlug: String, snoozeMinutes: Int) {
        let packID: UUID?
        let slug: String?
        let snooze: Int
        switch slot {
        case .card:
            packID = activeCard?.packID
            slug = activeCard?.packSlug
            snooze = activeCard?.snoozeMinutes ?? 5
        case .pacer:
            packID = activePacer?.packID
            slug = activePacer?.packSlug
            snooze = activePacer?.snoozeMinutes ?? 5
        case .rim:
            packID = activeRim?.packID
            slug = nil
            snooze = 5
        case .any:
            packID = activePacer?.packID ?? activeCard?.packID ?? activeRim?.packID
            slug = activePacer?.packSlug ?? activeCard?.packSlug
            snooze = activeCard?.snoozeMinutes ?? activePacer?.snoozeMinutes ?? 5
        }
        let resolvedSlug = slug
            ?? packID.flatMap { id in packs.first(where: { $0.id == id })?.slug }
            ?? "external"
        return (packID, resolvedSlug, snooze)
    }

    private func clearSurfaceSlot(_ slot: RitualSurfaceSlot) {
        switch slot {
        case .card: activeCard = nil
        case .rim: activeRim = nil
        case .pacer: activePacer = nil
        case .any:
            activeCard = nil
            activeRim = nil
            activePacer = nil
        }
    }

    @discardableResult
    private func clearSurfaces(forPackID packID: UUID) -> Bool {
        var changed = false
        if activeCard?.packID == packID { activeCard = nil; changed = true }
        if activeRim?.packID == packID { activeRim = nil; changed = true }
        if activePacer?.packID == packID { activePacer = nil; changed = true }
        return changed
    }

    public func todayCompletionCount(for packID: UUID, now: Date? = nil) -> Int {
        let ref = now ?? nowProvider()
        return journal.entries.reduce(0) { acc, entry in
            acc + ((entry.packID == packID && calendar.isDate(entry.completedAt, inSameDayAs: ref)) ? 1 : 0)
        }
    }

    public func sevenDayCompletionCount(for packID: UUID, now: Date? = nil) -> Int {
        let ref = now ?? nowProvider()
        let cutoff = ref.addingTimeInterval(-7 * 86_400)
        return journal.entries.reduce(0) { acc, entry in
            acc + ((entry.packID == packID && entry.completedAt >= cutoff) ? 1 : 0)
        }
    }

    // MARK: - External Control Plane UI Surface API

    public func presentExternalCard(
        title: String,
        body: String,
        symbolName: String = "bell.badge.fill",
        durationSeconds: Int? = 12,
        source: String = "cli",
        context: RitualEvaluationContext
    ) throws {
        try validateExternalUIPermissions(context: context)
        let cleanTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxExternalTitleLength))
        guard !cleanTitle.isEmpty else {
            throw RitualPackEngineError.invalidExternalInput("Notification title cannot be empty.")
        }
        let cleanBody = String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxExternalBodyLength))
        let cleanSymbol = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedDuration = durationSeconds.map { min(max(3, $0), 120) }

        activePacer = nil
        activeCard = SurfaceCardPayload(
            title: cleanTitle,
            body: cleanBody,
            symbolName: cleanSymbol.isEmpty ? "bell.badge.fill" : cleanSymbol,
            sourceLabel: source,
            todayCount: nil,
            snoozeMinutes: 5,
            hasPacer: false,
            autoDismissSeconds: clampedDuration,
            isExternal: true,
            createdAt: context.now
        )
        onEvent?("ui.surface_shown", cleanTitle, ["surface": "card", "source": source])
        bumpRevision()
        onPresentationChanged?()
    }

    public func presentExternalRim(
        text: String,
        tone: RitualRimTone = .accent,
        durationSeconds: Int = 8,
        source: String = "cli",
        context: RitualEvaluationContext
    ) throws {
        try validateExternalUIPermissions(context: context)
        let cleanText = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxExternalTitleLength))
        guard !cleanText.isEmpty else {
            throw RitualPackEngineError.invalidExternalInput("Rim text cannot be empty.")
        }
        let clampedDuration = min(max(3, durationSeconds), 120)
        activeRim = SurfaceRimPayload(
            text: cleanText,
            tone: tone,
            durationSeconds: clampedDuration,
            endsAt: context.now.addingTimeInterval(TimeInterval(clampedDuration)),
            isExternal: true
        )
        onEvent?("ui.surface_shown", cleanText, ["surface": "rim", "tone": tone.rawValue, "source": source])
        bumpRevision()
        onPresentationChanged?()
    }

    public func presentExternalPacer(
        title: String,
        phases: [PacerPhaseStepRecord],
        cycles: Int = 4,
        enableAudioCue: Bool = false,
        placement: RitualPacerPlacement = .screenCenter,
        source: String = "cli",
        context: RitualEvaluationContext
    ) throws {
        try validateExternalUIPermissions(context: context)
        let cleanTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxExternalTitleLength))
        guard !cleanTitle.isEmpty else {
            throw RitualPackEngineError.invalidExternalInput("Pacer title cannot be empty.")
        }
        guard !phases.isEmpty, phases.count <= RitualPacerConfigRecord.maxPhases else {
            throw RitualPackEngineError.invalidExternalInput("Pacer requires between 1 and \(RitualPacerConfigRecord.maxPhases) phases.")
        }
        activeCard = nil
        activePacer = SurfacePacerPayload(
            title: cleanTitle,
            subtitle: "",
            symbolName: "circle.dotted.circle",
            phases: phases,
            cycles: RitualPacerConfigRecord.clampCycles(cycles),
            enableAudioCue: enableAudioCue,
            placement: placement,
            todayCount: nil,
            snoozeMinutes: 5,
            isExternal: true
        )
        onEvent?("ui.surface_shown", cleanTitle, ["surface": "pacer", "placement": placement.rawValue, "source": source])
        bumpRevision()
        onPresentationChanged?()
    }

    public func setExternalPill(
        text: String,
        symbolName: String? = nil,
        source: String = "cli",
        context: RitualEvaluationContext
    ) throws {
        try validateExternalUIPermissions(context: context)
        let cleanText = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxExternalPillLength))
        guard !cleanText.isEmpty else {
            throw RitualPackEngineError.invalidExternalInput("Pill text cannot be empty.")
        }
        externalStatusPill = ExternalStatusPillPayload(
            text: cleanText,
            symbolName: symbolName,
            sourceLabel: source,
            updatedAt: context.now
        )
        onEvent?("ui.surface_shown", cleanText, ["surface": "pill", "source": source])
        bumpRevision()
        onPresentationChanged?()
    }

    public func clearExternalPill() {
        guard externalStatusPill != nil else { return }
        externalStatusPill = nil
        bumpRevision()
        onPresentationChanged?()
    }

    public func enforceCurfewIfNeeded(isFormalSleepCurfewActive: Bool) {
        guard isFormalSleepCurfewActive else { return }
        if clearCurfewRestrictedSurfaces() {
            onPresentationChanged?()
        }
    }

    public func performSafeRecovery() {
        activeCard = nil
        activeRim = nil
        activePacer = nil
        externalStatusPill = nil
        pendingTransitionPackIDs.removeAll()
        meetingDeferredPackIDs.removeAll()
        bumpRevision()
        onPresentationChanged?()
    }

    // MARK: - Private Helpers

    private func validateExternalUIPermissions(context: RitualEvaluationContext) throws {
        guard controlPlaneEnabled else {
            throw RitualPackEngineError.controlPlaneDisabled
        }
        guard externalUISurfacesEnabled else {
            throw RitualPackEngineError.externalUISurfacesDisabled
        }
        if context.isFormalSleepCurfewActive {
            throw RitualPackEngineError.curfewBlocked("Curfew active: external UI surfaces are blocked during Sleep Curfew.")
        }
    }

    private func clearExternalSurfacesOnly() {
        var changed = false
        if activeCard?.isExternal == true { activeCard = nil; changed = true }
        if activeRim?.isExternal == true { activeRim = nil; changed = true }
        if activePacer?.isExternal == true { activePacer = nil; changed = true }
        if externalStatusPill != nil { externalStatusPill = nil; changed = true }
        if changed { bumpRevision() }
    }

    private func clearCurfewRestrictedSurfaces() -> Bool {
        var changed = false
        if activeCard != nil { activeCard = nil; changed = true }
        if activeRim != nil { activeRim = nil; changed = true }
        if activePacer != nil { activePacer = nil; changed = true }
        if externalStatusPill != nil { externalStatusPill = nil; changed = true }
        if changed { bumpRevision() }
        return changed
    }

    private func isEligibleNow(pack: RitualPackRecord, context: RitualEvaluationContext) -> Bool {
        if let snoozedUntil = snoozedUntilByPackID[pack.id], context.now < snoozedUntil {
            return false
        }
        let comps = calendar.dateComponents([.weekday, .hour, .minute], from: context.now)
        let weekday = comps.weekday ?? 1
        // Match DailyRhythmScheduler Apple Calendar weekday numbering (1=Sun...7=Sat).
        guard pack.activeWeekdays.contains(weekday) else {
            return false
        }

        let currentMinute = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        if !Self.isMinuteInWindow(currentMinute, start: pack.activeWindowStartMinutes, end: pack.activeWindowEndMinutes) {
            return false
        }

        if !pack.contextGuard.scopedStageIDs.isEmpty {
            guard let activeStageID = context.activeStageID,
                  pack.contextGuard.scopedStageIDs.contains(activeStageID) else {
                return false
            }
        }
        return true
    }

    private func isTriggerReady(pack: RitualPackRecord, now: Date) -> Bool {
        switch pack.trigger {
        case let .dailyTime(targetMinutes):
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
            let currentMinute = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
            guard currentMinute >= targetMinutes,
                  currentMinute <= targetMinutes + Self.dailyGraceWindowMinutes else {
                return false
            }
            let cycleKey = "\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)-\(targetMinutes)"
            return lastDailyCycleKeyByPackID[pack.id] != cycleKey

        case let .interval(minutes):
            let last = lastTriggerAtByPackID[pack.id] ?? now
            return now.timeIntervalSince(last) >= TimeInterval(minutes * 60)

        case let .continuousWork(minutes):
            return (continuousWorkSecondsByPackID[pack.id] ?? 0) >= TimeInterval(minutes * 60)

        case .stageTransition, .manual:
            return false
        }
    }

    private func dispatchPackWithGuards(
        _ pack: RitualPackRecord,
        context: RitualEvaluationContext,
        source: String
    ) {
        if pack.contextGuard.deferDuringMeeting && context.isMeetingActive {
            enqueuePending(pack.id)
            meetingDeferredPackIDs.insert(pack.id)
            markTriggerConsumed(pack, now: context.now)
            onEvent?("pack.deferred", "Deferred \(pack.name) during meeting", ["slug": pack.slug, "reason": "meeting"])
            return
        }
        if pack.contextGuard.deferUntilStageTransition {
            enqueuePending(pack.id)
            markTriggerConsumed(pack, now: context.now)
            onEvent?(
                "pack.deferred",
                "Queued \(pack.name) until next Stage switch",
                ["slug": pack.slug, "reason": "awaiting_stage_transition"]
            )
            return
        }
        activatePack(pack, now: context.now, source: source)
    }

    private func activatePack(_ pack: RitualPackRecord, now: Date, source: String) {
        markTriggerConsumed(pack, now: now)
        let todayCount = todayCompletionCount(for: pack.id, now: now)

        switch pack.presentation {
        case .floatingCard:
            activePacer = nil
            activeCard = SurfaceCardPayload(
                packID: pack.id,
                packSlug: pack.slug,
                title: pack.name,
                body: pack.detail,
                symbolName: pack.symbolName,
                sourceLabel: pack.slug,
                todayCount: todayCount,
                snoozeMinutes: pack.snoozeMinutes,
                hasPacer: (pack.pacer?.phases.isEmpty == false),
                autoDismissSeconds: nil,
                isExternal: false,
                createdAt: now
            )

        case .rimGlow:
            activeRim = SurfaceRimPayload(
                packID: pack.id,
                text: pack.name,
                tone: pack.rimTone,
                durationSeconds: pack.rimDurationSeconds,
                endsAt: now.addingTimeInterval(TimeInterval(pack.rimDurationSeconds)),
                isExternal: false
            )

        case .pacerRing:
            if let pacer = pack.pacer, !pacer.phases.isEmpty {
                activeCard = nil
                activePacer = SurfacePacerPayload(
                    packID: pack.id,
                    packSlug: pack.slug,
                    title: pack.name,
                    subtitle: pack.detail,
                    symbolName: pack.symbolName,
                    phases: pacer.phases,
                    cycles: pacer.cycles,
                    enableAudioCue: pacer.enableAudioCue,
                    placement: pacer.placement,
                    todayCount: todayCount,
                    snoozeMinutes: pack.snoozeMinutes,
                    isExternal: false
                )
            } else {
                activeCard = SurfaceCardPayload(
                    packID: pack.id,
                    packSlug: pack.slug,
                    title: pack.name,
                    body: pack.detail,
                    symbolName: pack.symbolName,
                    sourceLabel: pack.slug,
                    todayCount: todayCount,
                    snoozeMinutes: pack.snoozeMinutes,
                    hasPacer: false,
                    autoDismissSeconds: nil,
                    isExternal: false,
                    createdAt: now
                )
            }
        }

        if pack.actionHook.kind != .none {
            onActionHookTriggered?(pack.actionHook)
        }

        onEvent?(
            "pack.triggered",
            "Triggered \(pack.name)",
            ["slug": pack.slug, "id": pack.id.uuidString, "presentation": pack.presentation.rawValue, "source": source]
        )
        bumpRevision()
        onPresentationChanged?()
    }

    private func markTriggerConsumed(_ pack: RitualPackRecord, now: Date) {
        lastTriggerAtByPackID[pack.id] = now
        continuousWorkSecondsByPackID[pack.id] = 0
        if case let .dailyTime(targetMinutes) = pack.trigger {
            let comps = calendar.dateComponents([.year, .month, .day], from: now)
            let cycleKey = "\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)-\(targetMinutes)"
            lastDailyCycleKeyByPackID[pack.id] = cycleKey
        }
    }

    private func enqueuePending(_ id: UUID) {
        if !pendingTransitionPackIDs.contains(id) {
            pendingTransitionPackIDs.append(id)
        }
    }

    private func makeUniqueSlug(base: String, excludingID: UUID) -> String {
        let root = base.isEmpty ? "custom-pack" : base
        var idx = 2
        while packs.contains(where: { $0.id != excludingID && $0.slug.lowercased() == "\(root)-\(idx)".lowercased() }) {
            idx += 1
        }
        return "\(root)-\(idx)"
    }

    private static func isMinuteInWindow(_ minute: Int, start: Int, end: Int) -> Bool {
        if start == end {
            return true
        }
        if start < end {
            return minute >= start && minute <= end
        }
        return minute >= start || minute <= end
    }

    private func bumpRevision() {
        revision &+= 1
    }

    private func persistLibraryFailSoft() {
        do {
            try store.saveLibrary(currentLibraryRecord())
        } catch {
            OpenStageLog.app.warning("RitualPackStore saveLibrary failed: \(error.localizedDescription)")
        }
    }

    private func persistJournalFailSoft() {
        do {
            try store.saveJournal(journal)
        } catch {
            OpenStageLog.app.warning("RitualPackStore saveJournal failed: \(error.localizedDescription)")
        }
    }
}
