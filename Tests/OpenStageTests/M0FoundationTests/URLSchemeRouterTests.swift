@testable import OpenStage
import OpenStagePersistence
import OpenStageSystem
import Foundation
import Testing

@Suite("M0 URLSchemeRouter")
struct URLSchemeRouterTests {
    private let router = URLSchemeRouter()

    @Test("Parses all 14 settings panels including kebab-case aliases")
    func parsesAllSettingsPanels() throws {
        #expect(try router.parse(URL(string: "openstage://settings")!) == .openSettings(panel: nil))

        let expectedPairs: [(String, SettingsPanelRoute)] = [
            ("general", .general),
            ("stages", .stages),
            ("workspaces", .workspaces),
            ("snap-wheel", .snapWheel),
            ("snapWheel", .snapWheel),
            ("switcher", .switcher),
            ("bento-box", .bentoBox),
            ("tiling", .tiling),
            ("ai-staging", .aiStaging),
            ("apps", .apps),
            ("exclude-apps", .excludeApps),
            ("app-routing", .appRouting),
            ("monitors", .monitors),
            ("shortcuts", .shortcuts),
            ("update-support", .updateSupport)
        ]

        for (slug, expected) in expectedPairs {
            let route = try router.parse(URL(string: "openstage://settings/\(slug)")!)
            #expect(route == .openSettings(panel: expected))
        }
    }

    @Test("Parses stage, workspace, snap 16 zones, tile, layout, and overlay routes")
    func parsesCoreAndLayoutRoutes() throws {
        let id = UUID()
        #expect(try router.parse(URL(string: "openstage://stage/switch?id=\(id.uuidString)")!) == .switchStage(.id(id)))
        #expect(try router.parse(URL(string: "openstage://stage/switch?name=Work")!) == .switchStage(.name("Work")))
        #expect(try router.parse(URL(string: "openstage://stage/switch?index=2")!) == .switchStage(.index(2)))
        #expect(try router.parse(URL(string: "openstage://stage/next")!) == .switchStage(.next))
        #expect(try router.parse(URL(string: "openstage://stage/previous")!) == .switchStage(.previous))
        #expect(try router.parse(URL(string: "openstage://stage/last")!) == .switchStage(.last))
        #expect(try router.parse(URL(string: "openstage://stage/create?name=Coding&mode=bentoBox")!) == .createStage(name: "Coding", mode: .bentoBox))
        #expect(try router.parse(URL(string: "openstage://stage/rename?name=Focus")!) == .renameStage(id: nil, name: "Focus"))
        #expect(try router.parse(URL(string: "openstage://stage/close?id=\(id.uuidString)")!) == .closeStage(id: id))
        #expect(try router.parse(URL(string: "openstage://stages-bar/toggle")!) == .toggleStagesBar)

        #expect(try router.parse(URL(string: "openstage://workspace/restore?name=Morning")!) == .restoreWorkspace(id: nil, name: "Morning"))
        #expect(try router.parse(URL(string: "openstage://workspace/save?name=Evening")!) == .saveWorkspace(name: "Evening"))

        #expect(SnapZoneRoute.allCases.count == 17)
        for zone in SnapZoneRoute.allCases {
            #expect(try router.parse(URL(string: "openstage://snap/\(zone.rawValue)")!) == .snapWindow(zone: zone))
        }
        #expect(try router.parse(URL(string: "openstage://snap/left-two-thirds")!) == .snapWindow(zone: .leftTwoThirds))

        #expect(try router.parse(URL(string: "openstage://tile/auto")!) == .tileAction(.auto))
        #expect(try router.parse(URL(string: "openstage://tile/toggle")!) == .tileAction(.toggle))
        #expect(try router.parse(URL(string: "openstage://tile/retile")!) == .tileAction(.retile))
        #expect(try router.parse(URL(string: "openstage://layout/mode?mode=tabbedLayout")!) == .setLayoutMode(.tabbedLayout))
        #expect(try router.parse(URL(string: "openstage://layout/mode?value=native")!) == .setLayoutMode(.native))
        #expect(try router.parse(URL(string: "openstage://layout/undo")!) == .undoLayout)
    }

    @Test("Parses switcher, snapwheel, ai-staging, actions, permissions, onboarding, and backup routes")
    func parsesProductAndSystemRoutes() throws {
        #expect(try router.parse(URL(string: "openstage://switcher/show")!) == .showSwitcher(appOnly: false))
        #expect(try router.parse(URL(string: "openstage://switcher/show?scope=app")!) == .showSwitcher(appOnly: true))
        #expect(try router.parse(URL(string: "openstage://snap-wheel/show")!) == .showSnapWheel)
        #expect(try router.parse(URL(string: "openstage://ai-staging/open?prompt=Arrange%20coding")!) == .openAIStaging(prompt: "Arrange coding"))
        #expect(try router.parse(URL(string: "openstage://action/run?name=LaunchIDE")!) == .runUserAction(id: nil, name: "LaunchIDE"))
        #expect(try router.parse(URL(string: "openstage://onboarding")!) == .openOnboarding)
        #expect(try router.parse(URL(string: "openstage://permissions")!) == .openPermissions(kind: nil))
        #expect(try router.parse(URL(string: "openstage://permissions/screen-recording")!) == .openPermissions(kind: .screenRecording))
        #expect(try router.parse(URL(string: "openstage://backup/export")!) == .exportBackup)
        #expect(try router.parse(URL(string: "openstage://backup/import?path=%2FUsers%2Fdemo%2Fbackup.json")!) == .importBackup(path: "/Users/demo/backup.json"))
    }

    @Test("Rejects invalid schemes, unknown hosts, missing params, and bad values")
    func rejectsInvalidURLs() {
        #expect(throws: URLRouteError.unsupportedScheme("https")) {
            _ = try router.parse(URL(string: "https://settings")!)
        }
        #expect(throws: URLRouteError.unknownHost("unknown")) {
            _ = try router.parse(URL(string: "openstage://unknown")!)
        }
        #expect(throws: URLRouteError.missingRequiredParameter("id|name|index")) {
            _ = try router.parse(URL(string: "openstage://stage/switch")!)
        }
        #expect(throws: URLRouteError.invalidParameterValue(name: "panel", value: "billing")) {
            _ = try router.parse(URL(string: "openstage://settings/billing")!)
        }
        #expect(throws: URLRouteError.invalidParameterValue(name: "zone", value: "ninthDimension")) {
            _ = try router.parse(URL(string: "openstage://snap/ninthDimension")!)
        }
        #expect(throws: URLRouteError.missingRequiredParameter("path")) {
            _ = try router.parse(URL(string: "openstage://backup/import")!)
        }
    }

    @Test("Rejects unexpected trailing path segments across all routes")
    func rejectsTrailingPathSegments() {
        let invalidTrailingURLs = [
            "openstage://settings/general/unexpected",
            "openstage://stage/next/unexpected",
            "openstage://stage/switch/extra?name=Work",
            "openstage://stages-bar/toggle/unexpected/extra",
            "openstage://workspace/save/unexpected",
            "openstage://snap/left-half/unexpected",
            "openstage://tile/auto/unexpected",
            "openstage://layout/undo/unexpected",
            "openstage://switcher/show/unexpected",
            "openstage://snap-wheel/show/unexpected",
            "openstage://ai-staging/open/unexpected",
            "openstage://action/run/unexpected?name=Demo",
            "openstage://onboarding/unexpected",
            "openstage://permissions/accessibility/unexpected",
            "openstage://backup/export/unexpected"
        ]

        for rawURL in invalidTrailingURLs {
            do {
                let parsed = try router.parse(URL(string: rawURL)!)
                Issue.record("Expected URLRouteError.unknownSubcommand for '\(rawURL)', got \(parsed)")
            } catch let error as URLRouteError {
                guard case .unknownSubcommand = error else {
                    Issue.record("Expected .unknownSubcommand for '\(rawURL)', got \(error)")
                    continue
                }
            } catch {
                Issue.record("Unexpected error for '\(rawURL)': \(error)")
            }
        }
    }
}
