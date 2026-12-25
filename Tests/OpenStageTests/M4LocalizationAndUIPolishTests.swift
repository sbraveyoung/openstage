@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Foundation
import os
import SwiftUI
import Testing

private final class M4CMockHTTPTransport: HTTPTransporting, @unchecked Sendable {
    var statusCode: Int = 200
    var body: Data = Data("{}".utf8)
    private(set) var capturedRequests: [URLRequest] = []

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        capturedRequests.append(request)
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://api.openai.com/v1/responses")!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (body, response)
    }
}

@MainActor
private func m4cCountSystemGlassViews(in root: NSView?) -> Int {
    guard let root else { return 0 }
    var count = (root is SystemGlassView) ? 1 : 0
    for child in root.subviews {
        count += m4cCountSystemGlassViews(in: child)
    }
    return count
}

@Suite("M4C Localization Parity, Static UI String Audit & M4A+M4B Integration", .serialized)
@MainActor
struct M4LocalizationAndUIPolishTests {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var localizationsDirURL: URL {
        repoRootURL.appendingPathComponent("Resources/Localizations", isDirectory: true)
    }

    private static func swiftFiles(under directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            if fileURL.pathExtension == "swift" {
                results.append(fileURL)
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    private static func rawStringsKeys(at fileURL: URL) throws -> [String] {
        let content = try String(contentsOf: fileURL, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"^\s*"([^"]+)"\s*="#, options: [.anchorsMatchLines])
        let range = NSRange(content.startIndex..., in: content)
        return regex.matches(in: content, range: range).compactMap { match in
            guard let keyRange = Range(match.range(at: 1), in: content) else { return nil }
            return String(content[keyRange])
        }
    }

    // MARK: - 1. Localizable.strings Integrity

    @Test("Localizable.strings en & zh-Hans pass plutil lint, zero duplicates, non-empty values, printf specifier parity, and zero commercial DRM branding")
    func localizableStringsIntegrityAndParity() throws {
        let enURL = Self.localizationsDirURL.appendingPathComponent("en.lproj/Localizable.strings")
        let zhURL = Self.localizationsDirURL.appendingPathComponent("zh-Hans.lproj/Localizable.strings")

        for url in [enURL, zhURL] {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
            proc.arguments = ["-lint", url.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            try proc.run()
            proc.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            #expect(proc.terminationStatus == 0, "plutil -lint failed for \(url.path): \(output)")
        }

        let rawEnKeys = try Self.rawStringsKeys(at: enURL)
        let rawZhKeys = try Self.rawStringsKeys(at: zhURL)
        #expect(rawEnKeys.count == Set(rawEnKeys).count, "Duplicate keys detected in en.lproj/Localizable.strings")
        #expect(rawZhKeys.count == Set(rawZhKeys).count, "Duplicate keys detected in zh-Hans.lproj/Localizable.strings")

        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [Self.localizationsDirURL]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [Self.localizationsDirURL]))

        #expect(enTable.count == rawEnKeys.count)
        #expect(zhTable.count == rawZhKeys.count)
        #expect(enTable.count >= 1084)
        #expect(Set(enTable.keys) == Set(zhTable.keys))

        let forbiddenTerms = ["Paddle", "StoreKit", "LicenseKey", "Paywall", "ReceiptValidation"]
        let specifierPattern = #"%%|%(?:\d+\$)?[-+0#']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|h|ll|l|q|L|z|t|j)?[@dDuUxXoOfeEgGcCsSp]"#
        let specifierRegex = try NSRegularExpression(pattern: specifierPattern)

        for key in enTable.keys.sorted() {
            let enVal = enTable[key]!
            let zhVal = zhTable[key]!
            #expect(!enVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en value for \(key)")
            #expect(!zhVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh-Hans value for \(key)")

            for term in forbiddenTerms {
                #expect(!enVal.localizedCaseInsensitiveContains(term), "Forbidden term '\(term)' in en key \(key)")
                #expect(!zhVal.localizedCaseInsensitiveContains(term), "Forbidden term '\(term)' in zh-Hans key \(key)")
            }

            let enSpecs = specifierRegex.matches(in: enVal, range: NSRange(enVal.startIndex..., in: enVal)).map {
                String(enVal[Range($0.range, in: enVal)!])
            }
            let zhSpecs = specifierRegex.matches(in: zhVal, range: NSRange(zhVal.startIndex..., in: zhVal)).map {
                String(zhVal[Range($0.range, in: zhVal)!])
            }
            #expect(enSpecs == zhSpecs, "Printf specifier mismatch for \(key): en=\(enSpecs) vs zh=\(zhSpecs)")
        }
    }

    // MARK: - 2. Zero Missing Keys & Domain Enum Coverage

    @Test("Zero missing localization keys across all static L10n calls, domain enums, and M4C validation/Bento strings")
    func zeroMissingLocalizationKeys() throws {
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [Self.localizationsDirURL]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [Self.localizationsDirURL]))

        let sourcesDir = Self.repoRootURL.appendingPathComponent("Sources/OpenStage", isDirectory: true)
        let callRegex = try NSRegularExpression(pattern: #"L10n\.string\(\s*"([^"]+)""#)
        for fileURL in try Self.swiftFiles(under: sourcesDir) {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in callRegex.matches(in: text, range: range) {
                guard let keyRange = Range(match.range(at: 1), in: text) else { continue }
                let key = String(text[keyRange])
                guard !key.contains("\\(") else { continue }
                #expect(enTable[key] != nil, "Missing en key '\(key)' referenced in \(fileURL.lastPathComponent)")
                #expect(zhTable[key] != nil, "Missing zh-Hans key '\(key)' referenced in \(fileURL.lastPathComponent)")
            }
        }

        var requiredDynamicKeys: [String] = []
        requiredDynamicKeys += ShortcutAction.allCases.map { "shortcut.action.\($0.rawValue)" }
        requiredDynamicKeys += ShortcutActionCategory.allCases.map { "shortcut.category.\($0.rawValue)" }
        requiredDynamicKeys += TrackpadGesture.allCases.map { "trackpad.gesture.\($0.rawValue)" }
        requiredDynamicKeys += SnapZone.allCases.map { "snap_zone.\($0.rawValue)" }
        requiredDynamicKeys += BuiltInShortcutPresetKind.allCases.map { "shortcut.preset.\($0.rawValue)" }
        requiredDynamicKeys += ShortcutSuperkeyPreset.allCases.map { "settings.shortcuts.superkey_preset.\($0.rawValue)" }
        requiredDynamicKeys += SettingsPanelID.allCases.flatMap { [$0.localizationKey, $0.subtitleLocalizationKey] }
        requiredDynamicKeys += OnboardingStep.allCases.flatMap { [$0.titleLocalizationKey, $0.subtitleLocalizationKey] }
        requiredDynamicKeys += AppLanguage.allCases.map(\.localizationKey)
        requiredDynamicKeys += [
            "snapwheel.target.bento_preset",
            "snapwheel.target.move_to_stage",
            "snapwheel.target.switch_stage",
            "snapwheel.target.user_action",
            "snapwheel.target.submenu"
        ]

        for key in requiredDynamicKeys {
            #expect(enTable[key]?.isEmpty == false, "Missing dynamic en key '\(key)'")
            #expect(zhTable[key]?.isEmpty == false, "Missing dynamic zh-Hans key '\(key)'")
        }

        // Verify SnapWheel built-in presets & validation errors resolve cleanly in both locales
        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }

        for preset in [SnapWheelConfiguration.twoRingPreset, .defaultPreset] {
            for sector in preset.sectors + preset.outerSectors {
                for item in [sector] + sector.subItems {
                    let enLabel = item.localizedLabel(language: .english)
                    let zhLabel = item.localizedLabel(language: .simplifiedChinese)
                    #expect(!enLabel.isEmpty && !enLabel.hasPrefix("snapwheel.") && !enLabel.hasPrefix("snap_zone."))
                    #expect(!zhLabel.isEmpty && !zhLabel.hasPrefix("snapwheel.") && !zhLabel.hasPrefix("snap_zone."))
                }
            }
        }

        let sampleUUID = UUID()
        let allErrors: [SnapWheelValidationError] = [
            .invalidSectorCount(1),
            .invalidRadiiOrdering(deadZone: 100, inner: 80, outer: 150),
            .negativeDwellMilliseconds(-5),
            .emptyLabel(sectorID: sampleUUID),
            .tooManySubItems(sectorID: sampleUUID, count: 17),
            .submenuOnlyWithoutSubItems(sectorID: sampleUUID),
            .nestedSubmenuOnlyNotAllowed(sectorID: sampleUUID)
        ]
        L10n.activeLanguageOverride = .english
        let enErrors = allErrors.compactMap(\.errorDescription)
        L10n.activeLanguageOverride = .simplifiedChinese
        let zhErrors = allErrors.compactMap(\.errorDescription)
        #expect(enErrors.count == 7 && zhErrors.count == 7)
        for index in 0..<7 {
            #expect(enErrors[index] != zhErrors[index])
            #expect(!enErrors[index].contains("snapwheel.error."))
            #expect(!zhErrors[index].contains("snapwheel.error."))
        }
    }

    // MARK: - 3. Zero Orphaned / Unused Keys

    private struct LocalizationKeyUsageMatcher {
        let referencedLiterals: Set<String>
        let expectedDynamicKeys: Set<String>
        let allowlistedKeys: Set<String>

        func isKeyUsed(_ key: String) -> Bool {
            expectedDynamicKeys.contains(key)
                || allowlistedKeys.contains(key)
                || referencedLiterals.contains(key)
        }

        func unusedKeys<S: Sequence>(in keys: S) -> [String] where S.Element == String {
            keys.sorted().filter { !isKeyUsed($0) }
        }

        static func extractSwiftStringLiterals(from utf8Bytes: UnsafeBufferPointer<UInt8>, into out: inout Set<String>) {
            let count = utf8Bytes.count
            let maxKeyBytes = 200
            let maxEscapedSingleLineBytes = maxKeyBytes * 4
            let maxMultilineDecodeBytes = 4096

            func hasMatchingHashes(at index: Int, hashes: Int) -> Bool {
                guard hashes > 0 else { return true }
                guard index + hashes <= count else { return false }
                for offset in 0..<hashes where utf8Bytes[index + offset] != 0x23 {
                    return false
                }
                return true
            }

            func multilineContentStart(quoteIndex: Int) -> Int? {
                guard quoteIndex + 2 < count,
                      utf8Bytes[quoteIndex] == 0x22,
                      utf8Bytes[quoteIndex + 1] == 0x22,
                      utf8Bytes[quoteIndex + 2] == 0x22 else {
                    return nil
                }
                var k = quoteIndex + 3
                while k < count, (utf8Bytes[k] == 0x20 || utf8Bytes[k] == 0x09) {
                    k += 1
                }
                if k < count {
                    if utf8Bytes[k] == 0x0D {
                        return (k + 1 < count && utf8Bytes[k + 1] == 0x0A) ? (k + 2) : (k + 1)
                    } else if utf8Bytes[k] == 0x0A {
                        return k + 1
                    }
                }
                return nil
            }

            func unescapeBytes(
                _ slice: UnsafeBufferPointer<UInt8>,
                hashes: Int,
                isMultiline: Bool
            ) -> [UInt8] {
                var decoded: [UInt8] = []
                decoded.reserveCapacity(slice.count)
                let n = slice.count
                var i = 0
                while i < n {
                    let b = slice[i]
                    if b == 0x5C { // \
                        var matched = (i + 1 + hashes < n)
                        if matched && hashes > 0 {
                            for offset in 0..<hashes where slice[i + 1 + offset] != 0x23 {
                                matched = false
                                break
                            }
                        }
                        if matched {
                            let escIdx = i + 1 + hashes
                            let esc = slice[escIdx]
                            switch esc {
                            case 0x30: // \0
                                decoded.append(0x00)
                                i = escIdx + 1
                                continue
                            case 0x5C: // \\
                                decoded.append(0x5C)
                                i = escIdx + 1
                                continue
                            case 0x74: // \t
                                decoded.append(0x09)
                                i = escIdx + 1
                                continue
                            case 0x6E: // \n
                                decoded.append(0x0A)
                                i = escIdx + 1
                                continue
                            case 0x72: // \r
                                decoded.append(0x0D)
                                i = escIdx + 1
                                continue
                            case 0x22: // \"
                                decoded.append(0x22)
                                i = escIdx + 1
                                continue
                            case 0x27: // \'
                                decoded.append(0x27)
                                i = escIdx + 1
                                continue
                            case 0x75: // \u{...}
                                if escIdx + 2 < n, slice[escIdx + 1] == 0x7B {
                                    var j = escIdx + 2
                                    var scalarVal: UInt32 = 0
                                    var digits = 0
                                    while j < n, slice[j] != 0x7D, digits < 8 {
                                        let c = slice[j]
                                        let hex: UInt32
                                        if c >= 0x30 && c <= 0x39 {
                                            hex = UInt32(c - 0x30)
                                        } else if c >= 0x41 && c <= 0x46 {
                                            hex = UInt32(c - 0x41 + 10)
                                        } else if c >= 0x61 && c <= 0x66 {
                                            hex = UInt32(c - 0x61 + 10)
                                        } else {
                                            break
                                        }
                                        scalarVal = (scalarVal << 4) | hex
                                        digits += 1
                                        j += 1
                                    }
                                    if digits > 0, j < n, slice[j] == 0x7D, let scalar = Unicode.Scalar(scalarVal) {
                                        decoded.append(contentsOf: String(scalar).utf8)
                                        i = j + 1
                                        continue
                                    }
                                }
                            case 0x20, 0x09, 0x0A, 0x0D:
                                if isMultiline {
                                    var k = escIdx
                                    while k < n, (slice[k] == 0x20 || slice[k] == 0x09) {
                                        k += 1
                                    }
                                    if k < n, slice[k] == 0x0D {
                                        i = (k + 1 < n && slice[k + 1] == 0x0A) ? (k + 2) : (k + 1)
                                        continue
                                    } else if k < n, slice[k] == 0x0A {
                                        i = k + 1
                                        continue
                                    }
                                }
                            default:
                                break
                            }
                        }
                    }
                    decoded.append(b)
                    i += 1
                }
                return decoded
            }

            func emitMultilineLiteral(
                contentStart: Int,
                contentEnd: Int,
                hashes: Int,
                hasEscape: Bool
            ) {
                guard contentEnd > contentStart, (contentEnd - contentStart) <= maxMultilineDecodeBytes else {
                    return
                }
                // Identify closing-delimiter indentation on the final line before closing """
                var closingLineStart = contentEnd
                while closingLineStart > contentStart,
                      utf8Bytes[closingLineStart - 1] != 0x0A,
                      utf8Bytes[closingLineStart - 1] != 0x0D {
                    closingLineStart -= 1
                }
                var closingLineIsWhitespaceOnly = true
                for idx in closingLineStart..<contentEnd {
                    if utf8Bytes[idx] != 0x20 && utf8Bytes[idx] != 0x09 {
                        closingLineIsWhitespaceOnly = false
                        break
                    }
                }

                let indentStart: Int
                let indentCount: Int
                let bodyEnd: Int
                if closingLineIsWhitespaceOnly {
                    if closingLineStart == contentStart {
                        // Empty multi-line literal containing only closing-line whitespace
                        return
                    }
                    indentStart = closingLineStart
                    indentCount = contentEnd - closingLineStart
                    var trimEnd = closingLineStart - 1
                    if utf8Bytes[trimEnd] == 0x0A, trimEnd > contentStart, utf8Bytes[trimEnd - 1] == 0x0D {
                        trimEnd -= 1
                    }
                    bodyEnd = trimEnd
                } else {
                    indentStart = contentEnd
                    indentCount = 0
                    bodyEnd = contentEnd
                }

                var unindented: [UInt8] = []
                unindented.reserveCapacity(max(0, bodyEnd - contentStart))
                var lineStart = contentStart
                var cursor = contentStart
                while true {
                    let atEnd = (cursor >= bodyEnd)
                    let isLF = (!atEnd && utf8Bytes[cursor] == 0x0A)
                    let isCR = (!atEnd && utf8Bytes[cursor] == 0x0D)
                    if atEnd || isLF || isCR {
                        let lineEnd = cursor
                        if lineEnd > lineStart {
                            var stripStart = lineStart
                            if indentCount > 0, (lineEnd - lineStart) >= indentCount {
                                var matchesIndent = true
                                for offset in 0..<indentCount where utf8Bytes[lineStart + offset] != utf8Bytes[indentStart + offset] {
                                    matchesIndent = false
                                    break
                                }
                                if matchesIndent {
                                    stripStart = lineStart + indentCount
                                } else {
                                    var allHorizontalWS = true
                                    for idx in lineStart..<lineEnd where utf8Bytes[idx] != 0x20 && utf8Bytes[idx] != 0x09 {
                                        allHorizontalWS = false
                                        break
                                    }
                                    if allHorizontalWS {
                                        stripStart = lineEnd
                                    }
                                }
                            } else if indentCount > 0 {
                                var allHorizontalWS = true
                                for idx in lineStart..<lineEnd where utf8Bytes[idx] != 0x20 && utf8Bytes[idx] != 0x09 {
                                    allHorizontalWS = false
                                    break
                                }
                                if allHorizontalWS {
                                    stripStart = lineEnd
                                }
                            }
                            if stripStart < lineEnd {
                                unindented.append(contentsOf: utf8Bytes[stripStart..<lineEnd])
                            }
                        }
                        if atEnd {
                            break
                        }
                        unindented.append(0x0A)
                        if isCR, cursor + 1 < bodyEnd, utf8Bytes[cursor + 1] == 0x0A {
                            cursor += 2
                        } else {
                            cursor += 1
                        }
                        lineStart = cursor
                    } else {
                        cursor += 1
                    }
                }

                let finalBytes: [UInt8]
                if hasEscape {
                    finalBytes = unindented.withUnsafeBufferPointer { buf in
                        unescapeBytes(buf, hashes: hashes, isMultiline: true)
                    }
                } else {
                    finalBytes = unindented
                }
                if !finalBytes.isEmpty, finalBytes.count <= maxKeyBytes {
                    out.insert(String(decoding: finalBytes, as: UTF8.self))
                }
            }

            func parseSingleLineString(from index: Int, hashes: Int) -> Int {
                var i = index
                let start = i
                var hasEscape = false
                var hasInterpolation = false
                while i < count {
                    let b = utf8Bytes[i]
                    if b == 0x22, hasMatchingHashes(at: i + 1, hashes: hashes) { // closing " + hashes #
                        if !hasInterpolation, i > start {
                            if !hasEscape {
                                if (i - start) <= maxKeyBytes {
                                    let slice = UnsafeBufferPointer(rebasing: utf8Bytes[start..<i])
                                    out.insert(String(decoding: slice, as: UTF8.self))
                                }
                            } else if (i - start) <= maxEscapedSingleLineBytes {
                                let slice = UnsafeBufferPointer(rebasing: utf8Bytes[start..<i])
                                let decoded = unescapeBytes(slice, hashes: hashes, isMultiline: false)
                                if !decoded.isEmpty, decoded.count <= maxKeyBytes {
                                    out.insert(String(decoding: decoded, as: UTF8.self))
                                }
                            }
                        }
                        return i + 1 + hashes
                    } else if b == 0x5C, hasMatchingHashes(at: i + 1, hashes: hashes) { // \ + hashes #
                        let afterHashes = i + 1 + hashes
                        if afterHashes < count {
                            let next = utf8Bytes[afterHashes]
                            if next == 0x28 { // (
                                hasInterpolation = true
                                i = parseCode(from: afterHashes + 1, stopAtClosingParen: true)
                                continue
                            } else if next == 0x0A || next == 0x0D {
                                return afterHashes + 1
                            } else {
                                hasEscape = true
                                i = afterHashes + 1
                                continue
                            }
                        } else {
                            return count
                        }
                    } else if b == 0x0A || b == 0x0D {
                        return i + 1
                    } else {
                        i += 1
                    }
                }
                return i
            }

            func parseMultilineString(contentStart: Int, hashes: Int) -> Int {
                var i = contentStart
                var hasEscape = false
                var hasInterpolation = false
                while i < count {
                    let b = utf8Bytes[i]
                    if b == 0x22 {
                        var runEnd = i
                        while runEnd < count, utf8Bytes[runEnd] == 0x22 {
                            runEnd += 1
                        }
                        let quoteCount = runEnd - i
                        if quoteCount >= 3, hasMatchingHashes(at: runEnd, hashes: hashes) {
                            let contentEnd = runEnd - 3
                            if !hasInterpolation {
                                emitMultilineLiteral(
                                    contentStart: contentStart,
                                    contentEnd: contentEnd,
                                    hashes: hashes,
                                    hasEscape: hasEscape
                                )
                            }
                            return runEnd + hashes
                        }
                        i = runEnd
                        continue
                    } else if b == 0x5C, hasMatchingHashes(at: i + 1, hashes: hashes) {
                        let afterHashes = i + 1 + hashes
                        if afterHashes < count {
                            if utf8Bytes[afterHashes] == 0x28 { // (
                                hasInterpolation = true
                                i = parseCode(from: afterHashes + 1, stopAtClosingParen: true)
                                continue
                            } else {
                                hasEscape = true
                                i = afterHashes + 1
                                continue
                            }
                        } else {
                            return count
                        }
                    } else {
                        i += 1
                    }
                }
                return i
            }

            func parseString(quoteIndex: Int, hashes: Int) -> Int {
                if let contentStart = multilineContentStart(quoteIndex: quoteIndex) {
                    return parseMultilineString(contentStart: contentStart, hashes: hashes)
                }
                return parseSingleLineString(from: quoteIndex + 1, hashes: hashes)
            }

            func parseCode(from startIndex: Int, stopAtClosingParen: Bool) -> Int {
                var i = startIndex
                var parenDepth = 1
                while i < count {
                    let b = utf8Bytes[i]
                    if b == 0x2F, i + 1 < count { // /
                        let next = utf8Bytes[i + 1]
                        if next == 0x2F { // //
                            i += 2
                            while i < count, utf8Bytes[i] != 0x0A {
                                i += 1
                            }
                            continue
                        } else if next == 0x2A { // /*
                            i += 2
                            var commentDepth = 1
                            while i + 1 < count, commentDepth > 0 {
                                if utf8Bytes[i] == 0x2F, utf8Bytes[i + 1] == 0x2A {
                                    commentDepth += 1
                                    i += 2
                                } else if utf8Bytes[i] == 0x2A, utf8Bytes[i + 1] == 0x2F {
                                    commentDepth -= 1
                                    i += 2
                                } else {
                                    i += 1
                                }
                            }
                            if commentDepth > 0 {
                                i = count
                            }
                            continue
                        }
                    } else if b == 0x23 { // #
                        var j = i
                        while j < count, utf8Bytes[j] == 0x23 {
                            j += 1
                        }
                        if j < count, utf8Bytes[j] == 0x22 {
                            i = parseString(quoteIndex: j, hashes: j - i)
                            continue
                        }
                        i = j
                        continue
                    } else if b == 0x22 { // "
                        i = parseString(quoteIndex: i, hashes: 0)
                        continue
                    } else if stopAtClosingParen {
                        if b == 0x28 { // (
                            parenDepth += 1
                        } else if b == 0x29 { // )
                            parenDepth -= 1
                            if parenDepth == 0 {
                                return i + 1
                            }
                        }
                    }
                    i += 1
                }
                return i
            }

            _ = parseCode(from: 0, stopAtClosingParen: false)
        }

        static func extractSwiftStringLiterals(from source: String) -> Set<String> {
            var out = Set<String>()
            var copy = source
            copy.withUTF8 { buffer in
                extractSwiftStringLiterals(from: buffer, into: &out)
            }
            return out
        }
    }

    @Test("Zero orphaned or unused keys in Localizable.strings outside explicit E2E contract allowlist")
    func zeroUnusedKeysOutsideAllowlist() throws {
        let scanStartUptime = ProcessInfo.processInfo.systemUptime
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [Self.localizationsDirURL]))
        let sourcesDir = Self.repoRootURL.appendingPathComponent("Sources/OpenStage", isDirectory: true)

        var referencedLiterals = Set<String>(minimumCapacity: 4096)
        for fileURL in try Self.swiftFiles(under: sourcesDir) {
            let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
            data.withUnsafeBytes { rawBuffer in
                let bytes = rawBuffer.bindMemory(to: UInt8.self)
                LocalizationKeyUsageMatcher.extractSwiftStringLiterals(from: bytes, into: &referencedLiterals)
            }
        }

        var expectedDynamicKeys = Set<String>()
        for action in ShortcutAction.allCases { expectedDynamicKeys.insert("shortcut.action.\(action.rawValue)") }
        for category in ShortcutActionCategory.allCases { expectedDynamicKeys.insert("shortcut.category.\(category.rawValue)") }
        for gesture in TrackpadGesture.allCases { expectedDynamicKeys.insert("trackpad.gesture.\(gesture.rawValue)") }
        for zone in SnapZone.allCases { expectedDynamicKeys.insert("snap_zone.\(zone.rawValue)") }
        for preset in BuiltInShortcutPresetKind.allCases { expectedDynamicKeys.insert("shortcut.preset.\(preset.rawValue)") }
        for superkey in ShortcutSuperkeyPreset.allCases { expectedDynamicKeys.insert("settings.shortcuts.superkey_preset.\(superkey.rawValue)") }

        // Pinned by read-only Tests/OpenStageE2ETests/Phase1RenameAndCoexistenceE2ETests.swift:142
        let e2eContractAllowlist: Set<String> = ["error.invalid_url"]

        let matcher = LocalizationKeyUsageMatcher(
            referencedLiterals: referencedLiterals,
            expectedDynamicKeys: expectedDynamicKeys,
            allowlistedKeys: e2eContractAllowlist
        )

        let unusedKeys = matcher.unusedKeys(in: enTable.keys)
        let elapsedSeconds = ProcessInfo.processInfo.systemUptime - scanStartUptime
        #expect(unusedKeys.isEmpty, "Unexpected unused localization keys: \(unusedKeys)")
        #expect(elapsedSeconds < 2.5, "Single-pass orphan localization scan took \(elapsedSeconds)s (expected < 2.5s)")

        // Self-test assertions proving the single-pass matcher catches synthetic orphan keys
        // (both static keys and stale dynamic-prefix keys) and ignores commented-out dead keys.
        let syntheticStaticOrphan = "__synthetic.unused.orphan_key_probe__"
        let syntheticEnumOrphan = "shortcut.action.__synthetic_deleted_enum_case__"
        #expect(matcher.isKeyUsed(syntheticStaticOrphan) == false)
        #expect(matcher.isKeyUsed(syntheticEnumOrphan) == false)
        #expect(
            matcher.unusedKeys(in: Array(enTable.keys) + [syntheticStaticOrphan, syntheticEnumOrphan])
                == [syntheticStaticOrphan, syntheticEnumOrphan].sorted()
        )

        let sampleFixtureLiterals = LocalizationKeyUsageMatcher.extractSwiftStringLiterals(
            from: ###"""
            // "commented.out.dead.key"
            /* "block.commented.dead.key" */
            let active = L10n.string("real.direct.key", "Fallback")
            let nested = "\(flag ? "nested.interp.key_a" : "nested.interp.key_b")"
            let rawQuote = #"""#
            let afterRawQuote = L10n.string("after.single_raw_quote.key", "Fallback")
            let rawInterp = ##"\##(L10n.string("raw.double_hash_interp.key", "Fallback"))"##
            let rawInterpWithInnerQuoteHash = #"\#(flag ? "#" : L10n.string("raw.inner_quote_hash.key", "Fallback"))"#
            let rawMultiline = #"""
                raw.multiline.key
                """#
            let rawMultilineInnerTriples = #"""
                raw.with.""".inside
                """#
            let rawMultilineInterp = #"""
                prefix \#(L10n.string("raw.multiline.interp.key", "Fallback"))
                """#
            let multilineDirect = L10n.string(
                """
                multiline.indented.key
                """,
                "Fallback"
            )
            let multilineContinuation = """
                multi.\
                line.\u{6B}ey
                """
            let fourClosingQuotes = """
            hello "world"""" + L10n.string("after.four_closing_quotes.key", "Fallback") // odd " quote "comment.leaked.orphan.key"
            let fiveClosingQuotes = """
            hello ""world""""" + L10n.string("after.five_closing_quotes.key", "Fallback") // odd " quote "comment.five_leaked.orphan.key"
            let escapedQuote = "escaped.\"quote\".key"
            let escapedUnicode = "unicode.\u{6B}ey"
            let escapedChars = "esc.\\slash.\t.\n.\r.\0.\'end"
            let rawEscapedQuote = #"\#"raw.escaped.quote\#""#
            """###
        )
        #expect(sampleFixtureLiterals.contains("real.direct.key"))
        #expect(sampleFixtureLiterals.contains("nested.interp.key_a"))
        #expect(sampleFixtureLiterals.contains("nested.interp.key_b"))
        #expect(sampleFixtureLiterals.contains("\""))
        #expect(sampleFixtureLiterals.contains("after.single_raw_quote.key"))
        #expect(sampleFixtureLiterals.contains("raw.double_hash_interp.key"))
        #expect(sampleFixtureLiterals.contains("raw.inner_quote_hash.key"))
        #expect(sampleFixtureLiterals.contains("raw.multiline.key"))
        #expect(sampleFixtureLiterals.contains("raw.with.\"\"\".inside"))
        #expect(sampleFixtureLiterals.contains("raw.multiline.interp.key"))
        #expect(sampleFixtureLiterals.contains("multiline.indented.key"))
        #expect(sampleFixtureLiterals.contains("multi.line.key"))
        #expect(sampleFixtureLiterals.contains("after.four_closing_quotes.key"))
        #expect(sampleFixtureLiterals.contains("after.five_closing_quotes.key"))
        #expect(sampleFixtureLiterals.contains("escaped.\"quote\".key"))
        #expect(sampleFixtureLiterals.contains("unicode.key"))
        #expect(sampleFixtureLiterals.contains("esc.\\slash.\t.\n.\r.\0.'end"))
        #expect(sampleFixtureLiterals.contains("\"raw.escaped.quote\""))
        #expect(!sampleFixtureLiterals.contains("commented.out.dead.key"))
        #expect(!sampleFixtureLiterals.contains("block.commented.dead.key"))
        #expect(!sampleFixtureLiterals.contains("comment.leaked.orphan.key"))
        #expect(!sampleFixtureLiterals.contains("comment.five_leaked.orphan.key"))
    }

    // MARK: - 4. Static UI Hardcoded String & Brand Audit

    @Test("Zero unlocalized hardcoded SwiftUI UI string literals or commercial DRM branding in Sources/OpenStage/UI")
    func zeroHardcodedUIStringLiteralsOrBrandResidue() throws {
        let uiDir = Self.repoRootURL.appendingPathComponent("Sources/OpenStage/UI", isDirectory: true)
        let pattern = #"(?:Text|Button|Label|Toggle|Picker|TextField|SecureField|Section|Menu|\.help|\.navigationTitle|\.accessibilityLabel|GlassBanner|GlassStatusBadge|SettingsSectionCard|NSMenuItem)\s*\(\s*"([^"]+)""#
        let regex = try NSRegularExpression(pattern: pattern)
        let allowedTechnicalLiterals: Set<String> = ["F18", "F19"]

        var violations: [String] = []
        for fileURL in try Self.swiftFiles(under: uiDir) {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            #expect(!text.localizedCaseInsensitiveContains("paddle.com"), "Commercial residue found in \(fileURL.path)")

            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range) {
                guard let literalRange = Range(match.range(at: 1), in: text) else { continue }
                let literal = String(text[literalRange])
                if allowedTechnicalLiterals.contains(literal) { continue }
                if literal.contains("OpenStage \\(") { continue }
                let trimmed = literal.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("\\(") { continue }
                if !trimmed.contains(where: \.isLetter) { continue }
                let line = text[..<literalRange.lowerBound].filter { $0 == "\n" }.count + 1
                violations.append("\(fileURL.lastPathComponent):\(line): \"\(literal)\"")
            }
        }
        #expect(violations.isEmpty, "Unlocalized hardcoded UI literals found: \(violations)")
    }

    // MARK: - 5. M4A + M4B Integration: MenuBar Shortcuts, Callbacks & Live Language Refresh

    @Test("M4A+M4B Integration: MenuBarManager Option+1..9 shortcuts, Switcher/SnapWheel/AIStaging callbacks, and live language refresh")
    func menuBarShortcutsCallbacksAndLiveLanguageRefresh() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        let onboarding = harness.container.onboardingViewModel
        let menuBar = harness.container.menuBarManager
        let settingsWC = harness.container.settingsWindowController

        await vm.createStage(name: "Secondary", mode: .bentoBox)
        menuBar.refresh()

        let stageItems = menuBar.menu.items.filter { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }
        #expect(stageItems.count == 2)
        #expect(stageItems[0].keyEquivalent == "1")
        #expect(stageItems[0].keyEquivalentModifierMask == [.option])
        #expect(stageItems[1].keyEquivalent == "2")
        #expect(stageItems[1].keyEquivalentModifierMask == [.option])

        // Open Settings & Editor & AIStaging, then switch languages live
        vm.setLanguageOverride(.english)
        let settingsWindow = settingsWC.show(panel: .general)
        #expect(settingsWindow.title == "OpenStage Settings")
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue }?.title == "AI Staging…")

        let editorPanel = vm.snapWheelEditorPresenter.present(viewModel: vm.snapWheelEditorViewModel)
        #expect(editorPanel.title == "SnapDeck Layout Editor")

        let aiPanel = harness.container.aiStagingPanelController.show()
        #expect(harness.container.aiStagingPanelController.isVisible == true)
        #expect(aiPanel === harness.container.aiStagingPanelController.activePanel)

        vm.setLanguageOverride(.simplifiedChinese)
        #expect(settingsWindow.title == "OpenStage 设置")
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openSwitcher.rawValue }?.title == "打开窗口切换器")
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openSnapWheel.rawValue }?.title == "打开快捷面板")
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue }?.title == "AI 智能编排…")
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.quit.rawValue }?.title == "退出 OpenStage")

        // Bento default pane titles localize cleanly without breaking structure
        vm.createCustomBentoPreset(name: "Bilingual Split")
        let bilingualPreset = harness.container.tabbedPresetStore.allPresets().first { $0.name == "Bilingual Split" }
        #expect(bilingualPreset != nil)
        if case let .split(_, _, _, first, second)? = bilingualPreset?.rootNode,
           case let .pane(_, leftTitle, _, _) = first,
           case let .pane(_, rightTitle, _, _) = second {
            #expect(leftTitle == "左侧")
            #expect(rightTitle == "右侧")
        } else {
            Issue.record("Expected horizontal split with left/right panes")
        }

        // Onboarding language switch also refreshes MenuBarManager
        onboarding.selectedLanguage = .english
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue }?.title == "AI Staging…")

        vm.snapWheelEditorPresenter.close()
        harness.container.aiStagingPanelController.hide()
        settingsWC.close()

        // MenuBar trigger callbacks open & dismiss Switcher, SnapWheel, AIStaging cleanly
        menuBar.triggerOpenSwitcher()
        #expect(harness.container.switcherController.isShowing == true)
        harness.container.switcherController.dismiss()
        #expect(harness.container.switcherController.isShowing == false)

        menuBar.triggerOpenSnapWheel()
        #expect(harness.container.snapWheelController.isShowing == true)
        harness.container.snapWheelController.dismiss()
        #expect(harness.container.snapWheelController.isShowing == false)

        menuBar.triggerOpenAIStaging()
        #expect(harness.container.aiStagingPanelController.isVisible == true)
        harness.container.aiStagingPanelController.hide()
        #expect(harness.container.aiStagingPanelController.isVisible == false)
    }

    // MARK: - 6. M4A + M4B Integration: SnapWheel Backup Roundtrip & Single-Layer SystemGlassView

    @Test("M4A+M4B Integration: SnapWheelConfigRecord triggerMode + subItems <= 16 + outerSectors SettingsBackup roundtrip & single-layer SystemGlassView")
    func snapWheelBackupRoundtripAndSingleLayerGlass() async throws {
        let harness1 = M8AppTestHarness()
        defer { harness1.cleanup() }
        await harness1.container.start()

        let twoRing = SnapWheelConfiguration.twoRingPreset
        #expect(twoRing.outerSectors[1].subItems.count <= SnapWheelConfiguration.maxSubItemCount)

        let customOuter = SnapWheelSector(
            orderIndex: twoRing.outerSectors.count,
            label: "Quick Center",
            iconName: "scope",
            action: .snapZone(.center)
        )
        harness1.container.settingsViewModel.updateSnapWheelSettings(
            triggerMode: .hold,
            outerSectors: twoRing.outerSectors + [customOuter]
        )

        let backupURL = harness1.rootURL.appendingPathComponent("m4c-roundtrip-backup.json")
        _ = try harness1.container.settingsBackupCoordinator.exportBackup(to: backupURL)

        let harness2 = M8AppTestHarness()
        defer { harness2.cleanup() }
        await harness2.container.start()

        _ = try harness2.container.settingsBackupCoordinator.importBackup(from: backupURL)
        let importedConfig = harness2.container.snapWheelConfigStore.configuration
        #expect(importedConfig.triggerMode == .hold)
        #expect(importedConfig.outerSectors.count == twoRing.outerSectors.count + 1)
        #expect(importedConfig.outerSectors.last?.label == "Quick Center")
        #expect(importedConfig.outerSectors[1].subItems.count == twoRing.outerSectors[1].subItems.count)

        // Unknown SnapWheel action identifier in backup throws localized error
        var invalidDoc = harness1.container.settingsBackupCoordinator.makeBackupDocument()
        invalidDoc.snapWheelConfig?.outerSectors[0].actionIdentifier = "invalid:action"
        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        harness1.container.settingsViewModel.setLanguageOverride(.simplifiedChinese)
        do {
            try harness1.container.settingsBackupCoordinator.applyBackupDocument(invalidDoc)
            Issue.record("Expected SettingsBackupError.invalidDocument")
        } catch let error as SettingsBackupError {
            #expect(error.localizedDescription.contains("invalid:action"))
            #expect(error.localizedDescription.contains("未知的快捷面板动作标识"))
        }

        // Single-layer SystemGlassView verification across StagesBar, Switcher, SnapWheel, and SettingsView
        harness1.container.stagesBarController.show(pinned: true)
        #expect(m4cCountSystemGlassViews(in: harness1.container.stagesBarController.activePanel?.contentView) == 1)
        harness1.container.stagesBarController.hide()

        #expect(harness1.container.switcherController.show(scope: .allWindows, interactive: true) == true)
        #expect(m4cCountSystemGlassViews(in: harness1.container.switcherController.activePanel?.contentView) == 1)
        harness1.container.switcherController.dismiss()

        #expect(harness1.container.snapWheelController.show(atAppKitPoint: CGPoint(x: 600, y: 500)) == true)
        #expect(m4cCountSystemGlassViews(in: harness1.container.snapWheelController.activePanel?.contentView) == 1)
        harness1.container.snapWheelController.dismiss()

        let settingsHosting = NSHostingView(
            rootView: SettingsView(
                viewModel: harness1.container.settingsViewModel,
                forceVisualEffectFallback: true
            )
        )
        settingsHosting.frame = NSRect(x: 0, y: 0, width: 940, height: 640)
        settingsHosting.layoutSubtreeIfNeeded()
        #expect(m4cCountSystemGlassViews(in: settingsHosting) <= 1)
    }

    // MARK: - 7. M4C Polish Regressions

    @Test("M4C Polish Regressions: OpenAI/OpenAICompatible /responses testConnection, StagesBar isDraggingStage reset, and bilingual headless views")
    func m4cPolishRegressions() async throws {
        // 1. /responses payload branch sharing in both AIStagingViewModel & SettingsViewModel
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let http = M4CMockHTTPTransport()
        let byo = BYOAIStagingTransport(
            secretStore: harness.secretStore,
            httpTransport: http,
            allowUnauthenticatedLocalEndpoint: true
        )
        let aiManager = AIStagingManager(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            presetStore: harness.container.tabbedPresetStore,
            behaviorRules: harness.container.windowBehaviorRules,
            promptLibrary: harness.container.aiPromptLibrary,
            transport: byo
        )
        let aiController = AIStagingPanelController(
            manager: aiManager,
            byoTransport: byo,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { aiController.teardown() }

        let aiVM = aiController.viewModel
        aiVM.selectProvider(.openAI)
        aiVM.modelIdentifier = "gpt-4o"
        aiVM.endpointURLString = "https://api.openai.com/v1/responses"
        aiVM.saveAPIKey("sk-m4c-test")
        #expect(await aiVM.testConnection() == true)

        aiVM.selectProvider(.openAICompatible)
        aiVM.endpointURLString = "http://127.0.0.1:11434/v1/responses"
        aiVM.modelIdentifier = "llama3.2"
        #expect(await aiVM.testConnection() == true)

        #expect(http.capturedRequests.count == 2)
        for request in http.capturedRequests {
            let bodyData = try #require(request.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(json["input"] as? String == "ping")
            #expect(json["max_output_tokens"] as? Int == 16)
            #expect(json["messages"] == nil)
        }

        // SettingsViewModel.testAIConnection() also shares /responses for .openAICompatible
        let settingsVM = SettingsViewModel(
            preferencesStore: harness.container.preferencesStore,
            backupCoordinator: harness.container.settingsBackupCoordinator,
            permissionsManager: harness.container.permissionsManager,
            launchAtLogin: harness.container.settingsViewModel.launchAtLogin,
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            monitorManager: harness.container.monitorManager,
            monitorNicknameStore: harness.container.monitorNicknameStore,
            displaySpacingConfig: harness.container.displaySpacingConfig,
            savedSetupLibrary: harness.container.savedSetupLibrary,
            workspaceRestoreEngine: harness.container.workspaceRestoreEngine,
            continuityCoordinator: harness.container.continuityCoordinator,
            snapWheelConfigStore: harness.container.snapWheelConfigStore,
            snapWheelEditorPresenter: harness.container.snapWheelEditorPresenter,
            switcherController: harness.container.switcherController,
            tabbedPresetStore: harness.container.tabbedPresetStore,
            aiStagingManager: aiManager,
            aiPromptLibrary: harness.container.aiPromptLibrary,
            byoAITransport: byo,
            userActionLibrary: harness.container.userActionLibrary,
            userActionRunner: harness.container.userActionRunner,
            appRoutingRuleStore: harness.container.appRoutingRuleStore,
            popupApps: harness.container.popupApps,
            stageExcludedApps: harness.container.stageExcludedApps,
            tileIgnoredApps: harness.container.tileIgnoredApps,
            windowBehaviorRules: harness.container.windowBehaviorRules,
            stageWindowPolicy: harness.container.stageWindowPolicy,
            shortcutPresetStore: harness.container.shortcutPresetStore,
            hotkeyRouter: harness.container.hotkeyRouter,
            symbolicHotKeyGuard: harness.container.symbolicHotKeyGuard,
            trackpadMonitor: harness.container.settingsViewModel.trackpadMonitor,
            multitouchWatcher: harness.container.multitouchWatcher
        )
        settingsVM.selectAIProvider(.openAICompatible)
        settingsVM.aiEndpointURLInput = "http://127.0.0.1:11434/v1/responses"
        settingsVM.aiModelInput = "llama3.2"
        #expect(await settingsVM.testAIConnection() == true)
        let settingsBodyData = try #require(http.capturedRequests.last?.httpBody)
        let settingsJSON = try #require(try JSONSerialization.jsonObject(with: settingsBodyData) as? [String: Any])
        #expect(settingsJSON["input"] as? String == "ping")
        #expect(settingsJSON["max_output_tokens"] as? Int == 16)
        #expect(settingsJSON["messages"] == nil)

        // 2. StagesBarController isDraggingStage lifecycle hardening & stale token guard
        let exposure = FakeDesktopExposureProvider()
        let mouseDownFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let stagesBar = StagesBarController(
            stageManager: harness.container.stageManager,
            windowTracker: harness.container.windowTracker,
            topologyProvider: harness.container.monitorManager,
            desktopExposure: exposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            isPrimaryMouseButtonDown: { mouseDownFlag.withLock { $0 } }
        )
        defer { stagesBar.teardown() }

        let token1 = stagesBar.beginStageDrag()
        #expect(stagesBar.isDraggingStage == true)
        #expect(stagesBar.viewModel.isDraggingStage == true)
        let token2 = stagesBar.beginStageDrag()
        stagesBar.endStageDrag(token: token1) // stale token must not clear token2
        #expect(stagesBar.isDraggingStage == true)
        stagesBar.endStageDrag(token: token2)
        #expect(stagesBar.isDraggingStage == false)
        #expect(stagesBar.viewModel.isDraggingStage == false)

        // hide() clears active stage drag
        _ = stagesBar.beginStageDrag()
        stagesBar.hide()
        #expect(stagesBar.isDraggingStage == false)

        // exposure activation clears stage drag even when pinned
        stagesBar.show(pinned: true)
        _ = stagesBar.beginStageDrag()
        exposure.setActiveState(.missionControl)
        await stagesBar.waitForPendingTransition()
        #expect(stagesBar.isDraggingStage == false)

        // mouse button down -> up release fallback in handleCursorMoved clears stage drag
        exposure.setActiveState(.none)
        await stagesBar.waitForPendingTransition()
        mouseDownFlag.withLock { $0 = true }
        _ = stagesBar.beginStageDrag()
        stagesBar.handleCursorMoved(toAppKitPoint: CGPoint(x: 400, y: 400))
        #expect(stagesBar.isDraggingStage == true)
        mouseDownFlag.withLock { $0 = false }
        stagesBar.handleCursorMoved(toAppKitPoint: CGPoint(x: 405, y: 405))
        #expect(stagesBar.isDraggingStage == false)

        // 3. Headless bilingual rendering across StagesBarView & SwitcherView (list + thumbnails/grid + diagnostics)
        _ = try await harness.container.stageManager.createStage(name: "Design", mode: .bentoBox, switchToNewStage: false)
        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        for lang in [AppLanguage.english, .simplifiedChinese] {
            L10n.activeLanguageOverride = lang
            for style in [StagesBarPreviewStyle.list, .thumbnails, .collage] {
                stagesBar.setPreviewStyle(style)
                let sbHost = NSHostingView(
                    rootView: StagesBarView(viewModel: stagesBar.viewModel)
                        .environment(\.openStageForceVisualEffectFallback, true)
                )
                sbHost.frame = NSRect(x: 0, y: 0, width: 260, height: 600)
                sbHost.layoutSubtreeIfNeeded()
            }

            for mode in [SwitcherLayoutMode.grid, .list] {
                harness.container.switcherController.setLayoutMode(mode)
                let swHost = NSHostingView(
                    rootView: SwitcherView(viewModel: harness.container.switcherController.viewModel)
                        .environment(\.openStageForceVisualEffectFallback, true)
                )
                swHost.frame = NSRect(x: 0, y: 0, width: 820, height: 540)
                swHost.layoutSubtreeIfNeeded()
            }
        }
    }

    // MARK: - 6. Zero-Fluff UI Copy Hygiene Gate

    @Test("Zero tombstone copy, instruction-leakage phrases, self-congratulatory fluff, or internal Swift symbol names in user-facing UI strings")
    func zeroTombstoneOrFluffCopyInUserFacingSurfaces() throws {
        let universalChinese: [String] = [
            "未实现", "暂不支持", "暂未开放", "敬请期待", "即将推出",
            "已按要求隐藏", "按要求隐藏", "已过滤", "不包含", "仅展示", "仅显示",
            "无远程解锁", "无需智能插座", "隐私脱敏",
            "点击查看详情", "点击修改", "点击前置", "点击体验", "点击 Restore", "点击绿灯", "点击标签条",
            "按场景聚合", "自动汇总", "管理器尚未挂载",
            "KeychainSecretStore", "SymbolicHotKeyGuard", "WindowStashWatchdog",
            "NSApplication.didBecomeActiveNotification", "ScreenCaptureKit", "MultitouchSupport.framework"
        ]
        let universalEnglishPatterns: [(label: String, pattern: String)] = [
            ("not implemented", #"\bnot (?:yet )?implemented\b"#),
            ("not supported yet", #"\bnot supported yet\b"#),
            ("coming soon", #"\bcoming soon\b"#),
            ("hidden as requested", #"\bhidden as requested\b"#),
            ("filtered out", #"\bfiltered out\b"#),
            ("only displays/shows", #"\bonly (?:displays|shows)\b"#),
            ("no remote unlock", #"\bno remote unlock\b"#),
            ("zero/no smart plug", #"\b(?:zero|no) smart plugs?\b"#),
            ("privacy-sanitized", #"\bprivacy-sanitized\b"#),
            ("click to ...", #"\bclick to (?:view details|edit|focus|bring to front|switch foreground)\b"#),
            ("click Restore/green traffic light/tab bar", #"\bclick (?:restore|green traffic light|tab bar)\b"#),
            ("manager is not attached", #"\bmanager is not attached\b"#),
            ("KeychainSecretStore", #"KeychainSecretStore"#),
            ("SymbolicHotKeyGuard", #"SymbolicHotKeyGuard"#),
            ("WindowStashWatchdog", #"WindowStashWatchdog"#),
            ("NSApplication.didBecomeActiveNotification", #"NSApplication\.didBecomeActiveNotification"#),
            ("ScreenCaptureKit", #"ScreenCaptureKit"#),
            ("MultitouchSupport.framework", #"MultitouchSupport\.framework"#)
        ]

        let appOnlyChinese: [String] = [
            "默认关闭", "纯本地运行", "仅安全存储", "无 VNC",
            "只读视图", "只读状态视图", "不影响离线", "不受影响",
            "3 层协同", "3 钩子", "反向门禁", "禁开新大坑",
            "DisplayHoldingStage", "CVDisplayLink"
        ]
        let appOnlyEnglishPatterns: [(label: String, pattern: String)] = [
            ("off by default", #"\boff by default\b"#),
            ("default off", #"\bdefault off\b"#),
            ("zero vnc", #"\bzero vnc\b"#),
            ("stored strictly in", #"\bstored strictly in\b"#),
            ("read-only view/status/live", #"\bread-only (?:view|status|live)\b"#),
            ("keeps offline tasks alive", #"\bkeeps offline tasks alive\b"#),
            ("stay untouched", #"\bstay untouched\b"#),
            ("remain undisturbed", #"\bremain undisturbed\b"#),
            ("3 hooks", #"\b3 hooks\b"#),
            ("DisplayHoldingStage", #"DisplayHoldingStage"#),
            ("CVDisplayLink", #"CVDisplayLink"#)
        ]

        let universalEnglishRegexes = try universalEnglishPatterns.map {
            ($0.label, try NSRegularExpression(pattern: $0.pattern, options: [.caseInsensitive]))
        }
        let appOnlyEnglishRegexes = try appOnlyEnglishPatterns.map {
            ($0.label, try NSRegularExpression(pattern: $0.pattern, options: [.caseInsensitive]))
        }

        var violations: [String] = []

        func checkText(_ text: String, source: String, includeAppOnly: Bool) {
            for term in universalChinese where text.contains(term) {
                violations.append("\(source) [\(term)]: \(text)")
            }
            let nsRange = NSRange(text.startIndex..., in: text)
            for (label, regex) in universalEnglishRegexes where regex.firstMatch(in: text, range: nsRange) != nil {
                violations.append("\(source) [\(label)]: \(text)")
            }
            if includeAppOnly {
                for term in appOnlyChinese where text.contains(term) {
                    violations.append("\(source) [\(term)]: \(text)")
                }
                for (label, regex) in appOnlyEnglishRegexes where regex.firstMatch(in: text, range: nsRange) != nil {
                    violations.append("\(source) [\(label)]: \(text)")
                }
            }
        }

        // 1. Localizable.strings values (en & zh-Hans)
        let enTable = try #require(L10n.loadStringsTable(for: .english, searchDirectories: [Self.localizationsDirURL]))
        let zhTable = try #require(L10n.loadStringsTable(for: .simplifiedChinese, searchDirectories: [Self.localizationsDirURL]))
        for (key, value) in enTable.sorted(by: { $0.key < $1.key }) {
            checkText(value, source: "en.Localizable.strings:\(key)", includeAppOnly: true)
        }
        for (key, value) in zhTable.sorted(by: { $0.key < $1.key }) {
            checkText(value, source: "zh-Hans.Localizable.strings:\(key)", includeAppOnly: true)
        }

        // 2. Fallback string literals inside L10n.string(...) calls in Sources/OpenStage/UI/**/*.swift
        let stringLiteralRegex = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
        let uiDir = Self.repoRootURL.appendingPathComponent("Sources/OpenStage/UI", isDirectory: true)
        for fileURL in try Self.swiftFiles(under: uiDir) {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            var searchStart = content.startIndex
            while let callRange = content.range(of: "L10n.string(", range: searchStart..<content.endIndex) {
                var depth = 1
                var cursor = callRange.upperBound
                var inString = false
                var escaped = false
                while cursor < content.endIndex && depth > 0 {
                    let ch = content[cursor]
                    if inString {
                        if escaped {
                            escaped = false
                        } else if ch == "\\" {
                            escaped = true
                        } else if ch == "\"" {
                            inString = false
                        }
                    } else if ch == "\"" {
                        inString = true
                    } else if ch == "(" {
                        depth += 1
                    } else if ch == ")" {
                        depth -= 1
                    }
                    cursor = content.index(after: cursor)
                }
                let callArgs = String(content[callRange.upperBound..<(depth == 0 ? content.index(before: cursor) : cursor)])
                let nsArgs = callArgs as NSString
                let matches = stringLiteralRegex.matches(in: callArgs, range: NSRange(location: 0, length: nsArgs.length))
                // Skip the first quoted literal (the localization key itself) and comment lines.
                let lineStart = content[..<callRange.lowerBound].lastIndex(of: "\n").map { content.index(after: $0) } ?? content.startIndex
                let linePrefix = content[lineStart..<callRange.lowerBound].trimmingCharacters(in: .whitespaces)
                if !linePrefix.hasPrefix("//"), matches.count > 1 {
                    let line = content[..<callRange.lowerBound].filter { $0 == "\n" }.count + 1
                    for match in matches.dropFirst() {
                        let literal = nsArgs.substring(with: match.range(at: 1))
                        checkText(literal, source: "\(fileURL.lastPathComponent):\(line)", includeAppOnly: true)
                    }
                }
                searchStart = cursor
            }
        }

        // 3. Embedded mobilePWAHTML templates (PhoneStatusHTTPServer & RemoteWindowWebServer)
        let pwaFiles = [
            "Sources/OpenStage/System/Lifecycle/PhoneStatusHTTPServer.swift",
            "Sources/OpenStage/System/RemoteWindow/RemoteWindowWebServer.swift"
        ]
        for relPath in pwaFiles {
            let url = Self.repoRootURL.appendingPathComponent(relPath)
            let content = try String(contentsOf: url, encoding: .utf8)
            guard let start = content.range(of: "mobilePWAHTML = \"\"\""),
                  let end = content.range(of: "\"\"\"", range: start.upperBound..<content.endIndex) else {
                Issue.record("Could not locate mobilePWAHTML in \(relPath)")
                continue
            }
            let html = String(content[start.upperBound..<end.lowerBound])
            let baseLine = content[..<start.upperBound].filter { $0 == "\n" }.count + 1
            for (offset, line) in html.components(separatedBy: .newlines).enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") || trimmed.hasPrefix("<!--") { continue }
                checkText(trimmed, source: "\(url.lastPathComponent):\(baseLine + offset)", includeAppOnly: true)
            }

            // Also check devgate service registration label/description shown in /_panel.
            let devgateDescRegex = try NSRegularExpression(pattern: #"description:\s*"((?:[^"\\]|\\.)*)""#)
            if let regRange = content.range(of: "registrar.register(") {
                let slice = String(content[regRange.upperBound..<content.endIndex].prefix(400))
                let nsSlice = slice as NSString
                for match in devgateDescRegex.matches(in: slice, range: NSRange(location: 0, length: nsSlice.length)) {
                    let desc = nsSlice.substring(with: match.range(at: 1))
                    checkText(desc, source: "\(url.lastPathComponent):devgate.description", includeAppOnly: true)
                }
            }
        }

        // 4. Static site files (universal tombstone/fluff/internal-symbol rules only; llms*.txt excluded as LLM reference sheets)
        let siteFiles = [
            "site/index.html",
            "site/docs.html",
            "site/i18n.js",
            "site/docs.js",
            "site/sandboxes.js",
            "site/app.js"
        ]
        for relPath in siteFiles {
            let url = Self.repoRootURL.appendingPathComponent(relPath)
            let content = try String(contentsOf: url, encoding: .utf8)
            for (idx, line) in content.components(separatedBy: .newlines).enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") || trimmed.hasPrefix("<!--") { continue }
                checkText(trimmed, source: "\(relPath):\(idx + 1)", includeAppOnly: false)
            }
        }

        #expect(violations.isEmpty, "UI copy hygiene violations (\(violations.count)):\n\(violations.joined(separator: "\n"))")
    }
}
