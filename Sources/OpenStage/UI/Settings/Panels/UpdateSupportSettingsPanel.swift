import AppKit
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI
import UniformTypeIdentifiers

/// Clean-room Update & Support panel: local version/build info, runtime diagnostics,
/// diagnostic export, SettingsBackup export/import/reset, and update check toggle.
public struct UpdateSupportSettingsPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SettingsViewModel
    @State private var showFactoryResetConfirmation: Bool = false

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    private var language: AppLanguage {
        viewModel.preferencesStore.languageOverride
    }

    public var body: some View {
        let _ = viewModel.storeRevision
        let diag = viewModel.diagnosticsSnapshot
        let updateSnapshot = viewModel.updateStatusSnapshot
        let shortCommitSHA = updateSnapshot.embeddedCommitSHA ?? BuildVersionStamp.current().shortCommitSHA
        let isCheckingUpdates: Bool = {
            if case .checking = updateSnapshot.state { return true }
            return false
        }()

        Form {
            Section(L10n.string("settings.update_support.version_section", language: language)) {
                LabeledContent(L10n.string("settings.update_support.version_label", language: language)) {
                    if let shortCommitSHA {
                        Text("OpenStage \(SettingsBackupCoordinator.currentAppVersion()) (\(diag.buildNumber) · \(shortCommitSHA))")
                            .monospacedDigit()
                    } else {
                        Text("OpenStage \(SettingsBackupCoordinator.currentAppVersion()) (\(diag.buildNumber))")
                            .monospacedDigit()
                    }
                }
                LabeledContent(L10n.string("settings.update_support.macos_label", language: language)) {
                    Text(diag.macOSVersion)
                        .font(.caption)
                }
                Toggle(
                    L10n.string("settings.update_support.auto_check_updates", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.autoCheckUpdates },
                        set: { viewModel.setAutoCheckUpdates($0) }
                    )
                )
                LabeledContent(L10n.string("settings.update_support.channel_label", language: language)) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { viewModel.preferencesStore.updateChannel },
                            set: { viewModel.setUpdateChannel($0) }
                        )
                    ) {
                        Text(L10n.string("settings.update_support.channel.stable_only", language: language))
                            .tag(UpdateChannel.stableOnly)
                        Text(L10n.string("settings.update_support.channel.stable_and_rolling", language: language))
                            .tag(UpdateChannel.stableAndRollingLatest)
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Button(L10n.string("settings.update_support.check_now", language: language)) {
                            Task { @MainActor in
                                await viewModel.checkForUpdatesNow()
                            }
                        }
                        .disabled(isCheckingUpdates)
                        .accessibilityLabel(L10n.string("settings.update_support.check_now", language: language))

                        updateStatusSummaryView(snapshot: updateSnapshot)
                    }

                    if let skippedID = updateSnapshot.skippedUpdateIdentifier ?? viewModel.preferencesStore.skippedUpdateIdentifier {
                        HStack(spacing: 8) {
                            Text(
                                String(
                                    format: L10n.string("settings.update_support.skipped_fmt", language: language),
                                    skippedID
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                            .lineLimit(1)
                            .truncationMode(.middle)

                            Spacer(minLength: 4)

                            Button(L10n.string("settings.update_support.clear_skipped", language: language)) {
                                viewModel.clearSkippedUpdate()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel(L10n.string("settings.update_support.clear_skipped", language: language))
                        }
                    }
                }
                Button(L10n.string("settings.update_support.release_notes", language: language)) {
                    viewModel.callbacks.onReleaseNotesRequested?()
                }
                if let repoURL = URL(string: "https://github.com/sbraveyoung/openstage") {
                    LabeledContent(L10n.string("settings.update_support.repository_label", language: language, fallback: "Open Source Repository")) {
                        Link(destination: repoURL) {
                            Text(verbatim: "github.com/sbraveyoung/openstage")
                        }
                    }
                }
            }

            Section(L10n.string("settings.update_support.diagnostics_section", language: language)) {
                LabeledContent(L10n.string("settings.update_support.skylight_label", language: language)) {
                    GlassStatusBadge(
                        L10n.string(
                            diag.skyLightAvailable
                                ? "settings.update_support.available"
                                : "settings.update_support.fallback",
                            language: language
                        ),
                        tone: diag.skyLightAvailable ? .success : .warning,
                        compact: true
                    )
                }
                LabeledContent(L10n.string("settings.update_support.stash_method_label", language: language)) {
                    Text(localizedStashMethod(diag.stashMethod))
                }
                if let reason = diag.degradationReason {
                    LabeledContent(L10n.string("settings.update_support.degradation_reason", language: language)) {
                        Text(localizedDegradationReason(reason)).foregroundStyle(ObsidianTheme.warning(for: colorScheme))
                    }
                }
                LabeledContent(L10n.string("settings.update_support.tcc_accessibility", language: language)) {
                    Text("\(localizedTCCStatus(diag.accessibilityStatus)) (\(localizedRecoveryDescription(diag.accessibilityRecoveryDescription)))")
                }
                LabeledContent(L10n.string("settings.update_support.tcc_screen_recording", language: language)) {
                    Text(localizedTCCStatus(diag.screenRecordingStatus))
                }
                LabeledContent(L10n.string("settings.update_support.tcc_automation", language: language)) {
                    Text(localizedTCCStatus(diag.automationStatus))
                }
                LabeledContent(L10n.string("settings.update_support.event_tap_label", language: language)) {
                    GlassStatusBadge(
                        L10n.string(
                            diag.isEventTapRunning
                                ? "settings.update_support.running"
                                : "settings.update_support.stopped",
                            language: language
                        ),
                        tone: diag.isEventTapRunning ? .success : .neutral,
                        compact: true
                    )
                }

                HStack(spacing: 12) {
                    Button(L10n.string("common.refresh", language: language)) {
                        viewModel.refreshDiagnostics()
                    }
                    Button(L10n.string("settings.update_support.export_diagnostics", language: language)) {
                        presentDiagnosticsSavePanel()
                    }
                }
            }

            Section(L10n.string("settings.update_support.backup_reset_section", language: language)) {
                HStack(spacing: 12) {
                    Button(L10n.string("settings.general.export_backup", language: language)) {
                        let panel = NSSavePanel()
                        panel.allowedContentTypes = [.json]
                        panel.nameFieldStringValue = "OpenStage-Backup.json"
                        if panel.runModal() == .OK, let url = panel.url {
                            _ = viewModel.exportBackup(to: url)
                        }
                    }
                    Button(L10n.string("settings.general.import_backup", language: language)) {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.json]
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            _ = viewModel.importBackup(from: url)
                        }
                    }
                    Button(L10n.string("settings.update_support.reset_all", language: language), role: .destructive) {
                        showFactoryResetConfirmation = true
                    }
                    .confirmationDialog(
                        L10n.string("settings.reset.confirm_title", language: language),
                        isPresented: $showFactoryResetConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button(
                            L10n.string("settings.reset.confirm_action", language: language),
                            role: .destructive
                        ) {
                            viewModel.resetAllSettings()
                        }
                        Button(L10n.string("common.cancel", language: language), role: .cancel) {}
                    } message: {
                        Text(L10n.string("settings.reset.confirm_message", language: language))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .scrollIndicators(.automatic)
        .formStyle(.grouped)
        .onAppear {
            viewModel.refreshDiagnostics()
        }
    }

    private func presentDiagnosticsSavePanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "OpenStage-Diagnostics.json"
        if panel.runModal() == .OK, let url = panel.url {
            _ = viewModel.exportDiagnosticsReport(to: url)
        }
    }

    @ViewBuilder
    private func updateStatusSummaryView(snapshot: UpdateCheckStatusSnapshot) -> some View {
        switch snapshot.state {
        case .checking:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("settings.update_support.checking", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .lineLimit(1)
            }

        case let .updateAvailable(candidate, _):
            let isSuppressedBySkip = (candidate.id == (snapshot.skippedUpdateIdentifier ?? viewModel.preferencesStore.skippedUpdateIdentifier))
                && !snapshot.isManualCheckResult
            if isSuppressedBySkip {
                Text(L10n.string("updates.alert.up_to_date_title", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .lineLimit(1)
            } else {
                HStack(spacing: 8) {
                    Text(
                        String(
                            format: L10n.string("settings.update_support.status.available", language: language),
                            candidate.displayTitle
                        )
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)

                    Button(L10n.string("settings.update_support.view_update", language: language)) {
                        viewModel.openAvailableUpdate(candidate)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityLabel(L10n.string("settings.update_support.view_update", language: language))
                }
            }

        case let .upToDate(checkedAt):
            Text(
                String(
                    format: L10n.string("settings.update_support.status.up_to_date_checked_at", language: language),
                    formattedCheckTime(checkedAt)
                )
            )
            .font(.caption)
            .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)

        case let .failed(kind, _, _):
            HStack(spacing: 8) {
                Text(localizedUpdateErrorMessage(for: kind))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Button(L10n.string("settings.update_support.retry_check", language: language)) {
                    Task { @MainActor in
                        await viewModel.checkForUpdatesNow()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(L10n.string("settings.update_support.retry_check", language: language))
            }

        case .idle:
            if let lastChecked = snapshot.lastCheckedAt ?? viewModel.preferencesStore.lastUpdateCheckDate {
                Text(
                    String(
                        format: L10n.string("settings.update_support.status.up_to_date_checked_at", language: language),
                        formattedCheckTime(lastChecked)
                    )
                )
                .font(.caption)
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                .lineLimit(1)
            } else {
                Text(L10n.string("settings.update_support.status.last_checked_never", language: language))
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .lineLimit(1)
            }
        }
    }

    private func localizedUpdateErrorMessage(for kind: UpdateCheckErrorKind) -> String {
        switch kind {
        case .offline:
            return L10n.string("settings.update_support.status.error_offline", language: language)
        case .rateLimited:
            return L10n.string("settings.update_support.status.error_rate_limited", language: language)
        case .httpError, .invalidPayload:
            return L10n.string("settings.update_support.status.error_generic", language: language)
        }
    }

    private func formattedCheckTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        if let code = language.lprojDirectoryName {
            formatter.locale = Locale(identifier: code)
        }
        return formatter.string(from: date)
    }

    private func localizedStashMethod(_ rawValue: String) -> String {
        switch StashMethod(rawValue: rawValue) {
        case .privateSpace:
            return L10n.string("menubar.stash_method.private_space", language: language, fallback: "Private Space")
        case .alphaOffscreenHide:
            return L10n.string("menubar.stash_method.alpha_offscreen", language: language, fallback: "Alpha Off-screen")
        case .miniaturizeHide:
            return L10n.string("menubar.stash_method.miniaturize", language: language, fallback: "Minimize / Hide")
        case nil:
            return rawValue
        }
    }

    private func localizedTCCStatus(_ rawValue: String) -> String {
        switch TCCPermissionStatus(rawValue: rawValue) {
        case .granted:
            return L10n.string("tcc.status.granted", language: language, fallback: "Granted")
        case .denied:
            return L10n.string("tcc.status.denied", language: language, fallback: "Denied")
        case .notDetermined:
            return L10n.string("tcc.status.not_determined", language: language, fallback: "Not Granted")
        case .targetNotRunning:
            return L10n.string("tcc.status.target_not_running", language: language, fallback: "Target App Not Running")
        case nil:
            return rawValue
        }
    }

    private func localizedRecoveryDescription(_ rawValue: String) -> String {
        switch rawValue {
        case "awaitingInitialGrant":
            return L10n.string("settings.update_support.recovery.awaiting_initial_grant", language: language, fallback: "Awaiting Initial Grant")
        case "healthy":
            return L10n.string("settings.update_support.recovery.healthy", language: language, fallback: "Healthy")
        case "lostAwaitingRecovery":
            return L10n.string("settings.update_support.recovery.lost_awaiting", language: language, fallback: "Awaiting Recovery")
        case "recovered":
            return L10n.string("settings.update_support.recovery.recovered", language: language, fallback: "Recovered")
        default:
            return rawValue
        }
    }

    private func localizedDegradationReason(_ rawValue: String) -> String {
        switch StashDegradationReason(rawValue: rawValue) {
        case .skyLightUnavailable:
            return L10n.string("settings.update_support.degradation.skylight_unavailable", language: language, fallback: "SkyLight Framework Unavailable")
        case .connectionUnavailable:
            return L10n.string("settings.update_support.degradation.connection_unavailable", language: language, fallback: "SkyLight Connection Unavailable")
        case .privateSpaceCreateFailed:
            return L10n.string("settings.update_support.degradation.private_space_create_failed", language: language, fallback: "Private Space Creation Failed")
        case .spaceMoveFailed:
            return L10n.string("settings.update_support.degradation.space_move_failed", language: language, fallback: "Window Space Move Failed")
        case .alphaSetFailed:
            return L10n.string("settings.update_support.degradation.alpha_set_failed", language: language, fallback: "Window Alpha Hide Failed")
        case .parkOffscreenUnavailable:
            return L10n.string("settings.update_support.degradation.park_offscreen_unavailable", language: language, fallback: "Off-screen Parking Unavailable")
        case nil:
            return rawValue
        }
    }
}
