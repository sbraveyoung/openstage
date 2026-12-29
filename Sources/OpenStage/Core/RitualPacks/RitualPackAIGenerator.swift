import Foundation
import OpenStagePersistence

/// Generates validated `RitualPackRecord` definitions from natural language
/// via the configured `BYOAIStagingTransport`, falling back to a deterministic
/// offline Chinese/English parser when no provider API key is available.
public enum RitualPackAIGenerator: Sendable {
    public struct GenerationResult: Sendable, Equatable {
        public let pack: RitualPackRecord
        public let usedAI: Bool

        public init(pack: RitualPackRecord, usedAI: Bool) {
            self.pack = pack
            self.usedAI = usedAI
        }
    }

    private static let systemPrompt = """
    Convert the user's habit or reminder description into ONE strict JSON object matching this exact schema (no prose, no markdown):
    {
      "slug": "lowercase-ascii-slug",
      "name": "Short title (max 24 chars)",
      "detail": "Concise instruction (max 80 chars)",
      "symbolName": "valid SF Symbol name e.g. figure.core.training, drop.fill, fork.knife, eye.fill, figure.flexibility",
      "category": "health | meal | exercise | eyeCare | focus | custom",
      "enabled": true,
      "trigger": { "kind": "interval", "minutes": 45 } | { "kind": "dailyTime", "minutesFromMidnight": 720 } | { "kind": "continuousWork", "minutes": 60 } | { "kind": "stageTransition" } | { "kind": "manual" },
      "activeWindowStartMinutes": 570,
      "activeWindowEndMinutes": 1290,
      "activeWeekdays": [1,2,3,4,5,6,7], // Apple Calendar weekday: 1=Sun, 2=Mon..6=Fri, 7=Sat
      "presentation": "floatingCard | rimGlow | pacerRing",
      "rimTone": "accent | warm | calm | warning",
      "rimDurationSeconds": 15,
      "pacer": {
        "phases": [{ "label": "收缩", "kind": "contract | hold | relax | inhale | exhale | move", "durationSeconds": 5 }],
        "cycles": 8,
        "enableAudioCue": true,
        "placement": "followCursor | screenCenter"
      },
      "contextGuard": {
        "deferDuringMeeting": true,
        "deferUntilStageTransition": false,
        "scopedStageIDs": [],
        "respectSleepCurfew": true
      },
      "snoozeMinutes": 5
    }
    When presentation is not pacerRing, set "pacer": null. Never disable respectSleepCurfew.
    """

    public static func generate(
        prompt: String,
        transport: BYOAIStagingTransport,
        promptLibrary: AIPromptLibrary,
        useChinese: Bool
    ) async -> GenerationResult {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return GenerationResult(
                pack: generateOfflineFallback(prompt: trimmed, useChinese: useChinese),
                usedAI: false
            )
        }

        let settings = promptLibrary.providerSettings()
        if settings.provider != .appleIntelligence {
            do {
                let raw = try await transport.completeRawJSON(
                    systemPrompt: systemPrompt,
                    userPrompt: trimmed,
                    provider: settings.provider,
                    endpointURLString: settings.endpointURLString,
                    modelIdentifier: settings.modelIdentifier
                )
                if let parsed = decodePack(fromRawText: raw) {
                    return GenerationResult(pack: parsed, usedAI: true)
                }
            } catch {
                // Fall back gracefully to offline deterministic template parser.
            }
        }

        return GenerationResult(
            pack: generateOfflineFallback(prompt: trimmed, useChinese: useChinese),
            usedAI: false
        )
    }

    public static func decodePack(fromRawText rawText: String) -> RitualPackRecord? {
        let decoder = JSONDecoder()
        for candidate in BYOAIStagingTransport.extractJSONCandidates(fromRawText: rawText) {
            guard let data = candidate.data(using: .utf8),
                  let decoded = try? decoder.decode(RitualPackRecord.self, from: data) else {
                continue
            }
            var adjusted = decoded
            adjusted.id = UUID()
            adjusted.isBuiltIn = false
            adjusted.contextGuard.respectSleepCurfew = true
            if let validated = try? adjusted.validated() {
                return validated
            }
        }
        return nil
    }

    /// Deterministic offline parser handling common Chinese & English requests.
    public static func generateOfflineFallback(prompt: String, useChinese: Bool) -> RitualPackRecord {
        let raw = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()

        // Detect weekday restriction (e.g. 工作日 / weekdays); Apple Calendar 1=Sun, 2=Mon...6=Fri, 7=Sat
        let weekdays: Set<Int> = (raw.contains("工作日") || lower.contains("weekday"))
            ? Set(2...6)
            : Set(1...7)

        // Detect context guards & pacer placement
        let deferMeeting = !(raw.contains("不延后") || lower.contains("always show"))
        let deferStage = raw.contains("切舞台") || raw.contains("切换") || lower.contains("stage switch") || lower.contains("transition")
        let wantsCursor = raw.contains("跟随鼠标") || raw.contains("鼠标") || raw.contains("光标") || lower.contains("cursor") || lower.contains("mouse")
        let negatesCenter = raw.contains("不要居中") || raw.contains("不居中") || lower.contains("not center") || lower.contains("no center")
        let wantsCenter = !negatesCenter && (raw.contains("居中") || lower.contains("center"))
        let requestedPacerPlacement: RitualPacerPlacement = wantsCursor ? .followCursor : .screenCenter

        // Detect category / preset template
        var category: RitualPackCategory = .custom
        var symbol = "sparkles"
        var slug = "custom-ritual"
        var name = useChinese ? "自定义提醒" : "Custom Ritual"
        var detail = raw.isEmpty ? (useChinese ? "按时完成本项节律动作" : "Complete this routine check-in.") : String(raw.prefix(80))
        var presentation: RitualPresentationKind = .floatingCard
        var rimTone: RitualRimTone = .accent
        var rimDuration = 15
        var pacer: RitualPacerConfigRecord?

        if raw.contains("提肛") || lower.contains("kegel") || lower.contains("pelvic") {
            category = .health
            symbol = "figure.core.training"
            slug = "kegel-custom"
            name = useChinese ? "定时提肛" : "Pelvic Floor Pacer"
            presentation = .pacerRing
            let contractSec = extractSeconds(in: raw, labels: ["收缩", "收", "提", "contract", "squeeze"]) ?? 5
            let relaxSec = extractSeconds(in: raw, labels: ["放松", "放", "relax", "release"]) ?? 5
            let cycles = extractCycles(in: raw) ?? 8
            pacer = RitualPacerConfigRecord(
                phases: [
                    PacerPhaseStepRecord(label: useChinese ? "收缩" : "Contract", kind: .contract, durationSeconds: contractSec),
                    PacerPhaseStepRecord(label: useChinese ? "放松" : "Relax", kind: .relax, durationSeconds: relaxSec)
                ],
                cycles: cycles,
                enableAudioCue: true,
                placement: wantsCenter ? .screenCenter : .followCursor
            )
            detail = useChinese
                ? "收缩 \(contractSec) 秒、放松 \(relaxSec) 秒，共 \(cycles) 组"
                : "Contract \(contractSec)s, relax \(relaxSec)s × \(cycles) cycles"
        } else if raw.contains("喝水") || raw.contains("饮水") || lower.contains("water") || lower.contains("hydrat") {
            category = .health
            symbol = "drop.fill"
            slug = "hydration-custom"
            name = useChinese ? "定时喝水" : "Hydration Pulse"
            presentation = .rimGlow
            rimTone = .calm
            rimDuration = 12
            detail = useChinese ? "补充一杯温水" : "Drink a glass of water"
        } else if raw.contains("午饭") || raw.contains("午餐") || lower.contains("lunch") {
            category = .meal
            symbol = "fork.knife"
            slug = "lunch-custom"
            name = useChinese ? "午饭提醒" : "Lunch Break"
            presentation = .floatingCard
            rimTone = .warm
            detail = useChinese ? "放下工作去吃午饭" : "Step away for lunch"
        } else if raw.contains("晚饭") || raw.contains("晚餐") || lower.contains("dinner") {
            category = .meal
            symbol = "takeoutbag.and.cup.and.straw"
            slug = "dinner-custom"
            name = useChinese ? "晚饭提醒" : "Dinner Break"
            presentation = .floatingCard
            rimTone = .warm
            detail = useChinese ? "按时吃晚饭" : "Take a break for dinner"
        } else if raw.contains("拉伸") || raw.contains("颈椎") || raw.contains("运动") || lower.contains("stretch") || lower.contains("exercise") {
            category = .exercise
            symbol = "figure.flexibility"
            slug = "stretch-custom"
            name = useChinese ? "工间拉伸" : "Desk Stretch"
            presentation = .pacerRing
            let moveSec = extractSeconds(in: raw, labels: ["拉伸", "伸展", "move", "stretch"]) ?? 15
            let relaxSec = extractSeconds(in: raw, labels: ["放松", "休息", "relax", "rest"]) ?? 10
            let cycles = extractCycles(in: raw) ?? 4
            pacer = RitualPacerConfigRecord(
                phases: [
                    PacerPhaseStepRecord(label: useChinese ? "伸展" : "Stretch", kind: .move, durationSeconds: moveSec),
                    PacerPhaseStepRecord(label: useChinese ? "放松" : "Release", kind: .relax, durationSeconds: relaxSec)
                ],
                cycles: cycles,
                enableAudioCue: false,
                placement: requestedPacerPlacement
            )
            detail = useChinese ? "肩颈伸展放松" : "Stretch shoulders and neck"
        } else if raw.contains("护眼") || raw.contains("眨眼") || raw.contains("远眺") || lower.contains("eye") || lower.contains("blink") {
            category = .eyeCare
            symbol = "eye.fill"
            slug = "eyecare-custom"
            name = useChinese ? "护眼远眺" : "Eye Rest"
            presentation = .rimGlow
            rimTone = .accent
            rimDuration = 20
            detail = useChinese ? "远眺 6 米放松 20 秒" : "Look 20 ft away for 20s"
        } else if raw.contains("呼吸") || lower.contains("breath") {
            category = .health
            symbol = "wind"
            slug = "breathing-custom"
            name = useChinese ? "呼吸节拍" : "Breathing Pacer"
            presentation = .pacerRing
            let inhaleSec = extractSeconds(in: raw, labels: ["吸气", "吸", "inhale"]) ?? 4
            let exhaleSec = extractSeconds(in: raw, labels: ["呼气", "呼", "exhale"]) ?? 6
            let cycles = extractCycles(in: raw) ?? 6
            pacer = RitualPacerConfigRecord(
                phases: [
                    PacerPhaseStepRecord(label: useChinese ? "吸气" : "Inhale", kind: .inhale, durationSeconds: inhaleSec),
                    PacerPhaseStepRecord(label: useChinese ? "呼气" : "Exhale", kind: .exhale, durationSeconds: exhaleSec)
                ],
                cycles: cycles,
                enableAudioCue: true,
                placement: requestedPacerPlacement
            )
            detail = useChinese ? "慢速呼吸节拍" : "Calm paced breathing"
        } else if !raw.isEmpty {
            name = String(raw.prefix(20))
            let asciiSlug = RitualPackRecord.sanitizeSlug(raw)
            if !asciiSlug.isEmpty {
                slug = asciiSlug
            }
        }

        // Detect trigger
        let trigger: RitualTriggerRecord
        if let clockMinutes = extractClockTime(in: raw) {
            trigger = .dailyTime(minutesFromMidnight: clockMinutes)
        } else if let intervalMinutes = extractIntervalMinutes(in: raw) {
            if raw.contains("连续") || lower.contains("continuous") {
                trigger = .continuousWork(minutes: min(max(5, intervalMinutes), 240))
            } else {
                trigger = .interval(minutes: min(max(5, intervalMinutes), 720))
            }
        } else if raw.contains("午饭") || lower.contains("lunch") {
            trigger = .dailyTime(minutesFromMidnight: 12 * 60)
        } else if raw.contains("晚饭") || lower.contains("dinner") {
            trigger = .dailyTime(minutesFromMidnight: 18 * 60 + 30)
        } else {
            trigger = .interval(minutes: 45)
        }

        // Detect active window (e.g., 10-18点)
        let (windowStart, windowEnd) = extractActiveWindow(in: raw) ?? (9 * 60, 21 * 60 + 30)

        let candidate = RitualPackRecord(
            id: UUID(),
            slug: slug,
            name: name,
            detail: detail,
            symbolName: symbol,
            category: category,
            isBuiltIn: false,
            enabled: true,
            trigger: trigger,
            activeWindowStartMinutes: windowStart,
            activeWindowEndMinutes: windowEnd,
            activeWeekdays: weekdays,
            presentation: presentation,
            rimTone: rimTone,
            rimDurationSeconds: rimDuration,
            pacer: pacer,
            contextGuard: RitualContextGuardRecord(
                deferDuringMeeting: deferMeeting,
                deferUntilStageTransition: deferStage,
                scopedStageIDs: [],
                respectSleepCurfew: true
            ),
            actionHook: .none,
            snoozeMinutes: 5
        )
        return (try? candidate.validated()) ?? RitualPackRecord(
            id: UUID(),
            slug: "custom-ritual",
            name: useChinese ? "自定义提醒" : "Custom Ritual",
            detail: detail,
            symbolName: "sparkles",
            category: .custom,
            isBuiltIn: false,
            enabled: true,
            trigger: .interval(minutes: 45),
            presentation: .floatingCard
        )
    }

    // MARK: - Regex Helpers

    private static func firstIntMatch(pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let numRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return Int(text[numRange])
    }

    private static func extractIntervalMinutes(in text: String) -> Int? {
        if let mins = firstIntMatch(pattern: #"(?:每|every)\s*(\d{1,3})\s*(?:分钟|分|min|minutes?)"#, in: text) {
            return mins
        }
        if let hours = firstIntMatch(pattern: #"(?:每|every)\s*(\d{1,2})\s*(?:小时|h|hours?)"#, in: text) {
            return hours * 60
        }
        return nil
    }

    private static func extractClockTime(in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"\b([01]?\d|2[0-3]):([0-5]\d)\b"#) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let hRange = Range(match.range(at: 1), in: text),
              let mRange = Range(match.range(at: 2), in: text),
              let h = Int(text[hRange]),
              let m = Int(text[mRange]) else {
            return nil
        }
        return h * 60 + m
    }

    private static func extractActiveWindow(in text: String) -> (Int, Int)? {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\d\-–~])([01]?\d|2[0-3])\s*[-–~至到]\s*([01]?\d|2[0-3])\s*(?:点|时)?(?!\s*[-–~]|\d)"#) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let startRange = Range(match.range(at: 1), in: text),
              let endRange = Range(match.range(at: 2), in: text),
              let startH = Int(text[startRange]),
              let endH = Int(text[endRange]),
              startH != endH else {
            return nil
        }
        return (startH * 60, endH * 60)
    }

    private static func extractSeconds(in text: String, labels: [String]) -> Int? {
        for label in labels {
            let escaped = NSRegularExpression.escapedPattern(for: label)
            if let value = firstIntMatch(pattern: "\(escaped)\\s*(\\d{1,3})\\s*(?:秒|s|sec)", in: text) {
                return PacerPhaseStepRecord.clampDuration(value)
            }
            if let value = firstIntMatch(pattern: "(\\d{1,3})\\s*(?:秒|s|sec)\\s*\(escaped)", in: text) {
                return PacerPhaseStepRecord.clampDuration(value)
            }
        }
        return nil
    }

    private static func extractCycles(in text: String) -> Int? {
        if let value = firstIntMatch(pattern: #"(\d{1,2})\s*(?:组|次|轮|cycles?|reps?|sets?)"#, in: text) {
            return RitualPacerConfigRecord.clampCycles(value)
        }
        return nil
    }
}
