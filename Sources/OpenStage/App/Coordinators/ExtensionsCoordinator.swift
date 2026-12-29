import AppKit
import Combine
import Foundation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import UniformTypeIdentifiers

/// App-layer coordinator owning Ritual Packs, the real-time AF_UNIX event bus (`events.sock`),
/// native overlay surface controllers (Card, Rim Glow, Pacer Ring), and AI pack generation wiring.
@MainActor
public final class ExtensionsCoordinator {
    public let store: RitualPackStore
    public let engine: RitualPackEngine
    public let eventBus: OpenStageEventBus
    public let cardController: SurfaceCardOverlayController
    public let rimController: SurfaceRimGlowOverlayController
    public let pacerController: PacerRingOverlayController

    private let orderPanelsOnScreen: Bool
    private var eventSocketAllowedByRuntime: Bool = false
    private var evalTimerTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var lastMeetingActive: Bool = false
    private var lastRhythmPhase: CurfewPhase = .idle
    private var lastRhythmBlockName: String?
    private var isStarted: Bool = false
    private weak var container: AppContainer?

    public init(
        paths: AppSupportPaths,
        durableFile: DurableFile = DurableFile(),
        eventsSocketURL: URL? = nil,
        orderPanelsOnScreen: Bool,
        forceVisualEffectFallback: Bool
    ) {
        let store = RitualPackStore(paths: paths, durableFile: durableFile)
        self.store = store
        self.engine = RitualPackEngine(store: store)
        self.eventBus = OpenStageEventBus(socketURL: eventsSocketURL ?? paths.eventsSocketURL)
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.cardController = SurfaceCardOverlayController(
            orderPanelsOnScreen: orderPanelsOnScreen,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        self.rimController = SurfaceRimGlowOverlayController(
            orderPanelsOnScreen: orderPanelsOnScreen
        )
        self.pacerController = PacerRingOverlayController(
            orderPanelsOnScreen: orderPanelsOnScreen,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
    }

    public func wire(to container: AppContainer) {
        self.container = container

        // Overlay callbacks (scoped per surface so expiry/completion never wipes unrelated overlays)
        cardController.onComplete = { [weak self] in
            self?.engine.completeActivePack(surface: .card, source: "card")
        }
        cardController.onStartPacer = { [weak self] in
            self?.engine.startPacerFromActiveCard()
        }
        cardController.onSnooze = { [weak self] mins in
            self?.engine.snoozeActivePack(surface: .card, minutes: mins)
        }
        cardController.onDismiss = { [weak self] in
            self?.engine.dismissCard(source: "card")
        }

        rimController.onExpired = { [weak self] in
            self?.engine.dismissRim(source: "rim_expired")
        }

        pacerController.onComplete = { [weak self] in
            self?.engine.completeActivePack(surface: .pacer, source: "pacer")
        }
        pacerController.onSnooze = { [weak self] mins in
            self?.engine.snoozeActivePack(surface: .pacer, minutes: mins)
        }
        pacerController.onDismiss = { [weak self] in
            self?.engine.dismissPacer(source: "pacer")
        }

        // Engine callbacks
        engine.onPresentationChanged = { [weak self] in
            self?.syncPresentation()
        }
        engine.onEvent = { [weak self] type, summary, payload in
            self?.eventBus.publish(type: type, summary: summary, payload: payload)
            self?.container?.settingsViewModel.syncRitualPacksState()
        }
        engine.onActionHookTriggered = { [weak self] hook in
            self?.executeActionHook(hook)
        }

        // Settings ViewModel wiring
        let vm = container.settingsViewModel
        vm.ritualPackEngine = engine
        vm.eventBus = eventBus
        vm.cliSocketPathDisplay = container.cliSocketServer.socketURL.path
        vm.eventsSocketPathDisplay = eventBus.socketURL.path

        vm.onTriggerRitualPack = { [weak self] query in
            guard let self else { return }
            do {
                _ = try self.engine.triggerPack(matching: query, context: self.currentContext(), source: "settings")
                self.container?.settingsViewModel.errorMessage = nil
                self.container?.settingsViewModel.syncRitualPacksState()
            } catch {
                self.container?.settingsViewModel.errorMessage = error.localizedDescription
            }
        }

        vm.onImportRitualPackURL = { [weak self] url in
            guard let self else { return }
            do {
                let data = try Data(contentsOf: url)
                let imported = try self.engine.importPacksJSON(data)
                let lang = self.container?.preferencesStore.languageOverride
                self.container?.settingsViewModel.errorMessage = nil
                self.container?.settingsViewModel.statusMessage = String(
                    format: L10n.string("extensions.status.imported_fmt", language: lang),
                    imported.count
                )
                self.container?.settingsViewModel.syncRitualPacksState()
            } catch {
                self.container?.settingsViewModel.errorMessage = error.localizedDescription
            }
        }

        vm.onExportRitualPack = { [weak self] packID in
            guard let self else { return }
            self.exportInteractive(packID: packID)
        }

        vm.onGenerateRitualPackWithAI = { [weak self] prompt in
            guard let self, let container = self.container else { return }
            let settingsVM = container.settingsViewModel
            settingsVM.isGeneratingAIPack = true
            settingsVM.aiPackGeneratorError = nil
            let useChinese = (container.preferencesStore.languageOverride == .simplifiedChinese)
            let result = await RitualPackAIGenerator.generate(
                prompt: prompt,
                transport: container.byoAITransport,
                promptLibrary: container.aiPromptLibrary,
                useChinese: useChinese
            )
            settingsVM.aiGeneratedPackDraft = result.pack
            settingsVM.aiPackGeneratorUsedAI = result.usedAI
            settingsVM.isGeneratingAIPack = false
        }

        vm.onTestExternalSurface = { [weak self] kind in
            guard let self else { return }
            self.triggerSurfacePreview(kind: kind)
        }

        vm.onDismissExternalSurfaces = { [weak self] in
            self?.engine.dismissActiveSurface(source: "settings")
        }

        vm.onControlPlanePolicyChanged = { [weak self] controlEnabled, surfacesEnabled in
            self?.engine.setControlPlanePolicies(
                controlPlaneEnabled: controlEnabled,
                externalUISurfacesEnabled: surfacesEnabled
            )
            self?.reconcileEventSocket()
            self?.container?.settingsViewModel.syncRitualPacksState()
        }

        vm.onClearControlEvents = { [weak self] in
            self?.eventBus.clearRecentEvents()
        }

        // MenuBar wiring
        container.menuBarManager.onOpenExtensionsSettings = { [weak container] in
            _ = container?.settingsWindowController.show(panel: .extensions)
        }
        container.menuBarManager.onDismissActiveSurface = { [weak self] in
            self?.engine.dismissActiveSurface(source: "menubar")
        }
    }

    public func start(enableEventSocket: Bool) {
        engine.load()
        isStarted = true
        eventSocketAllowedByRuntime = enableEventSocket
        reconcileEventSocket()

        subscribeSystemEvents()
        startEvaluationTimer()
        syncPresentation()
        container?.settingsViewModel.syncRitualPacksState()
    }

    public func reconcileEventSocket() {
        if eventSocketAllowedByRuntime && engine.controlPlaneEnabled {
            if !eventBus.isListening {
                do {
                    try eventBus.startListening()
                } catch {
                    OpenStageLog.app.warning("Failed to start events Unix socket server: \(error.localizedDescription)")
                }
            }
        } else if eventBus.isListening {
            eventBus.stopListening()
        }
    }

    public func reconcileAfterLibraryChange() {
        reconcileEventSocket()
        syncPresentation()
    }

    public func currentContext(now: Date = Date()) -> RitualEvaluationContext {
        guard let container else {
            return RitualEvaluationContext(now: now)
        }
        let idle = container.smartContextTriggerCoordinator.idleTimeProvider.secondsSinceLastUserActivity()
        return RitualEvaluationContext(
            now: now,
            activeStageID: container.stageManager.activeStageID?.rawValue,
            isMeetingActive: container.smartContextTriggerCoordinator.isMeetingShieldActive,
            isFormalSleepCurfewActive: OpenStageCurfewInterlock.isFormalSleepCurfewActive(in: container),
            isSystemLockedOrAsleep: container.dailyRhythmManager.isSystemScreenLocked,
            idleSeconds: idle
        )
    }

    public func notifyDailyRhythmChanged() {
        guard let container else { return }
        let phase = container.dailyRhythmManager.currentPhase
        let blockName = container.dailyRhythmManager.activeBlock?.name
        let isFormalCurfew = OpenStageCurfewInterlock.isFormalSleepCurfewActive(in: container)
        engine.enforceCurfewIfNeeded(isFormalSleepCurfewActive: isFormalCurfew)

        if phase != lastRhythmPhase || blockName != lastRhythmBlockName {
            lastRhythmPhase = phase
            lastRhythmBlockName = blockName
            var payload: [String: String] = ["phase": phase.rawValue, "curfew": isFormalCurfew ? "true" : "false"]
            if let blockName {
                payload["block"] = blockName
            }
            eventBus.publish(
                type: "rhythm.phase_changed",
                summary: blockName.map { "\($0) · \(phase.rawValue)" } ?? phase.rawValue,
                payload: payload
            )
            container.settingsViewModel.syncRitualPacksState()
        }
    }

    public func notifyMeetingShieldChanged(isActive: Bool, bundleID: String?) {
        let wasActive = lastMeetingActive
        lastMeetingActive = isActive
        guard wasActive != isActive else { return }
        var payload: [String: String] = ["active": isActive ? "true" : "false"]
        if let bundleID {
            payload["bundleID"] = bundleID
        }
        eventBus.publish(
            type: "meeting.changed",
            summary: isActive ? "Meeting started" : "Meeting ended",
            payload: payload
        )
        if !isActive {
            engine.handleMeetingEnded(context: currentContext())
        }
        container?.settingsViewModel.syncRitualPacksState()
    }

    public func performSafeRecovery() {
        engine.performSafeRecovery()
        cardController.dismiss()
        rimController.hide()
        pacerController.dismiss()
        container?.menuBarManager.externalStatusPillText = nil
        container?.menuBarManager.hasActiveExternalOrPackSurface = false
    }

    public func shutdown() {
        isStarted = false
        evalTimerTask?.cancel()
        evalTimerTask = nil
        cancellables.removeAll()
        cardController.dismiss()
        rimController.hide()
        pacerController.dismiss()
        eventBus.stopListening()
        container?.menuBarManager.externalStatusPillText = nil
        container?.menuBarManager.hasActiveExternalOrPackSurface = false
    }

    // MARK: - Private

    private func subscribeSystemEvents() {
        cancellables.removeAll()
        guard let container else { return }

        container.stageManager.switchPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self, weak container] summary in
                guard let self, let container else { return }
                let activeID = summary.toStageID
                let name = container.stageManager.stage(for: activeID)?.name ?? ""
                self.eventBus.publish(
                    type: "stage.switched",
                    summary: name.isEmpty ? "Stage switched" : "Switched to \(name)",
                    payload: [
                        "stageID": activeID.rawValue.uuidString,
                        "stageName": name
                    ]
                )
                self.engine.handleStageSwitched(to: activeID.rawValue, context: self.currentContext())
                container.settingsViewModel.syncRitualPacksState()
            }
            .store(in: &cancellables)

        container.stageManager.eventsPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] event in
                guard let self else { return }
                switch event {
                case let .stagesUpdated(stages):
                    self.eventBus.publish(
                        type: "stage.list_changed",
                        summary: "Stages updated (\(stages.count))",
                        payload: ["count": "\(stages.count)"]
                    )
                default:
                    break
                }
            }
            .store(in: &cancellables)

        container.monitorManager.topologyPublisher
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                guard let self else { return }
                self.eventBus.publish(
                    type: "display.topology_changed",
                    summary: "Connected displays: \(change.monitors.count)",
                    payload: ["count": "\(change.monitors.count)"]
                )
            }
            .store(in: &cancellables)
    }

    private func startEvaluationTimer() {
        evalTimerTask?.cancel()
        guard orderPanelsOnScreen else { return }
        evalTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self, !Task.isCancelled, self.isStarted else { return }
                self.engine.evaluateTick(context: self.currentContext())
            }
        }
    }

    private func syncPresentation() {
        guard let container else { return }
        let language = container.preferencesStore.languageOverride
        let displayFrames = container.monitorManager.connectedMonitors().map(\.frame)

        cardController.present(payload: engine.activeCard, language: language)
        rimController.present(payload: engine.activeRim, language: language, displayFrames: displayFrames)
        pacerController.present(
            payload: engine.activePacer,
            language: language,
            audioGuide: container.dailyRhythmManager.audioGuide
        )

        container.menuBarManager.externalStatusPillText = engine.externalStatusPill?.text
        container.menuBarManager.hasActiveExternalOrPackSurface = engine.hasAnyActiveSurface
        container.settingsViewModel.syncRitualPacksState()
    }

    private func executeActionHook(_ hook: RitualActionHookRecord) {
        guard let container else { return }
        switch hook.kind {
        case .none:
            break
        case .switchStage:
            guard let stageUUID = hook.stageID else { return }
            let stageID = StageID(stageUUID)
            if OpenStageCurfewInterlock.stageSwitchBlockReason(targetStageID: stageID, in: container) != nil {
                return
            }
            Task { @MainActor [weak container] in
                _ = try? await container?.stageManager.switchToStage(stageID, reason: .userAction)
            }
        case .runShortcut:
            guard let name = hook.shortcutName, !name.isEmpty else { return }
            Task { @MainActor [weak container] in
                _ = await container?.dailyRhythmManager.shortcutRunner.runShortcut(named: name, timeout: .seconds(20))
            }
        case .runUserAction:
            guard let actionID = hook.userActionID else { return }
            Task { @MainActor [weak container] in
                _ = try? await container?.userActionRunner.run(id: actionID)
            }
        }
    }

    private func triggerSurfacePreview(kind: String) {
        guard let container else { return }
        let useZH = (container.preferencesStore.languageOverride == .simplifiedChinese)
        let ctx = currentContext()
        do {
            switch kind {
            case "card":
                try engine.presentExternalCard(
                    title: useZH ? "外部通知预览" : "External Card Preview",
                    body: useZH ? "来自本地控制面的非抢焦点悬浮卡。" : "Non-activating card from the local control plane.",
                    symbolName: "bell.badge.fill",
                    durationSeconds: 10,
                    source: "preview",
                    context: ctx
                )
            case "rim":
                try engine.presentExternalRim(
                    text: useZH ? "边缘光环预览" : "Rim Glow Preview",
                    tone: .calm,
                    durationSeconds: 6,
                    source: "preview",
                    context: ctx
                )
            case "pacer":
                try engine.presentExternalPacer(
                    title: useZH ? "节拍环预览" : "Pacer Preview",
                    phases: [
                        PacerPhaseStepRecord(label: useZH ? "收缩" : "Contract", kind: .contract, durationSeconds: 3),
                        PacerPhaseStepRecord(label: useZH ? "放松" : "Relax", kind: .relax, durationSeconds: 3)
                    ],
                    cycles: 2,
                    enableAudioCue: false,
                    placement: .followCursor,
                    source: "preview",
                    context: ctx
                )
            default:
                break
            }
            container.settingsViewModel.errorMessage = nil
        } catch {
            container.settingsViewModel.errorMessage = error.localizedDescription
        }
    }

    private func exportInteractive(packID: UUID?) {
        do {
            let data = try engine.exportPacksJSON(packID: packID)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            let slug = packID.flatMap { id in engine.packs.first(where: { $0.id == id })?.slug } ?? "openstage-packs"
            panel.nameFieldStringValue = "\(slug).openstagepack.json"
            if panel.runModal() == .OK, let url = panel.url {
                try data.write(to: url, options: .atomic)
                let lang = container?.preferencesStore.languageOverride
                container?.settingsViewModel.statusMessage = String(
                    format: L10n.string("extensions.status.exported_fmt", language: lang),
                    url.lastPathComponent
                )
            }
        } catch {
            container?.settingsViewModel.errorMessage = error.localizedDescription
        }
    }
}
