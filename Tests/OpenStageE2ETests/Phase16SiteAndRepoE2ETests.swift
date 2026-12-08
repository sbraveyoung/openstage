@testable import OpenStageSystem
import Foundation
import Testing

@Suite("Phase 16: Open-Source Repo Docs & Static Website E2E Tests (#31-#32)", .serialized)
@MainActor
struct Phase16SiteAndRepoE2ETests {

    // MARK: - Helpers

    private var repoRootURL: URL {
        E2EM8AppHarness.repositoryRootURL()
    }

    private var siteRootURL: URL {
        repoRootURL.appendingPathComponent("site", isDirectory: true)
    }

    private func readRepoFile(_ relativePath: String) throws -> String {
        let url = repoRootURL.appendingPathComponent(relativePath, isDirectory: false)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func nodeExecutablePath() -> String? {
        for candidate in ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private func regexCaptures(pattern: String, in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges >= 2,
                  let captureRange = Range(match.range(at: 1), in: text) else {
                return nil
            }
            return String(text[captureRange])
        }
    }

    // MARK: - Feature #31: Open-Source Repo Docs & CI

    @Test("T1-P16-F31-01: LICENSE exists and contains GNU GPL v3.0 text")
    func tier1LicenseIsGPLv3() throws {
        let license = try readRepoFile("LICENSE")
        #expect(license.contains("GNU GENERAL PUBLIC LICENSE"))
        #expect(license.contains("Version 3, 29 June 2007"))
        #expect(license.contains("Free Software Foundation"))
    }

    @Test("T1-P16-F31-02: README.md and README.zh-CN.md use versionless titles and document repo URL, GPL-3.0, and cross-links")
    func tier1ReadmesDocumentMetadataAndCrossLink() throws {
        let readmeEn = try readRepoFile("README.md")
        let readmeZh = try readRepoFile("README.zh-CN.md")

        #expect(readmeEn.contains("README.zh-CN.md"))
        #expect(readmeZh.contains("README.md"))

        for doc in [readmeEn, readmeZh] {
            let firstLine = doc.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces)
            #expect(firstLine == "# OpenStage")
            #expect(doc.contains("https://github.com/sbraveyoung/openstage"))
            #expect(doc.contains("https://sbraveyoung.github.io/openstage/"))
            #expect(doc.contains("GPL-3.0"))
            #expect(doc.contains("com.openstage.macos"))
            #expect(doc.contains("openstage://"))
        }
    }

    @Test("T1-P16-F31-03: CONTRIBUTING.md documents 6-target DAG, R5.1-R5.5, L10n parity, and build/test gates")
    func tier1ContributingDocumentsArchitectureAndGates() throws {
        let contributing = try readRepoFile("CONTRIBUTING.md")
        for token in [
            "https://github.com/sbraveyoung/openstage",
            "GPL-3.0",
            "OpenStagePersistence",
            "OpenStageSystem",
            "OpenStageLayout",
            "OpenStageCore",
            "OpenStageUI",
            "R5.1",
            "R5.5",
            "Localizable.strings",
            "swift test",
            "build_app.sh",
            "verify_e2e.sh"
        ] {
            #expect(contributing.contains(token), "CONTRIBUTING.md missing '\(token)'")
        }
    }

    @Test("T1-P16-F31-04: deploy-pages.yml configures GitHub Pages upload of raw site/ artifact")
    func tier1DeployPagesWorkflowConfig() throws {
        let workflow = try readRepoFile(".github/workflows/deploy-pages.yml")
        for token in [
            "workflow_dispatch",
            "contents: read",
            "pages: write",
            "id-token: write",
            "actions/checkout@v4",
            "actions/configure-pages@v5",
            "actions/upload-pages-artifact@v3",
            "path: site",
            "actions/deploy-pages@v4"
        ] {
            #expect(workflow.contains(token), "deploy-pages.yml missing '\(token)'")
        }
    }

    @Test("T1-P16-F31-05: .gitignore excludes build artifacts, logs, and local env files")
    func tier1GitignoreExcludesBuildAndLogs() throws {
        let gitignore = try readRepoFile(".gitignore")
        let lines = Set(gitignore.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) })
        for expected in [".DS_Store", ".build/", ".swiftpm/", "build/", "*.log", ".env", ".env.local"] {
            #expect(lines.contains(expected), ".gitignore missing '\(expected)'")
        }
    }

    @Test("T2-P16-F31-01: Zero commercial paywall claims in repo docs, LICENSE, site HTML/llms, and CI")
    func tier2RepoDocsFreeOfCommercialResidue() throws {
        let siteEntries = try FileManager.default.contentsOfDirectory(atPath: siteRootURL.path)
            .filter { $0.hasSuffix(".html") || ($0.hasPrefix("llms") && $0.hasSuffix(".txt")) }
            .sorted()
            .map { "site/\($0)" }
        #expect(siteEntries.contains("site/index.html"))
        #expect(siteEntries.contains("site/docs.html"))
        #expect(siteEntries.contains("site/llms.txt"))
        #expect(siteEntries.contains("site/llms-zh.txt"))

        let files = ["LICENSE", "README.md", "README.zh-CN.md", "CONTRIBUTING.md", ".github/workflows/deploy-pages.yml"] + siteEntries
        let forbidden = ["paddle.com", "gumroad", "license key", "buy pro"]
        for path in files {
            let content = try readRepoFile(path)
                .lowercased()
                .replacingOccurrences(of: "no license keys", with: "")
                .replacingOccurrences(of: "no license key", with: "")
                .replacingOccurrences(of: "zero license keys", with: "")
                .replacingOccurrences(of: "zero license key", with: "")
            for marker in forbidden {
                #expect(!content.contains(marker), "Forbidden '\(marker)' in \(path)")
            }
        }
    }

    @Test("T2-P16-F31-02: deploy-pages.yml performs zero npm/node/bundler build steps")
    func tier2DeployPagesHasZeroBundlerSteps() throws {
        let workflow = try readRepoFile(".github/workflows/deploy-pages.yml").lowercased()
        for banned in ["npm ", "yarn ", "pnpm ", "vite", "webpack", "actions/setup-node"] {
            #expect(!workflow.contains(banned), "Unexpected bundler step '\(banned)' in deploy-pages.yml")
        }
    }

    @Test("T2-P16-F31-03: .gitignore never ignores site/, Sources/, Resources/, Tests/, docs/, or LICENSE")
    func tier2GitignoreNeverIgnoresTrackedDirectories() throws {
        let gitignore = try readRepoFile(".gitignore")
        let lines = Set(gitignore.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) })
        for tracked in ["site", "site/", "Sources", "Sources/", "Resources", "Resources/", "Tests", "Tests/", "docs", "docs/", "LICENSE", "README.md"] {
            #expect(!lines.contains(tracked), ".gitignore must not ignore '\(tracked)'")
        }
    }

    @Test("T2-P16-F31-04: Relative markdown file links in README.md and README.zh-CN.md resolve on disk")
    func tier2ReadmeRelativeLinksResolveOnDisk() throws {
        for path in ["README.md", "README.zh-CN.md"] {
            let content = try readRepoFile(path)
            let targets = try regexCaptures(pattern: #"\]\(([^)#\s]+)\)"#, in: content)
            for target in targets {
                if target.hasPrefix("http://") || target.hasPrefix("https://") {
                    continue
                }
                let resolved = repoRootURL.appendingPathComponent(target)
                #expect(FileManager.default.fileExists(atPath: resolved.path), "Broken relative link '\(target)' in \(path)")
            }
        }
    }

    @Test("T2-P16-F31-05: README.md, README.zh-CN.md, and CONTRIBUTING.md agree on zero 3p deps and SIP enabled")
    func tier2DocsAgreeOnArchitectureConstraints() throws {
        for path in ["README.md", "README.zh-CN.md", "CONTRIBUTING.md"] {
            let content = try readRepoFile(path)
            if path == "CONTRIBUTING.md" {
                #expect(content.contains("SwiftPM") && content.contains("Apple system frameworks"))
            } else {
                #expect(content.contains("Swift 6.0") || content.contains("Swift 6"))
            }
            #expect(content.contains("SIP") || content.contains("System Integrity Protection"))
        }
    }

    // MARK: - Feature #32: Static GitHub Pages Website (site/)

    @Test("T1-P16-F32-01: site/index.html defaults to zh-Hans, data-theme=auto, v0.0.1, and 6 Alt+1..6 sections")
    func tier1SiteIndexDefaultsAndSections() throws {
        let html = try readRepoFile("site/index.html")
        #expect(html.contains("<html lang=\"zh-Hans\" data-theme=\"auto\">"))
        #expect(html.contains("v0.0.1"))
        #expect(html.contains("id=\"theme-toggle\""))
        #expect(html.contains("id=\"lang-toggle\""))
        #expect(html.contains("id=\"hud-toast\""))
        for idx in 1...6 {
            #expect(html.contains("data-section-index=\"\(idx)\""), "index.html missing section \(idx)")
        }
    }

    @Test("T1-P16-F32-02: site/app.js implements Studio Glass theme cycle and Alt+1..6 keyboard section jump")
    func tier1SiteAppThemeCycleAndOptionDigits() throws {
        let appJS = try readRepoFile("site/app.js")
        #expect(appJS.contains("openstage.site.theme"))
        #expect(appJS.contains("['auto', 'light', 'dark']"))
        #expect(appJS.contains("jumpToSection"))
        #expect(appJS.contains("(?:Digit|Numpad)([1-6])"))
        #expect(appJS.contains("e.altKey"))
    }

    @Test("T1-P16-F32-03: site/sandboxes.js and index.html provide all 4 interactive sandboxes")
    func tier1AllFourInteractiveSandboxesPresent() throws {
        let html = try readRepoFile("site/index.html")
        let sandboxesJS = try readRepoFile("site/sandboxes.js")

        for mountID in ["sandbox-stages", "sandbox-tabstack", "sandbox-snapwheel", "sandbox-switcher"] {
            #expect(html.contains("id=\"\(mountID)\""), "Missing sandbox mount #\(mountID)")
        }
        for controlID in ["sb1-new-stage", "ts-add-empty", "ns-split-toggle", "data-wheel-idx", "sw-search-input"] {
            #expect(sandboxesJS.contains(controlID), "sandboxes.js missing interactive control '\(controlID)'")
        }
    }

    @Test("T1-P16-F32-04: site/docs.html and site/docs.js match OpenStageDocs counts with llms.txt and llms-zh.txt")
    func tier1DocsPageAndLlmsConsistency() throws {
        let docsHTML = try readRepoFile("site/docs.html")
        let docsJS = try readRepoFile("site/docs.js")
        let llmsEn = try readRepoFile("site/llms.txt")
        let llmsZh = try readRepoFile("site/llms-zh.txt")

        #expect(docsHTML.contains("id=\"docs-shortcut-search\""))
        #expect(docsHTML.contains("id=\"docs-providers-grid\""))
        #expect(docsHTML.contains("id=\"docs-snap-zones-grid\""))
        #expect(docsHTML.contains("id=\"docs-gestures-grid\""))
        #expect(docsJS.contains("OpenStageDocs"))
        #expect(docsJS.contains("getShortcutCount"))
        #expect(docsJS.contains("getProviderCount"))

        guard let nodePath = nodeExecutablePath() else {
            Issue.record("node executable not found")
            return
        }
        let probeScript = """
        const fs = require('fs');
        const vm = require('vm');
        const makeEl = () => ({
          setAttribute() {}, getAttribute() { return ''; }, addEventListener() {},
          classList: { toggle() {}, add() {}, remove() {} },
          querySelector() { return null; }, querySelectorAll() { return []; },
          textContent: '', innerHTML: '', value: '', hidden: false
        });
        const sandbox = {
          window: null,
          document: {
            readyState: 'loading',
            documentElement: makeEl(),
            getElementById() { return null; },
            querySelector() { return null; },
            querySelectorAll() { return []; },
            addEventListener() {}
          },
          localStorage: { getItem() { return null; }, setItem() {} },
          location: { href: 'https://sbraveyoung.github.io/openstage/docs.html', search: '' },
          history: { replaceState() {} },
          CustomEvent: function(n, o) { this.type = n; this.detail = o && o.detail; },
          dispatchEvent() {},
          addEventListener() {}
        };
        sandbox.window = sandbox;
        vm.runInNewContext(fs.readFileSync('site/i18n.js', 'utf8'), sandbox);
        vm.runInNewContext(fs.readFileSync('site/docs.js', 'utf8'), sandbox);
        console.log(JSON.stringify({
          shortcuts: sandbox.OpenStageDocs.getShortcutCount(),
          providers: sandbox.OpenStageDocs.getProviderCount(),
          snapZones: sandbox.OpenStageDocs.getSnapZoneCount(),
          gestures: sandbox.OpenStageDocs.getGestureCount()
        }));
        """
        let res = try E2EProcessRunner.runSync(
            executable: nodePath,
            arguments: ["-e", probeScript],
            currentDirectory: repoRootURL
        )
        #expect(res.terminationStatus == 0, "Node docs probe failed: \(res.stderr)")
        let jsonData = Data(res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let counts = try #require(try JSONSerialization.jsonObject(with: jsonData) as? [String: Int])
        let shortcutCount = try #require(counts["shortcuts"])
        let providerCount = try #require(counts["providers"])
        let snapZoneCount = try #require(counts["snapZones"])
        let gestureCount = try #require(counts["gestures"])

        #expect(shortcutCount == ShortcutAction.allCases.count)
        #expect(providerCount > 0 && snapZoneCount > 0 && gestureCount > 0)
        #expect(llmsEn.contains("\(providerCount) built-in provider presets"))
        #expect(llmsZh.contains("\(providerCount) 个服务商预设"))
        #expect(llmsEn.contains("\(snapZoneCount) snap zones"))
        #expect(llmsZh.contains("\(snapZoneCount) 个吸附热区"))
        #expect(llmsEn.contains("\(gestureCount)` gestures") || llmsEn.contains("(\(gestureCount) gestures)"))
        #expect(llmsZh.contains("`\(gestureCount)` 种手势"))
    }

    @Test("T1-P16-F32-05: site/llms.txt, site/llms-zh.txt, and site/.nojekyll exist with complete v0.0.1 facts")
    func tier1LlmsFilesAndNojekyllExist() throws {
        #expect(FileManager.default.fileExists(atPath: siteRootURL.appendingPathComponent(".nojekyll").path))
        let llmsEn = try readRepoFile("site/llms.txt")
        let llmsZh = try readRepoFile("site/llms-zh.txt")

        #expect(llmsEn.contains("llms-zh.txt"))
        #expect(llmsZh.contains("llms.txt"))
        for doc in [llmsEn, llmsZh] {
            #expect(doc.contains("v0.0.1"))
            #expect(doc.contains("GPL-3.0"))
            #expect(doc.contains("https://github.com/sbraveyoung/openstage"))
            #expect(doc.contains("Safari"))
            #expect(doc.contains("Zen"))
        }
    }

    @Test("T2-P16-F32-01: site/app.js suppresses Alt+1..6 navigation inside INPUT, TEXTAREA, SELECT, and contentEditable")
    func tier2KeyboardNavigationSuppressedInInputs() throws {
        let appJS = try readRepoFile("site/app.js")
        for tag in ["INPUT", "TEXTAREA", "SELECT", "isContentEditable"] {
            #expect(appJS.contains(tag), "app.js missing input guard '\(tag)'")
        }
    }

    @Test("T2-P16-F32-02: Corrupt localStorage theme safely falls back to auto in site/app.js")
    func tier2CorruptThemeFallsBackToAuto() throws {
        let appJS = try readRepoFile("site/app.js")
        #expect(appJS.contains("if (THEMES.indexOf(saved) !== -1) return saved;"))
        #expect(appJS.contains("if (THEMES.indexOf(theme) === -1) theme = 'auto';"))
    }

    @Test("T2-P16-F32-03: Zero external CDN script or stylesheet links in site HTML files")
    func tier2ZeroExternalCDNScriptsOrStyles() throws {
        for htmlFile in ["site/index.html", "site/docs.html"] {
            let html = try readRepoFile(htmlFile)
            let scriptSrcs = try regexCaptures(pattern: #"<script[^>]+src="([^"]+)""#, in: html)
            let linkHrefs = try regexCaptures(pattern: #"<link[^>]+href="([^"]+)""#, in: html)
            for ref in scriptSrcs + linkHrefs {
                #expect(!ref.hasPrefix("http://") && !ref.hasPrefix("https://") && !ref.hasPrefix("//"), "External CDN asset '\(ref)' in \(htmlFile)")
            }
        }
    }

    @Test("T2-P16-F32-04: All HTML data-i18n* and data-docs-i18n* keys resolve identically in zh-Hans and en")
    func tier2SiteI18nKeysParityAndHTMLResolution() throws {
        let indexHTML = try readRepoFile("site/index.html")
        let docsHTML = try readRepoFile("site/docs.html")
        let htmlKeys = Set(
            try regexCaptures(pattern: #"data-i18n(?:-[a-z]+)?="([^"]+)""#, in: indexHTML + "\n" + docsHTML)
        )
        let docsKeys = Set(
            try regexCaptures(pattern: #"data-docs-i18n(?:-[a-z]+)?="([^"]+)""#, in: docsHTML)
        )
        #expect(!htmlKeys.isEmpty)
        #expect(!docsKeys.isEmpty)

        guard let nodePath = nodeExecutablePath() else {
            Issue.record("node executable not found")
            return
        }
        let parityScript = """
        const fs = require('fs');
        const vm = require('vm');
        const sandbox = {
          window: null,
          document: { readyState: 'loading', documentElement: { setAttribute() {} }, querySelectorAll() { return []; }, getElementById() { return null; }, addEventListener() {} },
          localStorage: { getItem() { return null; }, setItem() {} },
          location: { href: 'https://sbraveyoung.github.io/openstage/', search: '' },
          history: { replaceState() {} },
          CustomEvent: function() {},
          dispatchEvent() {},
          addEventListener() {}
        };
        sandbox.window = sandbox;
        const i18nSrc = fs.readFileSync('site/i18n.js', 'utf8').replace('var DICT =', 'var DICT = global.__DICT =');
        vm.runInNewContext(i18nSrc, sandbox);
        const zhKeys = Object.keys(sandbox.__DICT['zh-Hans']);
        const enKeys = Object.keys(sandbox.__DICT['en']);
        const missingInEn = zhKeys.filter(k => !Object.prototype.hasOwnProperty.call(sandbox.__DICT['en'], k));
        const missingInZh = enKeys.filter(k => !Object.prototype.hasOwnProperty.call(sandbox.__DICT['zh-Hans'], k));
        console.log(JSON.stringify({ zhKeys, enKeys, missingInEn, missingInZh }));
        """
        let res = try E2EProcessRunner.runSync(
            executable: nodePath,
            arguments: ["-e", parityScript],
            currentDirectory: repoRootURL
        )
        #expect(res.terminationStatus == 0, "Node i18n parity probe failed: \(res.stderr)")
        let data = Data(res.stdout.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: [String]])
        let missingInEn = payload["missingInEn"] ?? []
        let missingInZh = payload["missingInZh"] ?? []
        let zhSet = Set(payload["zhKeys"] ?? [])
        #expect(missingInEn.isEmpty, "Keys missing in EN: \(missingInEn)")
        #expect(missingInZh.isEmpty, "Keys missing in zh-Hans: \(missingInZh)")
        for key in htmlKeys {
            #expect(zhSet.contains(key), "HTML data-i18n key '\(key)' missing in site/i18n.js")
        }

        let docsScript = """
        const fs = require('fs');
        const vm = require('vm');
        const sandbox = {
          window: null,
          document: { readyState: 'loading', documentElement: { setAttribute() {} }, querySelectorAll() { return []; }, getElementById() { return null; }, addEventListener() {} },
          localStorage: { getItem() { return null; }, setItem() {} },
          location: { href: 'https://sbraveyoung.github.io/openstage/docs.html', search: '' },
          history: { replaceState() {} },
          CustomEvent: function() {},
          dispatchEvent() {},
          addEventListener() {}
        };
        sandbox.window = sandbox;
        vm.runInNewContext(fs.readFileSync('site/i18n.js', 'utf8'), sandbox);
        const docsSrc = fs.readFileSync('site/docs.js', 'utf8').replace('var DOCS_I18N =', 'var DOCS_I18N = global.__DOCS_I18N =');
        vm.runInNewContext(docsSrc, sandbox);
        const zh = Object.keys(sandbox.__DOCS_I18N['zh-Hans']);
        const en = Object.keys(sandbox.__DOCS_I18N['en']);
        console.log(JSON.stringify({ zh, en }));
        """
        let docsRes = try E2EProcessRunner.runSync(
            executable: nodePath,
            arguments: ["-e", docsScript],
            currentDirectory: repoRootURL
        )
        #expect(docsRes.terminationStatus == 0, "Node docs i18n probe failed: \(docsRes.stderr)")
        let docsData = Data(docsRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let docsPayload = try #require(try JSONSerialization.jsonObject(with: docsData) as? [String: [String]])
        let docsZhSet = Set(docsPayload["zh"] ?? [])
        let docsEnSet = Set(docsPayload["en"] ?? [])
        #expect(docsZhSet == docsEnSet)
        for key in docsKeys {
            #expect(docsZhSet.contains(key), "docs.html data-docs-i18n key '\(key)' missing in site/docs.js")
        }
    }

    @Test("T2-P16-F32-05: All local site asset references resolve on disk and JS files pass syntax check")
    func tier2LocalAssetsResolveAndJSSyntaxValid() throws {
        for htmlFile in ["site/index.html", "site/docs.html"] {
            let html = try readRepoFile(htmlFile)
            let localRefs = try regexCaptures(pattern: ##"(?:src|href)="([^"#?:]+(?:\.[a-z0-9]+))""##, in: html)
            for ref in localRefs {
                let assetURL = siteRootURL.appendingPathComponent(ref)
                #expect(FileManager.default.fileExists(atPath: assetURL.path), "Missing site asset '\(ref)' referenced in \(htmlFile)")
            }
        }

        guard let nodePath = nodeExecutablePath() else {
            Issue.record("node executable not found")
            return
        }
        for jsFile in ["site/i18n.js", "site/app.js", "site/sandboxes.js", "site/docs.js"] {
            let result = try E2EProcessRunner.runSync(
                executable: nodePath,
                arguments: ["--check", jsFile],
                currentDirectory: repoRootURL
            )
            #expect(result.terminationStatus == 0, "Syntax error in \(jsFile): \(result.stderr)")
        }
    }
}
