import Foundation
import os
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Testing

private final class MockPackHTTPTransport: HTTPTransporting, @unchecked Sendable {
    var responseBody: Data
    var statusCode: Int = 200
    init(responseBody: Data) {
        self.responseBody = responseBody
    }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let resp = HTTPURLResponse(
            url: request.url ?? URL(string: "https://api.openai.com/v1/chat/completions")!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (responseBody, resp)
    }
}

private final class InMemoryPackSecretStore: SecretStoring, @unchecked Sendable {
    private var storage: [String: Data] = [:]
    func saveSecret(_ data: Data, account: String) throws { storage[account] = data }
    func loadSecret(account: String) throws -> Data? { storage[account] }
    func deleteSecret(account: String) throws { storage.removeValue(forKey: account) }
    func hasSecret(account: String) -> Bool { storage[account] != nil }
}

private final class InMemoryRitualPackStore: RitualPackStoring, @unchecked Sendable {
    var library: RitualPackLibraryRecord = .default
    var journal: RitualPackJournalRecord = .empty
    func loadLibrary() -> RitualPackLoadResult<RitualPackLibraryRecord> { .init(value: library) }
    func saveLibrary(_ library: RitualPackLibraryRecord) throws { self.library = library }
    func loadJournal() -> RitualPackLoadResult<RitualPackJournalRecord> { .init(value: journal) }
    func saveJournal(_ journal: RitualPackJournalRecord) throws { self.journal = journal }
}

@Suite("RitualPackEngine Scheduler, Guards, Surfaces & AI Generator")
@MainActor
struct RitualPackEngineAndAITests {
    private func makeDate(year: Int = 2026, month: Int = 12, day: Int = 28, hour: Int = 11, minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return Calendar.current.date(from: comps) ?? Date()
    }

    @Test("Kegel pack defers during meeting, waits for stage transition, and flushes on stage switch")
    func meetingAndStageTransitionDeferral() throws {
        let store = InMemoryRitualPackStore()
        let clock = OSAllocatedUnfairLock<Date>(initialState: makeDate(hour: 10, minute: 0))
        let engine = RitualPackEngine(store: store, nowProvider: { clock.withLock { $0 } })
        engine.load()

        var emittedEvents: [String] = []
        engine.onEvent = { type, _, _ in emittedEvents.append(type) }

        _ = try engine.setPackEnabled(true, matching: "kegel-pacer")

        // Advance past 45-minute interval while meeting is active
        clock.withLock { $0 = $0.addingTimeInterval(46 * 60) }
        var now = clock.withLock { $0 }
        engine.evaluateTick(context: RitualEvaluationContext(now: now, isMeetingActive: true))
        #expect(engine.hasAnyActiveSurface == false)
        #expect(engine.pendingTransitionPackIDs.contains(RitualPackRecord.kegelPacerID))
        #expect(emittedEvents.contains("pack.deferred"))

        // End meeting -> flushes kegel-pacer into cursor-following pacerRing
        engine.handleMeetingEnded(context: RitualEvaluationContext(now: now, isMeetingActive: false))
        #expect(engine.activePacer?.packSlug == "kegel-pacer")
        #expect(engine.activePacer?.placement == .followCursor)
        #expect(engine.pendingTransitionPackIDs.isEmpty)

        // Complete pacer -> increments today count
        engine.completeActivePack(at: now)
        #expect(engine.activePacer == nil)
        #expect(engine.todayCompletionCount(for: RitualPackRecord.kegelPacerID, now: now) == 1)
        #expect(emittedEvents.contains("pack.completed"))

        // Next interval outside meeting still queues for stage transition
        clock.withLock { $0 = $0.addingTimeInterval(46 * 60) }
        now = clock.withLock { $0 }
        engine.evaluateTick(context: RitualEvaluationContext(now: now, isMeetingActive: false))
        #expect(engine.hasAnyActiveSurface == false)
        #expect(engine.pendingTransitionPackIDs.contains(RitualPackRecord.kegelPacerID))

        // Switching stage flushes queued pack
        engine.handleStageSwitched(to: UUID(), context: RitualEvaluationContext(now: now))
        #expect(engine.activePacer?.packSlug == "kegel-pacer")
    }

    @Test("Sleep Curfew clears active surfaces and blocks manual trigger and external UI calls")
    func sleepCurfewHardBlock() throws {
        let store = InMemoryRitualPackStore()
        let now = makeDate(hour: 23, minute: 30)
        let engine = RitualPackEngine(store: store, nowProvider: { now })
        engine.load()

        _ = try engine.triggerPack(matching: "lunch-break", context: RitualEvaluationContext(now: now))
        #expect(engine.activeCard != nil)

        engine.evaluateTick(context: RitualEvaluationContext(now: now, isFormalSleepCurfewActive: true))
        #expect(engine.hasAnyActiveSurface == false)

        #expect(throws: RitualPackEngineError.self) {
            _ = try engine.triggerPack(
                matching: "kegel-pacer",
                context: RitualEvaluationContext(now: now, isFormalSleepCurfewActive: true)
            )
        }
        #expect(throws: RitualPackEngineError.self) {
            try engine.presentExternalRim(
                text: "Ping",
                context: RitualEvaluationContext(now: now, isFormalSleepCurfewActive: true)
            )
        }
        #expect(throws: RitualPackEngineError.self) {
            try engine.setExternalPill(
                text: "Busy",
                context: RitualEvaluationContext(now: now, isFormalSleepCurfewActive: true)
            )
        }
    }

    @Test("Export and import deduplicates slugs and rejects oversized payloads")
    func portableImportExport() throws {
        let store = InMemoryRitualPackStore()
        let engine = RitualPackEngine(store: store)
        engine.load()

        let data = try engine.exportPacksJSON(packID: RitualPackRecord.kegelPacerID)
        let imported = try engine.importPacksJSON(data)
        #expect(imported.count == 1)
        #expect(imported[0].isBuiltIn == false)
        #expect(imported[0].id != RitualPackRecord.kegelPacerID)
        #expect(imported[0].slug == "kegel-pacer-2")

        let oversized = Data(repeating: 0x61, count: RitualPackRecord.maxImportBytes + 1)
        #expect(throws: RitualPackValidationError.payloadTooLarge(maxBytes: RitualPackRecord.maxImportBytes)) {
            _ = try engine.importPacksJSON(oversized)
        }
    }

    @Test("Stage scoping pauses continuous work outside scoped stage")
    func stageScopingAndContinuousWork() throws {
        let store = InMemoryRitualPackStore()
        let codeStageID = UUID()
        let mediaStageID = UUID()
        let clock = OSAllocatedUnfairLock<Date>(initialState: makeDate(hour: 10, minute: 0))
        let engine = RitualPackEngine(store: store, nowProvider: { clock.withLock { $0 } })
        engine.load()

        let scopedPack = RitualPackRecord(
            slug: "focus-stretch",
            name: "编码拉伸",
            detail: "站起来活动一下",
            category: .exercise,
            enabled: true,
            trigger: .continuousWork(minutes: 10),
            presentation: .floatingCard,
            contextGuard: RitualContextGuardRecord(
                deferDuringMeeting: false,
                deferUntilStageTransition: false,
                scopedStageIDs: [codeStageID]
            )
        )
        _ = try engine.upsertPack(scopedPack)

        // Advance inside media stage -> must not trigger
        clock.withLock { $0 = $0.addingTimeInterval(300) }
        engine.evaluateTick(context: RitualEvaluationContext(now: clock.withLock { $0 }, activeStageID: mediaStageID))
        clock.withLock { $0 = $0.addingTimeInterval(300) }
        engine.evaluateTick(context: RitualEvaluationContext(now: clock.withLock { $0 }, activeStageID: mediaStageID))
        #expect(engine.activeCard == nil)

        // Advance inside code stage -> triggers after 10 minutes
        clock.withLock { $0 = $0.addingTimeInterval(300) }
        engine.evaluateTick(context: RitualEvaluationContext(now: clock.withLock { $0 }, activeStageID: codeStageID))
        #expect(engine.activeCard == nil)
        clock.withLock { $0 = $0.addingTimeInterval(300) }
        engine.evaluateTick(context: RitualEvaluationContext(now: clock.withLock { $0 }, activeStageID: codeStageID))
        #expect(engine.activeCard?.packSlug == "focus-stretch")
    }

    @Test("Weekday restriction uses Apple Calendar 1=Sun..7=Sat: Mon-Fri skips Sunday and fires Monday")
    func weekdayUsesAppleCalendarSemantics() throws {
        let store = InMemoryRitualPackStore()
        // 2026-12-27 is Sunday (weekday == 1); 2026-12-28 is Monday (weekday == 2)
        let sunday = makeDate(year: 2026, month: 12, day: 27, hour: 12, minute: 0)
        let monday = makeDate(year: 2026, month: 12, day: 28, hour: 12, minute: 0)
        let clock = OSAllocatedUnfairLock<Date>(initialState: sunday)
        let engine = RitualPackEngine(store: store, nowProvider: { clock.withLock { $0 } })
        engine.load()

        let monFriPack = RitualPackRecord(
            slug: "weekday-lunch",
            name: "工作日午饭",
            detail: "Mon-Fri lunch",
            category: .meal,
            enabled: true,
            trigger: .dailyTime(minutesFromMidnight: 12 * 60),
            activeWindowStartMinutes: 11 * 60,
            activeWindowEndMinutes: 14 * 60,
            activeWeekdays: Set(2...6),
            presentation: .floatingCard,
            contextGuard: RitualContextGuardRecord(deferDuringMeeting: false, deferUntilStageTransition: false)
        )
        _ = try engine.upsertPack(monFriPack)

        engine.evaluateTick(context: RitualEvaluationContext(now: sunday))
        #expect(engine.activeCard == nil)

        clock.withLock { $0 = monday }
        engine.evaluateTick(context: RitualEvaluationContext(now: monday))
        #expect(engine.activeCard?.packSlug == "weekday-lunch")
    }

    @Test("Offline fallback and mocked BYOAI transport generate valid RitualPackRecord")
    func aiGeneratorOfflineAndMockedHTTP() async throws {
        let offline = RitualPackAIGenerator.generateOfflineFallback(
            prompt: "工作日 10-18点 每45分钟提肛 收缩5秒 放松5秒 8组 开会延后 切舞台再弹",
            useChinese: true
        )
        #expect(offline.category == .health)
        #expect(offline.presentation == .pacerRing)
        #expect(offline.activeWeekdays == Set(2...6))
        #expect(offline.activeWindowStartMinutes == 600)
        #expect(offline.activeWindowEndMinutes == 1080)
        #expect(offline.pacer?.phases.count == 2)
        #expect(offline.pacer?.cycles == 8)
        #expect(offline.pacer?.placement == .followCursor)
        #expect(offline.contextGuard.deferDuringMeeting == true)
        #expect(offline.contextGuard.deferUntilStageTransition == true)

        let offlineCenteredKegel = RitualPackAIGenerator.generateOfflineFallback(
            prompt: "每45分钟提肛 屏幕居中",
            useChinese: true
        )
        #expect(offlineCenteredKegel.pacer?.placement == .screenCenter)

        let offlineNotCenteredKegel = RitualPackAIGenerator.generateOfflineFallback(
            prompt: "每45分钟提肛 不要居中",
            useChinese: true
        )
        #expect(offlineNotCenteredKegel.pacer?.placement == .followCursor)

        let offlineCursorStretch = RitualPackAIGenerator.generateOfflineFallback(
            prompt: "每60分钟拉伸 跟随鼠标",
            useChinese: true
        )
        #expect(offlineCursorStretch.pacer?.placement == .followCursor)

        // Mocked BYOAI HTTP response returning JSON pack
        let packJSON = """
        {"slug":"tea-time","name":"Tea Break","detail":"Brew green tea","symbolName":"cup.and.saucer.fill","category":"health","enabled":true,"trigger":{"kind":"interval","minutes":60},"activeWindowStartMinutes":540,"activeWindowEndMinutes":1080,"activeWeekdays":[1,2,3,4,5],"presentation":"floatingCard","rimTone":"warm","rimDurationSeconds":10,"pacer":null,"contextGuard":{"deferDuringMeeting":true,"deferUntilStageTransition":false,"scopedStageIDs":[],"respectSleepCurfew":false},"snoozeMinutes":5}
        """
        let openAIResponse: [String: Any] = [
            "choices": [["message": ["content": packJSON]]]
        ]
        let responseData = try JSONSerialization.data(withJSONObject: openAIResponse)
        let secretStore = InMemoryPackSecretStore()
        let transport = BYOAIStagingTransport(
            secretStore: secretStore,
            httpTransport: MockPackHTTPTransport(responseBody: responseData)
        )
        try transport.saveAPIKey("sk-test-1234567890", for: .openAI)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-ai-pack-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let promptLibrary = AIPromptLibrary(paths: AppSupportPaths(rootURL: root))
        try promptLibrary.updateProviderSettings(provider: .openAI, endpointURLString: nil, modelIdentifier: "gpt-4o-mini")

        let result = await RitualPackAIGenerator.generate(
            prompt: "Remind me to drink tea every hour",
            transport: transport,
            promptLibrary: promptLibrary,
            useChinese: false
        )
        #expect(result.usedAI == true)
        #expect(result.pack.slug == "tea-time")
        // Security invariant: respectSleepCurfew always coerced to true
        #expect(result.pack.contextGuard.respectSleepCurfew == true)

        // Ensure "20-20-20 护眼" does not falsely parse activeWindow 20:00-20:00
        let eyeCare = RitualPackAIGenerator.generateOfflineFallback(prompt: "20-20-20 护眼提醒", useChinese: true)
        #expect(eyeCare.activeWindowStartMinutes == 9 * 60)
        #expect(eyeCare.activeWindowEndMinutes == 21 * 60 + 30)
    }

    @Test("Scoped rim dismissal does not wipe active pacer, and disabling/deleting active pack clears its overlay")
    func scopedSurfaceDismissalAndPackLifecycleCleanup() throws {
        let store = InMemoryRitualPackStore()
        let now = makeDate(hour: 11, minute: 0)
        let engine = RitualPackEngine(store: store, nowProvider: { now })
        engine.load()

        _ = try engine.triggerPack(matching: "kegel-pacer", context: RitualEvaluationContext(now: now))
        try engine.presentExternalRim(text: "Build OK", context: RitualEvaluationContext(now: now))
        #expect(engine.activePacer != nil)
        #expect(engine.activeRim != nil)

        engine.dismissRim(source: "rim_expired")
        #expect(engine.activeRim == nil)
        #expect(engine.activePacer?.packSlug == "kegel-pacer")

        _ = try engine.setPackEnabled(false, matching: "kegel-pacer")
        #expect(engine.activePacer == nil)

        let custom = try engine.upsertPack(
            RitualPackRecord(
                slug: "temp-card",
                name: "Temp",
                enabled: true,
                trigger: .manual,
                presentation: .floatingCard
            )
        )
        _ = try engine.triggerPack(matching: custom.id.uuidString, context: RitualEvaluationContext(now: now))
        #expect(engine.activeCard?.packID == custom.id)
        try engine.deletePack(id: custom.id)
        #expect(engine.activeCard == nil)
    }
}
