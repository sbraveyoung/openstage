@testable import OpenStagePersistence
@testable import OpenStageSystem
import Foundation
import Testing

@Suite("M1 Display Persistence (Nicknames & Spacing)")
struct DisplayPersistenceTests {
    private func makeTempPaths() throws -> (AppSupportPaths, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageM1Display-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (AppSupportPaths(rootURL: dir), dir)
    }

    @Test("MonitorNicknameStore uses AppSupportPaths.monitorNicknamesURL, trims whitespace, persists & removes empty")
    func nicknameStoreLifecycle() throws {
        let (paths, dir) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = MutableClock()
        let store = MonitorNicknameStore(paths: paths, now: { clock.now })
        #expect(store.fileURL == paths.monitorNicknamesURL)

        try store.load()
        #expect(store.allNicknames().isEmpty)

        let fp = DisplayFingerprint(displayUUID: "UUID-1", hardwareSerial: "SER-100", vendorID: 0x10AC, modelID: 0x436A)
        try store.setNickname("  Studio Left  ", for: fp)
        #expect(store.nickname(for: fp) == "Studio Left")

        let reloaded = MonitorNicknameStore(paths: paths, now: { clock.now })
        try reloaded.load()
        #expect(reloaded.nickname(for: fp) == "Studio Left")

        // Setting whitespace-only removes nickname cleanly.
        try reloaded.setNickname("   ", for: fp)
        #expect(reloaded.nickname(for: fp) == nil)
        #expect(reloaded.allNicknames().isEmpty)
    }

    @Test("MonitorNicknameStore quarantines corrupt files and rejects unsupported future schema versions")
    func nicknameStoreQuarantineAndFutureSchema() throws {
        let (paths, dir) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("{corrupt json".utf8).write(to: paths.monitorNicknamesURL)
        let store = MonitorNicknameStore(paths: paths)
        try store.load()
        #expect(store.allNicknames().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.monitorNicknamesURL.path))

        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries.contains(where: { $0.contains(".corrupt") }))

        let future = MonitorNicknamesDocument(
            schemaVersion: MonitorNicknamesDocument.currentSchemaVersion + 10,
            nicknamesByStableKey: ["k": "v"]
        )
        try DurableFile().writeAtomically(future, to: paths.monitorNicknamesURL)
        #expect(throws: SchemaError.unsupportedFutureVersion(
            found: MonitorNicknamesDocument.currentSchemaVersion + 10,
            maxSupported: MonitorNicknamesDocument.currentSchemaVersion
        )) {
            try store.load()
        }
    }

    @Test("DisplaySpacingConfiguration clamps negative values, resolves overrides, and falls back to default")
    func spacingConfigLifecycle() throws {
        let (paths, dir) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: dir) }

        let clock = MutableClock()
        let defaultRule = DisplaySpacingRule(
            outerInsets: DisplayEdgeInsets(top: 8, left: 8, bottom: 8, right: 8),
            innerGap: 10
        )
        let config = DisplaySpacingConfiguration(
            fileURL: paths.displaySpacingURL,
            defaultRule: defaultRule,
            now: { clock.now }
        )
        try config.load()
        #expect(config.defaultRule() == defaultRule)

        let fp1 = DisplayFingerprint(displayUUID: "D1", hardwareSerial: "S1", vendorID: 0x10AC, modelID: 0x0001)
        let fp2 = DisplayFingerprint(displayUUID: "D2", hardwareSerial: "S2", vendorID: 0x10AC, modelID: 0x0002)

        let clampedRule = DisplaySpacingRule(
            outerInsets: DisplayEdgeInsets(top: -12, left: 20, bottom: 16, right: -4),
            innerGap: -8
        )
        #expect(clampedRule.outerInsets == DisplayEdgeInsets(top: 0, left: 20, bottom: 16, right: 0))
        #expect(clampedRule.innerGap == 0)

        try config.setRule(clampedRule, for: fp1)
        #expect(config.effectiveRule(for: fp1) == clampedRule)
        #expect(config.effectiveRule(for: fp2) == defaultRule)

        let updatedDefault = DisplaySpacingRule(outerInsets: .uniform(4), innerGap: 6)
        try config.setDefaultRule(updatedDefault)

        let reloaded = DisplaySpacingConfiguration(paths: paths, defaultRule: .zero)
        try reloaded.load()
        #expect(reloaded.defaultRule() == updatedDefault)
        #expect(reloaded.effectiveRule(for: fp1) == clampedRule)
        #expect(reloaded.effectiveRule(for: fp2) == updatedDefault)

        // Removing override restores default fallback.
        try reloaded.setRule(nil, for: fp1)
        #expect(reloaded.ruleOverride(for: fp1) == nil)
        #expect(reloaded.effectiveRule(for: fp1) == updatedDefault)
    }

    @Test("DisplaySpacingConfiguration quarantines corrupt JSON and rejects unsupported future versions")
    func spacingConfigQuarantineAndFutureSchema() throws {
        let (paths, dir) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("not-json".utf8).write(to: paths.displaySpacingURL)
        let config = DisplaySpacingConfiguration(paths: paths, defaultRule: DisplaySpacingRule(outerInsets: .uniform(6), innerGap: 4))
        try config.load()
        #expect(config.defaultRule().innerGap == 4)
        let entries = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(entries.contains(where: { $0.contains(".corrupt") }))

        let future = DisplaySpacingDocument(
            schemaVersion: DisplaySpacingDocument.currentSchemaVersion + 5,
            defaultRule: .zero
        )
        try DurableFile().writeAtomically(future, to: paths.displaySpacingURL)
        #expect(throws: SchemaError.unsupportedFutureVersion(
            found: DisplaySpacingDocument.currentSchemaVersion + 5,
            maxSupported: DisplaySpacingDocument.currentSchemaVersion
        )) {
            try config.load()
        }
    }
}
