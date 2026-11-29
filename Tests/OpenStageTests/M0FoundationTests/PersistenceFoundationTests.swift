@testable import OpenStagePersistence
import Foundation
import Security
import Testing

private struct TestVersionedDocument: SchemaVersioned, Equatable {
    static var currentSchemaVersion: Int { 2 }
    var schemaVersion: Int
    var title: String
    var count: Int
}

private struct LegacyV1Document: Codable {
    let schemaVersion: Int
    let label: String
}

private struct LegacyV1TitleDocument: Codable {
    let schemaVersion: Int
    let oldTitle: String
}

@Suite("M0 Persistence Foundation")
struct PersistenceFoundationTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("AppSupportPaths derives all R4 persistence locations under custom root")
    func appSupportPathsDerivation() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppSupportPaths(rootURL: root)
        try paths.ensureDirectoriesExist()

        let setupID = UUID()
        #expect(FileManager.default.fileExists(atPath: paths.rootURL.path))
        #expect(FileManager.default.fileExists(atPath: paths.savedSetupsDirectory.path))
        #expect(paths.savedSetupURL(id: setupID).lastPathComponent == "\(setupID.uuidString).json")
        #expect(paths.stageStoreJournalURL.lastPathComponent == "stage-store.journal.json")
        #expect(paths.windowStashJournalURL.lastPathComponent == "window-stash.journal.json")
        #expect(paths.windowStashLockURL.lastPathComponent == "window-stash.journal.json.lock")
        #expect(paths.workspaceCheckpointURL.lastPathComponent == "workspace-checkpoint.json")
        #expect(paths.tabbedPresetsURL.lastPathComponent == "tabbed-presets.json")
        #expect(paths.snapWheelConfigURL.lastPathComponent == "snap-wheel.json")
        #expect(paths.appRoutingRulesURL.lastPathComponent == "app-routing-rules.json")
        #expect(paths.userActionsURL.lastPathComponent == "user-actions.json")
        #expect(paths.aiPromptsURL.lastPathComponent == "ai-prompts.json")
    }

    @Test("DurableFile writes atomically, overwrites cleanly, and leaves zero temp files")
    func durableFileAtomicWriteAndOverwrite() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("nested/state.json")
        let durable = DurableFile()

        let missing: TestVersionedDocument? = try durable.readVersionedOrQuarantine(
            TestVersionedDocument.self,
            from: targetURL
        )
        #expect(missing == nil)

        let first = TestVersionedDocument(schemaVersion: 2, title: "alpha", count: 1)
        try durable.writeAtomically(first, to: targetURL)
        #expect(try durable.readVersionedOrQuarantine(TestVersionedDocument.self, from: targetURL) == first)

        let second = TestVersionedDocument(schemaVersion: 2, title: "beta", count: 42)
        try durable.writeAtomically(second, to: targetURL)
        #expect(try durable.readVersionedOrQuarantine(TestVersionedDocument.self, from: targetURL) == second)

        let parentEntries = try FileManager.default.contentsOfDirectory(atPath: targetURL.deletingLastPathComponent().path)
        #expect(parentEntries == ["state.json"])
    }

    @Test("DurableFile quarantines corrupt JSON with timestamped .corrupt suffix")
    func durableFileQuarantinesCorruptPayload() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("corrupt.json")
        try Data("{ invalid json !!!".utf8).write(to: targetURL)

        let durable = DurableFile()
        let outcome = try durable.readVersionedOrQuarantineWithOutcome(
            TestVersionedDocument.self,
            from: targetURL
        )

        switch outcome {
        case let .quarantined(quarantineURL, reason):
            #expect(!reason.isEmpty)
            #expect(quarantineURL.lastPathComponent.hasPrefix("corrupt.json."))
            #expect(quarantineURL.lastPathComponent.hasSuffix(".corrupt"))
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
            #expect(!FileManager.default.fileExists(atPath: targetURL.path))
        default:
            Issue.record("Expected quarantined outcome, got \(outcome)")
        }
    }

    @Test("SchemaVersioned preserves future versions and supports legacy migration")
    func schemaVersionedFutureGuardAndLegacyMigration() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let durable = DurableFile()

        let futureURL = dir.appendingPathComponent("future.json")
        let futureDoc = TestVersionedDocument(schemaVersion: 99, title: "future", count: 7)
        try durable.writeAtomically(futureDoc, to: futureURL)

        #expect(throws: SchemaError.unsupportedFutureVersion(found: 99, maxSupported: 2)) {
            _ = try durable.readVersionedOrQuarantine(TestVersionedDocument.self, from: futureURL)
        }
        #expect(FileManager.default.fileExists(atPath: futureURL.path))

        let legacyURL = dir.appendingPathComponent("legacy.json")
        let legacyDoc = LegacyV1Document(schemaVersion: 1, label: "migrated-name")
        try durable.writeAtomically(legacyDoc, to: legacyURL)

        #expect(throws: SchemaError.legacyVersionRequiresMigration(found: 1, current: 2)) {
            _ = try durable.readVersionedOrQuarantine(TestVersionedDocument.self, from: legacyURL)
        }

        let migrated = try durable.readVersionedOrQuarantine(TestVersionedDocument.self, from: legacyURL) { version, data in
            #expect(version == 1)
            let v1 = try JSONDecoder().decode(LegacyV1Document.self, from: data)
            return TestVersionedDocument(schemaVersion: 2, title: v1.label, count: 0)
        }
        #expect(migrated == TestVersionedDocument(schemaVersion: 2, title: "migrated-name", count: 0))
    }

    @Test("DurableFile quarantines corrupt legacy payload when migration throws DecodingError")
    func durableFileQuarantinesCorruptLegacyMigrationPayload() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let corruptLegacyURL = dir.appendingPathComponent("corrupt-legacy.json")
        let corruptPayload = Data(#"{"schemaVersion":1,"oldTitle":12345}"#.utf8)
        try corruptPayload.write(to: corruptLegacyURL)

        let durable = DurableFile()
        let outcome = try durable.readVersionedOrQuarantineWithOutcome(
            TestVersionedDocument.self,
            from: corruptLegacyURL
        ) { _, data in
            let legacy = try JSONDecoder().decode(LegacyV1TitleDocument.self, from: data)
            return TestVersionedDocument(schemaVersion: 2, title: legacy.oldTitle, count: 0)
        }

        switch outcome {
        case let .quarantined(quarantineURL, reason):
            #expect(!reason.isEmpty)
            #expect(quarantineURL.lastPathComponent.hasPrefix("corrupt-legacy.json."))
            #expect(quarantineURL.lastPathComponent.hasSuffix(".corrupt"))
            #expect(FileManager.default.fileExists(atPath: quarantineURL.path))
            #expect(!FileManager.default.fileExists(atPath: corruptLegacyURL.path))
            #expect(try Data(contentsOf: quarantineURL) == corruptPayload)
        default:
            Issue.record("Expected quarantined outcome for corrupt legacy payload, got \(outcome)")
        }
    }

    @Test("SecretStoring protocol roundtrip and KeychainSecretStore status mapping")
    func keychainStoreProtocolAndStatusMapping() throws {
        let store = InMemorySecretStore()
        #expect(try store.loadStringSecret(account: "openai") == nil)

        try store.saveStringSecret("sk-test-1234", account: "openai")
        #expect(try store.loadStringSecret(account: "openai") == "sk-test-1234")

        try store.saveStringSecret("sk-test-5678", account: "openai")
        #expect(try store.loadStringSecret(account: "openai") == "sk-test-5678")

        try store.deleteSecret(account: "openai")
        #expect(try store.loadStringSecret(account: "openai") == nil)

        #expect(KeychainSecretStore.mapStatus(errSecSuccess) == nil)
        #expect(KeychainSecretStore.mapStatus(errSecMissingEntitlement) == .missingEntitlement)
        #expect(KeychainSecretStore.mapStatus(errSecInteractionNotAllowed) == .interactionNotAllowed)
        #expect(KeychainSecretStore.mapStatus(errSecParam) == .invalidParameters)
        #expect(KeychainSecretStore.mapStatus(-12345) == .unexpectedStatus(-12345))
    }

    @Test("CoreTypes equality, Codable roundtrip, and DisplayFingerprint stableKey")
    func coreTypesBehavior() throws {
        let stageID = StageID()
        let windowID = WindowID(4096)
        let fpWithSerial = DisplayFingerprint(
            displayUUID: "UUID-1",
            hardwareSerial: "SN98765",
            vendorID: 0x05AC,
            modelID: 0x9227
        )
        let fpWithoutSerial = DisplayFingerprint(displayUUID: "UUID-ONLY", hardwareSerial: "   ")

        #expect(fpWithSerial.stableKey == "05ac:9227:SN98765")
        #expect(fpWithoutSerial.stableKey == "UUID-ONLY")
        #expect(DefaultWindowMode.allCases == [.native, .bentoBox, .tabbedLayout])

        let encodedStage = try JSONEncoder().encode(stageID)
        let decodedStage = try JSONDecoder().decode(StageID.self, from: encodedStage)
        #expect(decodedStage == stageID)

        let encodedWindow = try JSONEncoder().encode(windowID)
        let decodedWindow = try JSONDecoder().decode(WindowID.self, from: encodedWindow)
        #expect(decodedWindow == windowID)
    }
}
