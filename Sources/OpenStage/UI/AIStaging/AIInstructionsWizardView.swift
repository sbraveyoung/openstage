import OpenStageCore
import OpenStagePersistence
import SwiftUI

/// 4-step interactive wizard guiding users to craft structured AI Staging instructions (P3-1).
public struct AIInstructionsWizardView: View {
    public enum Step: Int, CaseIterable, Identifiable {
        case goal = 0
        case appGroups = 1
        case displayStrategy = 2
        case review = 3

        public var id: Int { rawValue }
    }

    public let language: AppLanguage
    public let appGroups: [AppGroupRecord]
    public let onSaveInstructions: (String) -> Void
    public let onCancel: () -> Void

    @State private var currentStep: Step = .goal
    @State private var workflowGoal: String = "Separate deep coding, browser research, and communication into focused Stages."
    @State private var selectedGroupIDs: Set<UUID> = []
    @State private var preferredCodingMode: DefaultWindowMode = .bentoBox
    @State private var keepSharedAppsEverywhere: Bool = true
    @State private var customNotes: String = ""

    public init(
        language: AppLanguage = L10n.activeLanguageOverride,
        appGroups: [AppGroupRecord] = AppGroupStore.defaultGroups,
        onSaveInstructions: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.language = language
        self.appGroups = appGroups
        self.onSaveInstructions = onSaveInstructions
        self.onCancel = onCancel
    }

    public var generatedPrompt: String {
        var lines: [String] = []
        lines.append("Goal: \(workflowGoal)")
        let chosen = appGroups.filter { selectedGroupIDs.contains($0.id) }
        if !chosen.isEmpty {
            lines.append("App Groups:")
            for g in chosen {
                lines.append("- \(g.name): \(g.bundleIdentifiers.joined(separator: ", "))")
            }
        }
        lines.append("Preferred layout mode for primary work stage: \(preferredCodingMode.rawValue).")
        if keepSharedAppsEverywhere {
            lines.append("Keep music, notes, and quick utility popups accessible across Stages.")
        }
        let trimmedNotes = customNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            lines.append("Additional constraints: \(trimmedNotes)")
        }
        return lines.joined(separator: "\n")
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.string("aistaging.wizard.title", language: language, fallback: "AI Instructions Wizard"))
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(currentStep.rawValue + 1) / \(Step.allCases.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: Double(currentStep.rawValue + 1), total: Double(Step.allCases.count))

            Group {
                switch currentStep {
                case .goal:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.string("aistaging.wizard.step1", language: language, fallback: "1. Describe your primary workspace goal"))
                            .font(.headline)
                        TextEditor(text: $workflowGoal)
                            .frame(minHeight: 110)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.15)))
                    }
                case .appGroups:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.string("aistaging.wizard.step2", language: language, fallback: "2. Select reusable App Groups to organize"))
                            .font(.headline)
                        ForEach(appGroups) { group in
                            Toggle(
                                "\(group.name) (\(group.bundleIdentifiers.count))",
                                isOn: Binding(
                                    get: { selectedGroupIDs.contains(group.id) },
                                    set: { on in
                                        if on { selectedGroupIDs.insert(group.id) } else { selectedGroupIDs.remove(group.id) }
                                    }
                                )
                            )
                        }
                    }
                case .displayStrategy:
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.string("aistaging.wizard.step3", language: language, fallback: "3. Display & Layout Preferences"))
                            .font(.headline)
                        LabeledContent(L10n.string("aistaging.wizard.primary_mode", language: language, fallback: "Primary Mode")) {
                            Picker("", selection: $preferredCodingMode) {
                                Text(L10n.string("mode.native", language: language, fallback: "macOS Native")).tag(DefaultWindowMode.native)
                                Text(L10n.string("mode.bento_box", language: language, fallback: "Bento Box")).tag(DefaultWindowMode.bentoBox)
                                Text(L10n.string("mode.tabstack", language: language, fallback: "TabStack")).tag(DefaultWindowMode.tabbedLayout)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }
                        Toggle(
                            L10n.string("aistaging.wizard.keep_shared", language: language, fallback: "Keep utility/shared apps accessible across Stages"),
                            isOn: $keepSharedAppsEverywhere
                        )
                        TextField(
                            L10n.string("aistaging.wizard.extra_rules", language: language, fallback: "Extra rules (optional)"),
                            text: $customNotes
                        )
                    }
                case .review:
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.string("aistaging.wizard.step4", language: language, fallback: "4. Review Generated Instructions"))
                            .font(.headline)
                        ScrollView {
                            Text(generatedPrompt)
                                .font(.caption.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .frame(minHeight: 120)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack {
                Button(L10n.string("common.cancel", language: language, fallback: "Cancel"), action: onCancel)
                Spacer()
                if currentStep.rawValue > 0 {
                    Button(L10n.string("onboarding.action.back", language: language, fallback: "Back")) {
                        if let prev = Step(rawValue: currentStep.rawValue - 1) {
                            currentStep = prev
                        }
                    }
                }
                if currentStep == .review {
                    Button(L10n.string("common.save", language: language, fallback: "Save")) {
                        onSaveInstructions(generatedPrompt)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(L10n.string("common.continue", language: language, fallback: "Continue")) {
                        if let next = Step(rawValue: currentStep.rawValue + 1) {
                            currentStep = next
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(18)
        .frame(width: 480, height: 340)
    }
}
