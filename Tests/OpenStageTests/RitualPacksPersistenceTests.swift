import Foundation
@testable import OpenStagePersistence
import Testing

@Suite("Ritual Packs Persistence & Backup Compatibility")
struct RitualPacksPersistenceTests {
    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-ritual-persist-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Built-in defaults include all 6 declarative packs with deterministic UUIDs and disabled initial state")
    func builtInDefaultsAreValidAndDisabled() throws {
        let defaults = RitualPackRecord.builtInDefaults()
        #expect(defaults.count == 6)
        #expect(Set(defaults.map(\.id)).count == 6)
        #expect(Set(defaults.map(\.slug)).count == 6)

        for pack in defaults {
            let validated = try pack.validated()
            #expect(validated.isBuiltIn == true)
            #expect(validated.enabled == false)
            #expect(validated.contextGuard.respectSleepCurfew == true)
        }

        let kegel = try #require(defaults.first(where: { $0.slug == "kegel-pacer" }))
        #expect(kegel.presentation == .pacerRing)
        #expect(kegel.pacer?.phases.count == 2)
        #expect(kegel.pacer?.cycles == 8)
        #expect(kegel.pacer?.placement == .followCursor)
        #expect(kegel.contextGuard.deferDuringMeeting == true)
        #expect(kegel.contextGuard.deferUntilStageTransition == true)

        let stretch = try #require(defaults.first(where: { $0.slug == "micro-stretch" }))
        #expect(stretch.pacer?.placement == .screenCenter)
    }

    @Test("Legacy kegel-pacer JSON without placement upgrades to followCursor while explicit screenCenter and non-kegel packs are preserved")
    func legacyPlacementUpgradeAndPreservation() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        func encodeWithoutPlacement(_ pack: RitualPackRecord) throws -> Data {
            let data = try encoder.encode(pack)
            var obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            if var pacer = obj["pacer"] as? [String: Any] {
                pacer.removeValue(forKey: "placement")
                obj["pacer"] = pacer
            }
            return try JSONSerialization.data(withJSONObject: obj)
        }

        // Legacy kegel-pacer omitting placement -> upgrades to .followCursor
        let kegel = try #require(RitualPackRecord.builtInDefaults().first(where: { $0.slug == "kegel-pacer" }))
        let decodedLegacyKegel = try decoder.decode(RitualPackRecord.self, from: try encodeWithoutPlacement(kegel))
        #expect(decodedLegacyKegel.pacer?.placement == .followCursor)

        // Explicit null placement on kegel-pacer -> treated as absent and upgrades to .followCursor
        let kegelData = try encoder.encode(kegel)
        var kegelObj = try #require(try JSONSerialization.jsonObject(with: kegelData) as? [String: Any])
        if var pacer = kegelObj["pacer"] as? [String: Any] {
            pacer["placement"] = NSNull()
            kegelObj["pacer"] = pacer
        }
        let nullPlacementData = try JSONSerialization.data(withJSONObject: kegelObj)
        let decodedNullKegel = try decoder.decode(RitualPackRecord.self, from: nullPlacementData)
        #expect(decodedNullKegel.pacer?.placement == .followCursor)

        // Explicit screenCenter on kegel-pacer -> honored
        var explicitCenterKegel = kegel
        explicitCenterKegel.pacer?.placement = .screenCenter
        let decodedExplicit = try decoder.decode(RitualPackRecord.self, from: try encoder.encode(explicitCenterKegel))
        #expect(decodedExplicit.pacer?.placement == .screenCenter)

        // Legacy non-kegel pacer omitting placement -> stays .screenCenter
        let stretch = try #require(RitualPackRecord.builtInDefaults().first(where: { $0.slug == "micro-stretch" }))
        let decodedLegacyStretch = try decoder.decode(RitualPackRecord.self, from: try encodeWithoutPlacement(stretch))
        #expect(decodedLegacyStretch.pacer?.placement == .screenCenter)
    }

    @Test("Validation rejects empty name, invalid trigger ranges, empty weekdays, and pacer without phases")
    func validationRejectsInvalidPacks() throws {
        var emptyName = RitualPackRecord.builtInDefaults()[0]
        emptyName.name = "   "
        #expect(throws: RitualPackValidationError.emptyName) {
            _ = try emptyName.validated()
        }

        var badInterval = RitualPackRecord.builtInDefaults()[0]
        badInterval.trigger = .interval(minutes: 2)
        #expect(throws: RitualPackValidationError.invalidInterval(2)) {
            _ = try badInterval.validated()
        }

        var badDaily = RitualPackRecord.builtInDefaults()[1]
        badDaily.trigger = .dailyTime(minutesFromMidnight: 1440)
        #expect(throws: RitualPackValidationError.invalidDailyTime(1440)) {
            _ = try badDaily.validated()
        }

        var badWeekdays = RitualPackRecord.builtInDefaults()[1]
        badWeekdays.activeWeekdays = []
        #expect(throws: RitualPackValidationError.emptyWeekdays) {
            _ = try badWeekdays.validated()
        }

        var missingPacer = RitualPackRecord.builtInDefaults()[0]
        missingPacer.pacer = nil
        #expect(throws: RitualPackValidationError.pacerRequiresPhases) {
            _ = try missingPacer.validated()
        }
    }

    @Test("RitualPackStore round-trips library & journal and quarantines corrupt files")
    func storeRoundTripAndQuarantine() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppSupportPaths(rootURL: root)
        let store = RitualPackStore(paths: paths)

        // Missing files return defaults cleanly
        #expect(store.loadLibrary().value.packs.count == 6)
        #expect(store.loadJournal().value.entries.isEmpty)

        // Save custom pack + enable kegel
        var library = RitualPackLibraryRecord.default
        library.packs[0].enabled = true
        library.packs.append(
            RitualPackRecord(
                slug: "tea-break",
                name: "喝茶",
                detail: "起身泡一杯茶",
                symbolName: "cup.and.saucer.fill",
                category: .health,
                isBuiltIn: false,
                enabled: true,
                trigger: .interval(minutes: 60),
                presentation: .floatingCard
            )
        )
        try store.saveLibrary(library)
        let reloaded = store.loadLibrary()
        #expect(reloaded.quarantinedURL == nil)
        #expect(reloaded.value.packs.count == 7)
        #expect(reloaded.value.packs.first(where: { $0.slug == "kegel-pacer" })?.enabled == true)

        // Journal pruning respects retentionDays and maxEntries
        let now = Date()
        var journal = RitualPackJournalRecord.empty
        journal.append(
            RitualPackCompletionEntry(
                packID: RitualPackRecord.kegelPacerID,
                packSlug: "kegel-pacer",
                completedAt: now.addingTimeInterval(-35 * 86_400)
            ),
            now: now
        )
        for i in 0..<2_005 {
            journal.append(
                RitualPackCompletionEntry(
                    packID: RitualPackRecord.kegelPacerID,
                    packSlug: "kegel-pacer",
                    completedAt: now.addingTimeInterval(Double(i - 2_005))
                ),
                now: now
            )
        }
        #expect(journal.entries.count == RitualPackJournalRecord.maxEntries)
        try store.saveJournal(journal)
        #expect(store.loadJournal().value.entries.count == RitualPackJournalRecord.maxEntries)

        // Corrupt library JSON gets quarantined and falls back to defaults
        try Data("{corrupt json".utf8).write(to: paths.ritualPacksConfigURL)
        let recovered = store.loadLibrary()
        #expect(recovered.quarantinedURL != nil)
        #expect(recovered.value.packs.count == 6)
    }

    @Test("SettingsBackupDocument decodes legacy JSON lacking ritualPacks and round-trips ritualPacks")
    func settingsBackupCompatibilityAndRoundTrip() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = SettingsBackupService()

        // Round-trip with ritualPacks present
        var lib = RitualPackLibraryRecord.default
        lib.controlPlaneEnabled = false
        lib.packs[0].enabled = true
        let doc = SettingsBackupDocument(appVersion: "0.0.1", ritualPacks: lib)
        let exportURL = root.appendingPathComponent("backup.json")
        try service.export(document: doc, to: exportURL)
        let imported = try service.importDocument(from: exportURL)
        #expect(imported.ritualPacks?.controlPlaneEnabled == false)
        #expect(imported.ritualPacks?.packs.first(where: { $0.slug == "kegel-pacer" })?.enabled == true)

        // Ephemeral runtime files rejected
        let eventsURL = root.appendingPathComponent("events.sock")
        #expect(throws: SettingsBackupError.ephemeralRuntimeFileRejected(filename: "events.sock")) {
            try service.export(document: doc, to: eventsURL)
        }
        let journalURL = root.appendingPathComponent("ritual-packs-journal.json")
        #expect(throws: SettingsBackupError.ephemeralRuntimeFileRejected(filename: "ritual-packs-journal.json")) {
            try service.export(document: doc, to: journalURL)
        }

        // Legacy backup without ritualPacks key decodes cleanly with nil
        let rawData = try Data(contentsOf: exportURL)
        var obj = try #require(try JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        obj.removeValue(forKey: "ritualPacks")
        let legacyData = try JSONSerialization.data(withJSONObject: obj)
        let legacyURL = root.appendingPathComponent("legacy-backup.json")
        try legacyData.write(to: legacyURL)
        let importedLegacy = try service.importDocument(from: legacyURL)
        #expect(importedLegacy.ritualPacks == nil)
    }

    @Test("RitualPackExportEnvelope round-trips portable JSON")
    func exportEnvelopeRoundTrip() throws {
        let kegel = RitualPackRecord.builtInDefaults()[0]
        let envelope = RitualPackExportEnvelope(exportedAt: Date(timeIntervalSince1970: 1_700_000_000), packs: [kegel])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(envelope)
        let decoded = try DurableFile.makeISO8601Decoder().decode(RitualPackExportEnvelope.self, from: data)
        #expect(decoded.packs.count == 1)
        #expect(decoded.packs[0].slug == "kegel-pacer")
    }
}
