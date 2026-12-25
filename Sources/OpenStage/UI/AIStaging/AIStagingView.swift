import AppKit
import OpenStageCore
import OpenStagePersistence
import SwiftUI

/// SwiftUI composer, `@` mention autocomplete, BYOAI Keychain settings drawer,
/// and Review confirmation checklist hosted inside `AIStagingGlassPanel`.
public struct AIStagingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable public var viewModel: AIStagingViewModel
    @State private var newPromptName: String = ""
    @State private var showSavePromptField: Bool = false
    @State private var activePromptPreview: AIStagingPromptPreview?
    @State private var showPromptPreview: Bool = false
    @State private var connectionTestTask: Task<Void, Never>?

    public init(viewModel: AIStagingViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let _ = viewModel.languageRevision
        VStack(alignment: .leading, spacing: 12) {
            headerBar
            promptComposerSection
            if viewModel.isProviderDrawerExpanded {
                providerDrawerSection
            }
            if let plan = viewModel.pendingPlan {
                reviewGateSection(plan: plan)
            }
            footerBar
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 420)
        .tint(ObsidianTheme.primaryAccent(for: colorScheme))
        .sheet(isPresented: $showPromptPreview) {
            if let preview = activePromptPreview {
                AIStagingPromptPreviewSheetView(preview: preview) {
                    showPromptPreview = false
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: L10n.languageDidChangeNotification)) { _ in
            viewModel.refreshLocalization()
        }
        .onDisappear {
            connectionTestTask?.cancel()
            connectionTestTask = nil
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Label(L10n.string("aistaging.title", fallback: "AI Staging"), systemImage: "sparkles")
                .font(.headline)

            Text("\(AIProviderMetadata.displayName(for: viewModel.selectedProvider)) · \(viewModel.modelIdentifier)")
                .font(.caption.weight(.semibold).monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                        .fill(ObsidianTheme.wellBackground(for: colorScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                        )
                )
                .frame(maxWidth: 210, alignment: .leading)

            if viewModel.isOnDeviceProviderSelected {
                GlassStatusBadge(
                    L10n.string("ai_v2.badge.on_device", fallback: "On-Device"),
                    tone: viewModel.onDeviceModelAvailability.isAvailable ? .success : .warning,
                    compact: true
                )
            } else {
                GlassStatusBadge(
                    viewModel.hasStoredAPIKey
                        ? L10n.string("aistaging.badge.keychain_ready", fallback: "Keychain Ready")
                        : L10n.string("aistaging.badge.no_key", fallback: "No Key"),
                    tone: viewModel.hasStoredAPIKey ? .success : .warning,
                    compact: true
                )
            }

            if viewModel.chatTurnCount > 0 {
                GlassStatusBadge(
                    String(
                        format: L10n.string("aistaging.chat.turns_format", fallback: "%d Turns"),
                        viewModel.chatTurnCount
                    ),
                    tone: .info,
                    compact: true
                )
            }

            Spacer()
                .contentShape(Rectangle())

            Button {
                withAnimation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)) {
                    viewModel.isProviderDrawerExpanded.toggle()
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(L10n.string("aistaging.tooltip.configure_provider", fallback: "Configure AI Provider & Keychain API Key"))
            .accessibilityLabel(Text(L10n.string("aistaging.tooltip.configure_provider", fallback: "Configure AI Provider & Keychain API Key")))

            Button {
                viewModel.closePanel()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(L10n.string("common.close", fallback: "Close"))
            .accessibilityLabel(Text(L10n.string("common.close", fallback: "Close")))
        }
    }

    // MARK: - Prompt Composer & `@` Mentions

    private var promptComposerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Menu {
                    ForEach(viewModel.prompts, id: \.id) { template in
                        Button(
                            template.isBuiltIn
                                ? template.name
                                : String(
                                    format: L10n.string("aistaging.template.custom_format", fallback: "%@ (Custom)"),
                                    template.name
                                )
                        ) {
                            viewModel.selectPromptTemplate(template)
                        }
                    }
                } label: {
                    Label(L10n.string("aistaging.action.prompt_library", fallback: "Prompt Library"), systemImage: "text.book.closed")
                        .font(.caption)
                }

                Button {
                    showSavePromptField.toggle()
                } label: {
                    Label(L10n.string("aistaging.action.save_prompt", fallback: "Save Prompt"), systemImage: "bookmark")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    if let preview = viewModel.buildPromptPreview() {
                        activePromptPreview = preview
                        showPromptPreview = true
                    }
                } label: {
                    Label(
                        L10n.string("aistaging.action.preview_prompt", fallback: "Prompt Preview"),
                        systemImage: "doc.text.magnifyingglass"
                    )
                    .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                if viewModel.isGenerating {
                    ProgressView()
                        .controlSize(.small)
                }

                Button(L10n.string("aistaging.action.generate_plan", fallback: "Generate Plan")) {
                    if let controller = viewModel.controller {
                        controller.launchSubmitTask()
                    } else {
                        Task { await viewModel.submitPrompt() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(
                    viewModel.isGenerating
                        || viewModel.isExecuting
                        || viewModel.promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }

            if showSavePromptField {
                HStack(spacing: 8) {
                    TextField(
                        L10n.string("aistaging.placeholder.custom_prompt_name", fallback: "Custom prompt name…"),
                        text: $newPromptName
                    )
                        .textFieldStyle(.roundedBorder)
                    Button(L10n.string("common.save", fallback: "Save")) {
                        viewModel.saveCustomPrompt(name: newPromptName)
                        newPromptName = ""
                        showSavePromptField = false
                    }
                    .disabled(newPromptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            AIStagingPromptComposerView(
                viewModel: viewModel,
                promptText: viewModel.promptText,
                pendingCaretUTF16Offset: viewModel.pendingCaretUTF16Offset,
                placeholder: L10n.string(
                    "aistaging.placeholder.prompt",
                    fallback: "Describe how to organize stages & windows (type @stage, @app, @window, @display)…"
                )
            )
            .frame(minHeight: 74, maxHeight: 112)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
            )

            if !viewModel.mentionSuggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(viewModel.mentionSuggestions) { suggestion in
                            AIMentionSuggestionPill(
                                suggestion: suggestion,
                                kindTitle: localizedMentionKind(suggestion.kind),
                                onSelect: {
                                    viewModel.insertMentionSuggestion(suggestion)
                                }
                            )
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }

    // MARK: - BYOAI Provider & Keychain Drawer

    private var providerDrawerSection: some View {
        GlassCard(cornerRadius: 12, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Picker(
                        L10n.string("settings.ai_staging.provider", fallback: "Provider"),
                        selection: Binding(
                            get: { viewModel.selectedProvider },
                            set: { viewModel.selectProvider($0) }
                        )
                    ) {
                        ForEach(AIProviderMetadata.supportedProviders, id: \.rawValue) { provider in
                            Text(AIProviderMetadata.displayName(for: provider)).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 210)

                    if !viewModel.isOnDeviceProviderSelected {
                        TextField(
                            L10n.string("aistaging.placeholder.model", fallback: "Model (e.g. gpt-4o)"),
                            text: $viewModel.modelIdentifier
                        )
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { viewModel.saveProviderSettings() }

                        Menu(L10n.string("settings.ai_staging.catalog_preset", fallback: "Provider Catalog")) {
                            ForEach(ModelsDevCatalog.providers(prioritizing: viewModel.endpointRegion)) { descriptor in
                                Button("\(descriptor.displayName) (\(descriptor.defaultModel))") {
                                    viewModel.applyCatalogProvider(descriptor)
                                }
                            }
                        }
                        .controlSize(.small)
                    } else {
                        Spacer()
                        Button {
                            connectionTestTask?.cancel()
                            connectionTestTask = Task {
                                _ = await viewModel.testConnection()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if viewModel.isTestingConnection {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(L10n.string("ai_v2.on_device.check_availability", fallback: "Check Availability"))
                            }
                        }
                        .controlSize(.small)
                        .disabled(viewModel.isTestingConnection)
                    }
                }

                if !viewModel.isOnDeviceProviderSelected {
                    HStack(spacing: 8) {
                        Text(L10n.string("settings.ai_staging.endpoint_region", fallback: "Endpoint Region"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker(
                            L10n.string("settings.ai_staging.endpoint_region", fallback: "Endpoint Region"),
                            selection: Binding(
                                get: { viewModel.endpointRegion },
                                set: { viewModel.selectEndpointRegion($0) }
                            )
                        ) {
                            Text(L10n.string("settings.ai_staging.region.international", fallback: "International"))
                                .tag(AIEndpointRegionPreset.international)
                            Text(L10n.string("settings.ai_staging.region.domestic", fallback: "Domestic (CN)"))
                                .tag(AIEndpointRegionPreset.domestic)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 260)
                        Spacer()
                    }

                    TextField(
                        L10n.string(
                            "aistaging.placeholder.endpoint",
                            fallback: "Endpoint URL (optional for OpenAI/Anthropic; required for OpenAI-Compatible)"
                        ),
                        text: $viewModel.endpointURLString
                    )
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { viewModel.saveProviderSettings() }

                    HStack(spacing: 8) {
                        SecureField(
                            L10n.string("aistaging.placeholder.api_key", fallback: "API Key"),
                            text: $viewModel.apiKeyInput
                        )
                            .textFieldStyle(.roundedBorder)
                        Button(L10n.string("aistaging.action.save_key", fallback: "Save Key")) {
                            viewModel.saveAPIKey(viewModel.apiKeyInput)
                        }
                        .controlSize(.small)
                        .disabled(viewModel.apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if viewModel.hasStoredAPIKey {
                            Button(L10n.string("aistaging.action.clear_key", fallback: "Clear Key"), role: .destructive) {
                                viewModel.deleteAPIKey()
                            }
                            .controlSize(.small)
                        }

                        Button(L10n.string("aistaging.action.save_config", fallback: "Save Config")) {
                            viewModel.saveProviderSettings()
                        }
                        .controlSize(.small)

                        Button {
                            connectionTestTask?.cancel()
                            connectionTestTask = Task {
                                _ = await viewModel.testConnection()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if viewModel.isTestingConnection {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                                Text(L10n.string("settings.ai_staging.test_connection", fallback: "Test Connection"))
                            }
                        }
                        .controlSize(.small)
                        .disabled(viewModel.isTestingConnection)
                    }
                }

                if let testMsg = viewModel.connectionTestMessage {
                    GlassBanner(
                        tone: viewModel.connectionTestSucceeded ? .success : .error,
                        message: testMsg,
                        cornerRadius: 8
                    )
                }
            }
        }
    }

    // MARK: - Review Gate

    private func reviewGateSection(plan: AIStagingReviewPlan) -> some View {
        GlassCard(cornerRadius: 12, padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(
                        plan.summary.isEmpty
                            ? L10n.string("aistaging.review_title", fallback: "Review Proposed Plan")
                            : plan.summary
                    )
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(L10n.string("aistaging.action.select_all", fallback: "Select All")) {
                        viewModel.setAllStepsSelected(true)
                    }
                    .controlSize(.mini)
                    Button(L10n.string("aistaging.action.clear_selection", fallback: "Clear")) {
                        viewModel.setAllStepsSelected(false)
                    }
                    .controlSize(.mini)
                }

                if plan.mentionReport.hasIssues {
                    GlassBanner(
                        tone: .warning,
                        message: String(
                            format: L10n.string(
                                "aistaging.mention_check_format",
                                fallback: "Mention check: %d ambiguous, %d unresolved."
                            ),
                            plan.mentionReport.ambiguousMentions.count,
                            plan.mentionReport.unresolvedMentions.count
                        ),
                        cornerRadius: 8
                    )
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(plan.steps) { step in
                            HStack(alignment: .top, spacing: 8) {
                                Toggle(
                                    isOn: Binding(
                                        get: { step.isSelected },
                                        set: { _ in viewModel.toggleStep(step.id) }
                                    )
                                ) {
                                    EmptyView()
                                }
                                .toggleStyle(.checkbox)
                                .disabled(!step.validation.isValid)

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(step.description)
                                            .font(.caption)
                                        if step.isDestructive {
                                            GlassStatusBadge(
                                                L10n.string("aistaging.badge.destructive", fallback: "DESTRUCTIVE"),
                                                tone: .error,
                                                compact: true
                                            )
                                        }
                                        if !step.validation.isValid {
                                            GlassStatusBadge(
                                                L10n.string("aistaging.badge.invalid", fallback: "INVALID"),
                                                tone: .warning,
                                                compact: true
                                            )
                                        }
                                    }
                                    if let reason = step.validation.failureReason {
                                        Text(reason)
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                    .fill(step.validation.isValid ? Color.primary.opacity(0.05) : ObsidianTheme.destructive(for: colorScheme).opacity(0.08))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                            .strokeBorder(
                                                step.validation.isValid ? Color.primary.opacity(0.10) : ObsidianTheme.destructive(for: colorScheme).opacity(0.28),
                                                lineWidth: 0.75
                                            )
                                    )
                            )
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 160)

                let nonSystemTurns = viewModel.chatSession.messages.filter { $0.role != .system }
                if !nonSystemTurns.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(nonSystemTurns) { msg in
                                let prefix = msg.role == .user
                                    ? L10n.string("aistaging.chat.role_user", fallback: "You")
                                    : L10n.string("aistaging.chat.role_ai", fallback: "AI")
                                GlassStatusBadge(
                                    "\(prefix): \(msg.content.prefix(44))",
                                    tone: msg.role == .user ? .info : .neutral,
                                    compact: true
                                )
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField(
                        L10n.string("aistaging.placeholder.change_request", fallback: "Change request (refine proposed plan)…"),
                        text: $viewModel.changeRequestText
                    )
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        guard !viewModel.isGenerating,
                              !viewModel.isExecuting,
                              !viewModel.changeRequestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            return
                        }
                        if let controller = viewModel.controller {
                            controller.launchRefineTask()
                        } else {
                            Task { await viewModel.submitChangeRequest() }
                        }
                    }

                    Button(L10n.string("aistaging.action.request_changes", fallback: "Request Changes")) {
                        if let controller = viewModel.controller {
                            controller.launchRefineTask()
                        } else {
                            Task { await viewModel.submitChangeRequest() }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(
                        viewModel.isGenerating
                            || viewModel.isExecuting
                            || viewModel.changeRequestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }

                HStack {
                    Button(L10n.string("common.cancel", fallback: "Cancel"), role: .cancel) {
                        viewModel.cancelPlan()
                    }
                    Spacer()
                    Button(
                        String(
                            format: L10n.string("aistaging.action.confirm_apply_format", fallback: "Confirm & Apply (%d)"),
                            plan.selectedValidStepCount
                        )
                    ) {
                        if let controller = viewModel.controller {
                            controller.launchExecuteTask()
                        } else {
                            Task { await viewModel.confirmPlan() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(plan.selectedValidStepCount == 0 || viewModel.isExecuting)
                }
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                    .lineLimit(2)
            } else if let statusMessage = viewModel.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                Text(L10n.string("aistaging.footer.hint", fallback: "Preview all steps before applying. Reversible via Undo."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(L10n.string("aistaging.action.undo_plan", fallback: "Undo Last AI Plan")) {
                if let controller = viewModel.controller {
                    controller.launchUndoTask()
                } else {
                    Task { await viewModel.undoLastExecution() }
                }
            }
            .controlSize(.small)
            .disabled(!viewModel.canUndo || viewModel.isExecuting)
        }
    }

    private func localizedMentionKind(_ kind: AIEntityKind) -> String {
        switch kind {
        case .stage:
            return L10n.string("aistaging.mention.stage", fallback: "STAGE")
        case .app:
            return L10n.string("aistaging.mention.app", fallback: "APP")
        case .window:
            return L10n.string("aistaging.mention.window", fallback: "WINDOW")
        case .display:
            return L10n.string("aistaging.mention.display", fallback: "DISPLAY")
        }
    }
}

private struct AIMentionSuggestionPill: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let suggestion: AIMentionSuggestion
    let kindTitle: String
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        Button(action: onSelect) {
            HStack(spacing: 5) {
                GlassStatusBadge(kindTitle, tone: .info, compact: true)
                Text(suggestion.title)
                    .font(.caption)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(isHovered ? accent.opacity(0.16) : Color.primary.opacity(0.07))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                isHovered ? accent.opacity(0.45) : Color.white.opacity(0.16),
                                lineWidth: 0.75
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(suggestion.title)
        .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: isHovered)
        .onHover { isHovered = $0 }
    }
}

internal final class AIStagingPromptNSTextView: NSTextView {
    override var mouseDownCanMoveWindow: Bool { false }

    var placeholderString: String = "" {
        didSet {
            needsDisplay = true
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholderString.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.placeholderTextColor
        ]
        let inset = textContainerInset
        let linePadding = textContainer?.lineFragmentPadding ?? 5
        let rect = NSRect(
            x: inset.width + linePadding,
            y: inset.height,
            width: max(0, bounds.width - (inset.width + linePadding) * 2),
            height: max(0, bounds.height - inset.height * 2)
        )
        NSString(string: placeholderString).draw(in: rect, withAttributes: attrs)
    }
}

private struct AIStagingPromptComposerView: NSViewRepresentable {
    @Bindable var viewModel: AIStagingViewModel
    let promptText: String
    let pendingCaretUTF16Offset: Int?
    let placeholder: String

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = AIStagingPromptNSTextView()
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.placeholderString = placeholder
        textView.string = viewModel.promptText
        textView.delegate = context.coordinator

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.viewModel = viewModel
        guard let textView = scrollView.documentView as? AIStagingPromptNSTextView else { return }
        if textView.placeholderString != placeholder {
            textView.placeholderString = placeholder
        }
        guard !textView.hasMarkedText() else { return }

        if textView.string != promptText {
            let oldNSString = textView.string as NSString
            let newNSString = promptText as NSString
            let rawCaret: Int
            if let explicitCaret = pendingCaretUTF16Offset ?? viewModel.pendingCaretUTF16Offset {
                rawCaret = explicitCaret
                viewModel.pendingCaretUTF16Offset = nil
            } else {
                rawCaret = Self.resolvedCaretUTF16Offset(oldText: oldNSString, newText: newNSString)
            }
            let newCaret = max(0, min(rawCaret, newNSString.length))
            context.coordinator.isProgrammaticUpdate = true
            textView.string = promptText
            textView.setSelectedRange(NSRange(location: newCaret, length: 0))
            context.coordinator.isProgrammaticUpdate = false
            textView.needsDisplay = true
        } else {
            viewModel.pendingCaretUTF16Offset = nil
        }
    }

    private static func resolvedCaretUTF16Offset(oldText: NSString, newText: NSString) -> Int {
        let oldLen = oldText.length
        let newLen = newText.length
        guard newLen > 0 else { return 0 }
        guard oldLen > 0 else { return newLen }

        let minLen = min(oldLen, newLen)
        var prefix = 0
        while prefix < minLen && oldText.character(at: prefix) == newText.character(at: prefix) {
            prefix += 1
        }
        var suffix = 0
        while suffix < (minLen - prefix)
            && oldText.character(at: oldLen - 1 - suffix) == newText.character(at: newLen - 1 - suffix) {
            suffix += 1
        }
        if suffix > 0 {
            return max(0, min(newLen - suffix, newLen))
        }
        return newLen
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var viewModel: AIStagingViewModel
        var isProgrammaticUpdate: Bool = false

        init(viewModel: AIStagingViewModel) {
            self.viewModel = viewModel
        }

        private func clampedCursorUTF16Offset(in textView: NSTextView) -> Int {
            let utf16Length = (textView.string as NSString).length
            return max(0, min(textView.selectedRange().location, utf16Length))
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate,
                  let textView = notification.object as? NSTextView else {
                return
            }
            if textView.hasMarkedText() {
                textView.needsDisplay = true
                return
            }
            let offset = clampedCursorUTF16Offset(in: textView)
            viewModel.updatePromptText(textView.string, cursorUTF16Offset: offset)
            textView.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isProgrammaticUpdate,
                  let textView = notification.object as? NSTextView else {
                return
            }
            if textView.hasMarkedText() {
                return
            }
            let offset = clampedCursorUTF16Offset(in: textView)
            viewModel.refreshMentions(cursorUTF16Offset: offset)
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            return false
        }
    }
}

/// Offline Prompt Preview drawer showing exact serialized system + user payload and excluded-app redaction audit.
public struct AIStagingPromptPreviewSheetView: View {
    public let preview: AIStagingPromptPreview
    public var language: AppLanguage?
    public let onClose: () -> Void

    public init(
        preview: AIStagingPromptPreview,
        language: AppLanguage? = nil,
        onClose: @escaping () -> Void
    ) {
        self.preview = preview
        self.language = language
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(
                    L10n.string(
                        "aistaging.prompt_preview.title",
                        language: language,
                        fallback: "Serialized AI Staging Prompt Preview"
                    ),
                    systemImage: "doc.text.magnifyingglass"
                )
                .font(.headline)

                Spacer()

                GlassStatusBadge(
                    String(
                        format: L10n.string(
                            "aistaging.prompt_preview.chars_format",
                            language: language,
                            fallback: "%d chars"
                        ),
                        preview.estimatedCharacterCount
                    ),
                    tone: .info,
                    compact: true
                )
            }

            if !preview.redactedWindows.isEmpty {
                GlassBanner(
                    tone: .info,
                    message: String(
                        format: L10n.string(
                            "aistaging.prompt_preview.redacted_count_format",
                            language: language,
                            fallback: "Privacy audit: %d window title(s) redacted before prompt serialization."
                        ),
                        preview.redactedWindows.count
                    ),
                    cornerRadius: 8
                )
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !preview.redactedWindows.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(
                                L10n.string(
                                    "aistaging.prompt_preview.redacted_section",
                                    language: language,
                                    fallback: "Redacted Excluded / Privacy Windows"
                                )
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                            ForEach(preview.redactedWindows) { entry in
                                HStack(spacing: 6) {
                                    Text(entry.appName)
                                        .font(.caption.weight(.medium))
                                    Text(entry.bundleIdentifier)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    GlassStatusBadge(entry.reason.rawValue, tone: .warning, compact: true)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }

                    Text(
                        L10n.string(
                            "aistaging.prompt_preview.payload_section",
                            language: language,
                            fallback: "Outbound Request Payload"
                        )
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                    Text(verbatim: preview.fullSerializedPayload)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            HStack {
                Spacer()
                Button(L10n.string("common.close", language: language, fallback: "Close")) {
                    onClose()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 440)
    }
}
