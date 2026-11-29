@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Foundation
import Testing

@Suite("E2E Bootstrap Linkage")
struct E2EStubTests {
    @Test("All 6 SwiftPM modules link and basic M0 contracts operate")
    func allTargetsLinkAndOperate() throws {
        #expect(OpenStageLayoutModule.moduleIdentifier == "OpenStageLayout")
        #expect(OpenStageCoreModule.moduleIdentifier == "OpenStageCore")
        #expect(OpenStageLog.subsystem == "com.openstage.macos")

        let router = URLSchemeRouter()
        let route = try router.parse(URL(string: "openstage://onboarding")!)
        #expect(route == .openOnboarding)
    }
}
