import AppKit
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
        let diag = viewModel.diagnosticsSnapshot

        Form {
            Section(L10n.string("settings.update_support.version_section", language: language)) {
                LabeledContent(L10n.string("settings.update_support.version_label", language: language)) {
                    Text("OpenStage \(SettingsBackupCoordinator.currentAppVersion()) (\(diag.buildNumber))")
                }
                LabeledContent(L10n.string("settings.update_support.macos_label", language: language)) {
                    Text(diag.macOSVersion)
                        .font(.caption)
                }
                Toggle(
                    L10n.string("settings.update_support.auto_check_updates", language: language),
                    isOn: Binding(
                        get: { viewModel.preferencesStore.autoCheckUpdates },
                        set: { viewModel.preferencesStore.autoCheckUpdates = $0 }
                    )
                )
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
