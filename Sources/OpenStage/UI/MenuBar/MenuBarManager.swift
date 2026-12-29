import AppKit
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import Combine
import Foundation
import Observation
import os

// MARK: - Status Item Abstraction

/// Configurable MenuBar indicator style (P1-5).
public enum MenuBarIndicatorStyle: String, Codable, Sendable, CaseIterable, Hashable {
    case iconAndName
    case squares
    case stepper
    case compactChip
}

/// Modular MenuBar status item components (Feature #27).
public enum MenuBarModuleKind: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case logo
    case stageIndex
    case windowCount
    case stageName
    case windowModes

    public var id: String { rawValue }
}

/// Display format for `.stageIndex` in the MenuBar status item (Feature #27).
public enum MenuBarStageIndexStyle: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case currentOfTotal
    case stepper
    case indexOnly

    public var id: String { rawValue }
}

/// Ordered, toggleable modular MenuBar display configuration (Feature #27).
public struct MenuBarDisplayConfiguration: Codable, Sendable, Equatable {
    public var orderedModules: [MenuBarModuleKind]
    public var enabledModules: Set<MenuBarModuleKind>
    public var stageIndexStyle: MenuBarStageIndexStyle

    public static let `default` = MenuBarDisplayConfiguration()

    private enum CodingKeys: String, CodingKey {
        case orderedModules
        case enabledModules
        case stageIndexStyle
    }

    public init(
        orderedModules: [MenuBarModuleKind] = MenuBarModuleKind.allCases,
        enabledModules: Set<MenuBarModuleKind> = [.logo, .stageIndex],
        stageIndexStyle: MenuBarStageIndexStyle = .currentOfTotal
    ) {
        let normalizedOrder = Self.normalizedOrder(orderedModules)
        self.orderedModules = normalizedOrder
        let fallbackModule = normalizedOrder.first ?? .logo
        let validEnabled = enabledModules.isEmpty ? Set([fallbackModule]) : enabledModules
        self.enabledModules = validEnabled
        self.stageIndexStyle = stageIndexStyle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawOrder = try container.decodeIfPresent([String].self, forKey: .orderedModules) ?? []
        let decodedOrder = rawOrder.compactMap(MenuBarModuleKind.init(rawValue:))
        let normalizedOrder = Self.normalizedOrder(decodedOrder)

        let rawEnabled = try container.decodeIfPresent([String].self, forKey: .enabledModules) ?? []
        let decodedEnabled = Set(rawEnabled.compactMap(MenuBarModuleKind.init(rawValue:)))
        let fallbackModule = normalizedOrder.first ?? .logo

        self.orderedModules = normalizedOrder
        self.enabledModules = decodedEnabled.isEmpty ? Set([fallbackModule]) : decodedEnabled
        let rawStyle = try container.decodeIfPresent(String.self, forKey: .stageIndexStyle)
        self.stageIndexStyle = rawStyle.flatMap(MenuBarStageIndexStyle.init(rawValue:)) ?? .currentOfTotal
    }

    public mutating func setModuleEnabled(_ module: MenuBarModuleKind, enabled: Bool) -> Bool {
        if enabled {
            enabledModules.insert(module)
            return true
        }
        guard enabledModules.count > 1 || !enabledModules.contains(module) else {
            return false
        }
        enabledModules.remove(module)
        return true
    }

    public mutating func moveModules(fromOffsets source: IndexSet, toOffset destination: Int) {
        var copy = orderedModules
        let moving = source.sorted().map { copy[$0] }
        for index in source.sorted(by: >) {
            copy.remove(at: index)
        }
        let adjustedDest = max(0, min(copy.count, destination - source.filter { $0 < destination }.count))
        copy.insert(contentsOf: moving, at: adjustedDest)
        orderedModules = Self.normalizedOrder(copy)
    }

    public mutating func moveModule(_ source: MenuBarModuleKind, beforeOrAt target: MenuBarModuleKind) {
        guard source != target,
              let fromIdx = orderedModules.firstIndex(of: source),
              let toIdx = orderedModules.firstIndex(of: target) else {
            return
        }
        var copy = orderedModules
        let item = copy.remove(at: fromIdx)
        let insertIdx = fromIdx < toIdx ? toIdx : toIdx
        copy.insert(item, at: min(insertIdx, copy.count))
        orderedModules = Self.normalizedOrder(copy)
    }

    private static func normalizedOrder(_ raw: [MenuBarModuleKind]) -> [MenuBarModuleKind] {
        var seen = Set<MenuBarModuleKind>()
        var result: [MenuBarModuleKind] = []
        for item in raw where seen.insert(item).inserted {
            result.append(item)
        }
        for fallback in MenuBarModuleKind.allCases where seen.insert(fallback).inserted {
            result.append(fallback)
        }
        return result
    }
}

@MainActor
public protocol StatusItemProviding: AnyObject {
    var buttonTitle: String { get set }
    var buttonImage: NSImage? { get set }
    var toolTip: String? { get set }
    var menu: NSMenu? { get set }
    var isVisible: Bool { get set }
    func removeFromStatusBar()
}

public extension StatusItemProviding {
    func setLogoPlacement(trailing: Bool) {
        _ = trailing
    }
}

private struct StatusItemTeardownBox: @unchecked Sendable {
    let statusBar: NSStatusBar
    let item: NSStatusItem
}

@MainActor
public final class SystemStatusItemAdapter: StatusItemProviding {
    private let statusBar: NSStatusBar
    private var statusItem: NSStatusItem?
    private let teardownLock = OSAllocatedUnfairLock<StatusItemTeardownBox?>(initialState: nil)

    public init(statusBar: NSStatusBar = .system, length: CGFloat = NSStatusItem.variableLength) {
        self.statusBar = statusBar
        let created = statusBar.statusItem(withLength: length)
        self.statusItem = created
        let box = StatusItemTeardownBox(statusBar: statusBar, item: created)
        self.teardownLock.withLock { $0 = box }
    }

    deinit {
        if let box = teardownLock.withLock({ state -> StatusItemTeardownBox? in
            let prev = state
            state = nil
            return prev
        }) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    box.item.menu = nil
                    box.statusBar.removeStatusItem(box.item)
                }
            } else {
                Task { @MainActor in
                    box.item.menu = nil
                    box.statusBar.removeStatusItem(box.item)
                }
            }
        }
    }

    public var buttonTitle: String {
        get { statusItem?.button?.title ?? "" }
        set { statusItem?.button?.title = newValue }
    }

    public var buttonImage: NSImage? {
        get { statusItem?.button?.image }
        set { statusItem?.button?.image = newValue }
    }

    public var toolTip: String? {
        get { statusItem?.button?.toolTip }
        set { statusItem?.button?.toolTip = newValue }
    }

    public var menu: NSMenu? {
        get { statusItem?.menu }
        set { statusItem?.menu = newValue }
    }

    public var isVisible: Bool {
        get { statusItem?.isVisible ?? false }
        set { statusItem?.isVisible = newValue }
    }

    public func setLogoPlacement(trailing: Bool) {
        statusItem?.button?.imagePosition = trailing ? .imageRight : .imageLeft
    }

    public func removeFromStatusBar() {
        teardownLock.withLock { $0 = nil }
        if let item = statusItem {
            item.menu = nil
            statusBar.removeStatusItem(item)
            statusItem = nil
        }
    }
}

// MARK: - Snapshot Models

public struct MenuBarWindowItem: Identifiable, Sendable, Equatable {
    public var id: WindowID { windowID }
    public let windowID: WindowID
    public let title: String
    public let appName: String?
    public let bundleIdentifier: String?
    public let isFocused: Bool
    public let isMinimized: Bool
    public let isFullscreen: Bool

    public init(
        windowID: WindowID,
        title: String,
        appName: String?,
        bundleIdentifier: String?,
        isFocused: Bool,
        isMinimized: Bool,
        isFullscreen: Bool
    ) {
        self.windowID = windowID
        self.title = title
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.isFocused = isFocused
        self.isMinimized = isMinimized
        self.isFullscreen = isFullscreen
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let appName, !appName.isEmpty {
            return trimmed.isEmpty ? appName : "\(appName) — \(trimmed)"
        }
        return trimmed.isEmpty
            ? String(format: L10n.string("common.window_number", fallback: "Window #%u"), windowID.rawValue)
            : trimmed
    }
}

public struct MenuBarStageItem: Identifiable, Sendable, Equatable {
    public let id: StageID
    public let name: String
    public let mode: DefaultWindowMode
    public let windowCount: Int
    public let isActive: Bool
    public let windows: [MenuBarWindowItem]

    public init(
        id: StageID,
        name: String,
        mode: DefaultWindowMode,
        windowCount: Int,
        isActive: Bool,
        windows: [MenuBarWindowItem]
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.windowCount = windowCount
        self.isActive = isActive
        self.windows = windows
    }
}

public struct MenuBarSnapshot: Sendable, Equatable {
    public let activeStageID: StageID?
    public let activeStageName: String
    public let activeMode: DefaultWindowMode
    public let connectedDisplayModes: [DefaultWindowMode]
    public let degradationMode: StashMethod?
    public let isExposurePaused: Bool
    public let stages: [MenuBarStageItem]

    public var totalUniqueWindowCount: Int {
        Set(stages.flatMap { $0.windows.map(\.windowID) }).count
    }

    public var isMixedDisplayModes: Bool {
        Set(connectedDisplayModes).count > 1
    }

    @MainActor
    public var windowModesSummary: String {
        let distinct = Set(connectedDisplayModes)
        if distinct.count > 1 {
            return L10n.string("menubar.mode.mixed", fallback: "Mixed")
        }
        return MenuBarManager.modeDisplayName(distinct.first ?? activeMode)
    }

    public init(
        activeStageID: StageID?,
        activeStageName: String,
        activeMode: DefaultWindowMode,
        connectedDisplayModes: [DefaultWindowMode] = [],
        degradationMode: StashMethod?,
        isExposurePaused: Bool,
        stages: [MenuBarStageItem]
    ) {
        self.activeStageID = activeStageID
        self.activeStageName = activeStageName
        self.activeMode = activeMode
        self.connectedDisplayModes = connectedDisplayModes.isEmpty ? [activeMode] : connectedDisplayModes
        self.degradationMode = degradationMode
        self.isExposurePaused = isExposurePaused
        self.stages = stages
    }
}

// MARK: - Teardown Resources

private struct MenuBarCancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

private struct MenuBarExposureBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

private final class MenuBarResources: @unchecked Sendable {
    private struct State: Sendable {
        var stageCancellable: MenuBarCancellableBox?
        var trackerCancellable: MenuBarCancellableBox?
        var refreshTask: Task<Void, Never>?
        var actionTasks: [UUID: Task<Void, Never>] = [:]
        var exposureToken: UUID?
        var exposureProvider: MenuBarExposureBox?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setCancellables(stage: AnyCancellable?, tracker: AnyCancellable?) {
        let wrappedStage = stage.map(MenuBarCancellableBox.init(rawValue:))
        let wrappedTracker = tracker.map(MenuBarCancellableBox.init(rawValue:))
        let old = lock.withLock { state -> (MenuBarCancellableBox?, MenuBarCancellableBox?) in
            let prev = (state.stageCancellable, state.trackerCancellable)
            state.stageCancellable = wrappedStage
            state.trackerCancellable = wrappedTracker
            return prev
        }
        old.0?.rawValue.cancel()
        old.1?.rawValue.cancel()
    }

    func setExposure(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let wrappedProvider = provider.map(MenuBarExposureBox.init(provider:))
        let old = lock.withLock { state -> (UUID?, MenuBarExposureBox?) in
            let prev = (state.exposureToken, state.exposureProvider)
            state.exposureToken = token
            state.exposureProvider = wrappedProvider
            return prev
        }
        if let token = old.0 {
            old.1?.provider.removeObserver(token)
        }
    }

    func setRefreshTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.refreshTask
            state.refreshTask = task
            return prev
        }
        old?.cancel()
    }

    func registerActionTask(_ id: UUID, task: Task<Void, Never>) {
        lock.withLock { $0.actionTasks[id] = task }
    }

    func removeActionTask(_ id: UUID) {
        _ = lock.withLock { $0.actionTasks.removeValue(forKey: id) }
    }

    func cleanup() {
        let state = lock.withLock { current -> State in
            let copy = current
            current = State()
            return copy
        }
        state.stageCancellable?.rawValue.cancel()
        state.trackerCancellable?.rawValue.cancel()
        state.refreshTask?.cancel()
        for task in state.actionTasks.values {
            task.cancel()
        }
        if let token = state.exposureToken {
            state.exposureProvider?.provider.removeObserver(token)
        }
    }
}

// MARK: - MenuBarManager

@MainActor
@Observable
public final class MenuBarManager: NSObject, NSMenuDelegate {
    public private(set) var snapshot: MenuBarSnapshot

    @ObservationIgnored
    public let menu: NSMenu
    @ObservationIgnored
    public let statusItem: any StatusItemProviding
    @ObservationIgnored
    private let stageManager: StageManager
    @ObservationIgnored
    private let windowTracker: any WindowTrackingProviding
    @ObservationIgnored
    private let windowAccessibility: any WindowFrameApplying
    @ObservationIgnored
    private let desktopExposure: any DesktopExposureProviding
    @ObservationIgnored
    private let symbolLoader: CustomSymbolLoader
    @ObservationIgnored
    private let resources = MenuBarResources()

    @ObservationIgnored
    public var onToggleStagesBar: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenTabStackOverview: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenSwitcher: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenSnapWheel: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenAIStaging: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenSettings: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenWindowBehavior: (@MainActor (WindowID) -> Void)?
    @ObservationIgnored
    public var onBeforeActivateWindow: (@MainActor (WindowID, StageID?) async -> Void)?
    @ObservationIgnored
    public var onRescueWindows: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onRevealDiagnosticLog: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onRestart: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onQuit: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onAfterStageSwitch: (@MainActor (StageSwitchResult) -> Void)?
    @ObservationIgnored
    public var displayModesProvider: (@MainActor () -> [DefaultWindowMode])?
    @ObservationIgnored
    public var onCheckForUpdates: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenAvailableUpdate: (@MainActor (ReleaseCandidate) -> Void)?
    @ObservationIgnored
    public var dailyRhythmStatusSummary: String? {
        didSet {
            if dailyRhythmStatusSummary != oldValue {
                refresh()
            }
        }
    }
    @ObservationIgnored
    public var showDailyRhythmWindDownAction: Bool = false {
        didSet {
            if showDailyRhythmWindDownAction != oldValue {
                refresh()
            }
        }
    }
    @ObservationIgnored
    public var showDailyRhythmEmergencyPassAction: Bool = false {
        didSet {
            if showDailyRhythmEmergencyPassAction != oldValue {
                refresh()
            }
        }
    }
    @ObservationIgnored
    public var isDeepWorkActive: Bool = false {
        didSet {
            if isDeepWorkActive != oldValue {
                refresh()
            }
        }
    }
    @ObservationIgnored
    public var deepWorkDurationMinutes: Int = 45 {
        didSet {
            if deepWorkDurationMinutes != oldValue {
                refresh()
            }
        }
    }
    @ObservationIgnored
    public var onOpenDailyRhythmSettings: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenDailyRhythmWindDown: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenDailyRhythmEmergencyPass: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onToggleDeepWorkShield: (@MainActor () -> Void)?
    @ObservationIgnored
    public var remoteWindowActiveAppName: String? {
        didSet {
            if remoteWindowActiveAppName != oldValue {
                refresh()
            }
        }
    }
    @ObservationIgnored
    public var onDisconnectRemoteWindow: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onOpenRemoteWindowSettings: (@MainActor () -> Void)?
    @ObservationIgnored
    public var externalStatusPillText: String? {
        didSet {
            if externalStatusPillText != oldValue {
                refresh()
            }
        }
    }
    @ObservationIgnored
    public var hasActiveExternalOrPackSurface: Bool = false {
        didSet {
            if hasActiveExternalOrPackSurface != oldValue {
                refresh()
            }
        }
    }
    @ObservationIgnored
    public var onOpenExtensionsSettings: (@MainActor () -> Void)?
    @ObservationIgnored
    public var onDismissActiveSurface: (@MainActor () -> Void)?

    public var availableUpdateCandidate: ReleaseCandidate? {
        didSet {
            if availableUpdateCandidate != oldValue {
                refresh()
            }
        }
    }

    public var isCheckingForUpdates: Bool = false {
        didSet {
            if isCheckingForUpdates != oldValue {
                refresh()
            }
        }
    }

    public init(
        stageManager: StageManager,
        windowTracker: any WindowTrackingProviding,
        windowAccessibility: any WindowFrameApplying,
        desktopExposure: (any DesktopExposureProviding)? = nil,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        statusItem: (any StatusItemProviding)? = nil,
        onToggleStagesBar: (@MainActor () -> Void)? = nil,
        onOpenSwitcher: (@MainActor () -> Void)? = nil,
        onOpenSnapWheel: (@MainActor () -> Void)? = nil,
        onOpenAIStaging: (@MainActor () -> Void)? = nil,
        onOpenSettings: (@MainActor () -> Void)? = nil,
        onQuit: (@MainActor () -> Void)? = nil
    ) {
        self.stageManager = stageManager
        self.windowTracker = windowTracker
        self.windowAccessibility = windowAccessibility
        self.desktopExposure = desktopExposure ?? stageManager.desktopExposure
        self.symbolLoader = symbolLoader
        self.statusItem = statusItem ?? SystemStatusItemAdapter()
        self.onToggleStagesBar = onToggleStagesBar
        self.onOpenSwitcher = onOpenSwitcher
        self.onOpenSnapWheel = onOpenSnapWheel
        self.onOpenAIStaging = onOpenAIStaging
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.menu = NSMenu(title: L10n.string("app.name", fallback: "OpenStage"))
        self.snapshot = Self.buildSnapshot(
            stageManager: stageManager,
            windowTracker: windowTracker,
            desktopExposure: desktopExposure ?? stageManager.desktopExposure
        )

        super.init()

        self.menu.delegate = self
        self.menu.autoenablesItems = false
        self.statusItem.menu = self.menu

        installSubscriptions()
        refresh()
    }

    deinit {
        resources.cleanup()
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                menu.delegate = nil
                statusItem.menu = nil
                statusItem.removeFromStatusBar()
            }
        }
    }

    public func teardown() {
        resources.cleanup()
        menu.delegate = nil
        statusItem.menu = nil
        statusItem.removeFromStatusBar()
    }

    // MARK: - Snapshot & Menu Construction

    @ObservationIgnored
    public var isNativeFullscreenActiveProvider: (@MainActor () -> Bool)?
    @ObservationIgnored
    private var isMenuOpen: Bool = false
    @ObservationIgnored
    private var needsDeferredRefreshAfterFullscreen: Bool = false
    @ObservationIgnored
    private var needsDeferredMenuRebuild: Bool = false

    private struct MenuPresetSignature: Equatable {
        let id: UUID
        let name: String
        let isAssigned: Bool
    }

    private struct MenuRebuildSignature: Equatable {
        let snapshot: MenuBarSnapshot
        let language: AppLanguage
        let presets: [MenuPresetSignature]
        let availableUpdateCandidate: ReleaseCandidate?
        let isCheckingForUpdates: Bool
        let remoteWindowActiveAppName: String?
    }

    @ObservationIgnored
    private var lastMenuRebuildSignature: MenuRebuildSignature?

    public func refresh() {
        performRefresh(force: false)
    }

    public func refreshIfNeededAfterFullscreen() {
        guard needsDeferredRefreshAfterFullscreen,
              !(isNativeFullscreenActiveProvider?() ?? false) else {
            return
        }
        performRefresh(force: true)
    }

    private func performRefresh(force: Bool) {
        if !force && !isMenuOpen && (isNativeFullscreenActiveProvider?() ?? false) {
            needsDeferredRefreshAfterFullscreen = true
            return
        }
        needsDeferredRefreshAfterFullscreen = false
        let updated = Self.buildSnapshot(
            stageManager: stageManager,
            windowTracker: windowTracker,
            desktopExposure: desktopExposure,
            displayModes: displayModesProvider?() ?? []
        )
        snapshot = updated
        updateStatusItemAppearance(with: updated)
        if isMenuOpen && !force {
            needsDeferredMenuRebuild = true
            return
        }
        needsDeferredMenuRebuild = false
        rebuildMenuIfNeeded(from: updated, force: force)
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        performRefresh(force: true)
    }

    public func menuWillOpen(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        isMenuOpen = true
    }

    public func menuDidClose(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        isMenuOpen = false
        if needsDeferredMenuRebuild {
            needsDeferredMenuRebuild = false
            rebuildMenuIfNeeded(from: snapshot, force: false)
        }
    }

    private func rebuildMenuIfNeeded(from snapshot: MenuBarSnapshot, force: Bool) {
        let presets = (bentoPresetsProvider?() ?? []).map {
            MenuPresetSignature(id: $0.id, name: $0.name, isAssigned: $0.isAssigned)
        }
        let signature = MenuRebuildSignature(
            snapshot: snapshot,
            language: L10n.activeLanguageOverride,
            presets: presets,
            availableUpdateCandidate: availableUpdateCandidate,
            isCheckingForUpdates: isCheckingForUpdates,
            remoteWindowActiveAppName: remoteWindowActiveAppName
        )
        if !force && lastMenuRebuildSignature == signature && !menu.items.isEmpty {
            return
        }
        lastMenuRebuildSignature = signature
        rebuildMenu(from: snapshot)
    }

    public var indicatorStyle: MenuBarIndicatorStyle = .iconAndName {
        didSet {
            if indicatorStyle != oldValue {
                updateStatusItemAppearance(with: snapshot)
            }
        }
    }

    public var displayConfiguration: MenuBarDisplayConfiguration? = nil {
        didSet {
            if displayConfiguration != oldValue {
                updateStatusItemAppearance(with: snapshot)
            }
        }
    }

    @ObservationIgnored
    public var hoverTooltipPresenter: MenuBarHoverTooltipPresenter?
    @ObservationIgnored
    public var bentoPresetsProvider: (@MainActor () -> [(id: UUID, name: String, isAssigned: Bool)])?
    @ObservationIgnored
    public var onSelectBentoPreset: (@MainActor (UUID) -> Void)?
    @ObservationIgnored
    public var onOpenWindowStagesPicker: (@MainActor (WindowID) -> Void)?

    private struct StatusItemAppearanceKey: Equatable {
        let usesBundledLogo: Bool
        let symbolName: String
        let showLogo: Bool
        let logoTrailing: Bool
        let title: String
        let toolTip: String
        let language: AppLanguage
    }

    private static let cachedBundledMenuIconURL: URL? = Bundle.main.url(forResource: "menu-icon", withExtension: "pdf")

    @ObservationIgnored
    private var lastStatusItemAppearanceKey: StatusItemAppearanceKey?

    private func updateStatusItemAppearance(with snapshot: MenuBarSnapshot) {
        let symbolName = Self.symbolName(for: snapshot.activeMode)
        let appTitle = L10n.string("app.name", fallback: "OpenStage")
        let menuIconURL = Self.cachedBundledMenuIconURL
        let usesBundledLogo = (menuIconURL != nil)

        let activeIdx = snapshot.stages.firstIndex(where: \.isActive) ?? 0
        let totalStages = max(1, snapshot.stages.count)

        let showLogo: Bool
        let logoTrailing: Bool
        var targetTitle: String
        if let config = displayConfiguration {
            showLogo = config.enabledModules.contains(.logo)
            let firstEnabled = config.orderedModules.first { config.enabledModules.contains($0) }
            let lastEnabled = config.orderedModules.last { config.enabledModules.contains($0) }
            logoTrailing = showLogo && firstEnabled != .logo && lastEnabled == .logo

            var parts: [String] = []
            for module in config.orderedModules where config.enabledModules.contains(module) {
                switch module {
                case .logo:
                    continue
                case .stageIndex:
                    switch config.stageIndexStyle {
                    case .currentOfTotal:
                        parts.append("\(activeIdx + 1)/\(totalStages)")
                    case .stepper:
                        parts.append("‹ \(activeIdx + 1)/\(totalStages) ›")
                    case .indexOnly:
                        parts.append("\(activeIdx + 1)")
                    }
                case .windowCount:
                    parts.append("\(snapshot.totalUniqueWindowCount)")
                case .stageName:
                    parts.append(snapshot.activeStageName)
                case .windowModes:
                    parts.append(snapshot.windowModesSummary)
                }
            }
            if parts.isEmpty {
                targetTitle = ""
            } else {
                let prefix = showLogo && !logoTrailing ? " " : ""
                let suffix = showLogo && logoTrailing ? " " : ""
                targetTitle = prefix + parts.joined(separator: " · ") + suffix
            }
        } else {
            showLogo = true
            logoTrailing = false
            switch indicatorStyle {
            case .iconAndName:
                targetTitle = " \(snapshot.activeStageName)"
            case .squares:
                let squares = snapshot.stages.map { $0.isActive ? "■" : "□" }.joined(separator: " ")
                targetTitle = squares.isEmpty ? " \(snapshot.activeStageName)" : " \(squares)"
            case .stepper:
                targetTitle = " ‹ \(snapshot.activeStageName) ›"
            case .compactChip:
                targetTitle = " [\(activeIdx + 1)/\(totalStages)] \(snapshot.activeStageName)"
            }
        }

        if let pill = externalStatusPillText, !pill.isEmpty {
            let trimmed = String(pill.prefix(24))
            targetTitle = targetTitle.isEmpty ? " \(trimmed)" : "\(targetTitle) · \(trimmed)"
        }

        let baseToolTip = String(
            format: L10n.string("menubar.tooltip_format", fallback: "OpenStage — %@ (%@)"),
            snapshot.activeStageName,
            snapshot.windowModesSummary
        )
        let targetToolTip: String
        if let activeRemoteApp = remoteWindowActiveAppName, !activeRemoteApp.isEmpty {
            let remoteLabel = String(
                format: L10n.string("menubar.remote_window.active_fmt", fallback: "Remote Window: %@"),
                activeRemoteApp
            )
            targetToolTip = "\(baseToolTip) · ● \(remoteLabel)"
        } else {
            targetToolTip = baseToolTip
        }
        let appearanceKey = StatusItemAppearanceKey(
            usesBundledLogo: usesBundledLogo,
            symbolName: symbolName,
            showLogo: showLogo,
            logoTrailing: logoTrailing,
            title: targetTitle,
            toolTip: targetToolTip,
            language: L10n.activeLanguageOverride
        )
        guard appearanceKey != lastStatusItemAppearanceKey else {
            return
        }
        lastStatusItemAppearanceKey = appearanceKey

        let resolvedImage: NSImage?
        if let menuIconURL,
           let bundled = NSImage(contentsOf: menuIconURL) {
            bundled.isTemplate = true
            bundled.size = NSSize(width: 16, height: 16)
            bundled.accessibilityDescription = appTitle
            resolvedImage = bundled
        } else {
            resolvedImage = symbolLoader.loadSymbol(
                named: "menubar_icon",
                fallbackSystemSymbol: symbolName,
                accessibilityDescription: appTitle,
                pointSize: 14
            )
        }
        resolvedImage?.isTemplate = true

        statusItem.buttonImage = showLogo ? resolvedImage : nil
        statusItem.setLogoPlacement(trailing: logoTrailing)
        statusItem.buttonTitle = targetTitle
        statusItem.toolTip = targetToolTip
    }

    public func presentHoverTooltip(at anchorAppKitFrame: CGRect) {
        let activeIdx = snapshot.stages.firstIndex(where: \.isActive) ?? 0
        let windowCount = snapshot.stages.indices.contains(activeIdx) ? snapshot.stages[activeIdx].windowCount : 0
        hoverTooltipPresenter?.show(
            snapshot: MenuBarHoverTooltipSnapshot(
                stageName: snapshot.activeStageName,
                stageIndex: activeIdx,
                totalStages: snapshot.stages.count,
                modeTitle: Self.modeDisplayName(snapshot.activeMode),
                windowCount: windowCount
            ),
            anchorAppKitFrame: anchorAppKitFrame
        )
    }

    public func dismissHoverTooltip() {
        hoverTooltipPresenter?.dismiss()
    }

    private func rebuildMenu(from snapshot: MenuBarSnapshot) {
        menu.removeAllItems()
        menu.title = L10n.string("app.name", fallback: "OpenStage")

        let headerTitle = "\(snapshot.activeStageName) • \(Self.modeDisplayName(snapshot.activeMode))"
        let headerItem = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        headerItem.tag = MenuItemTag.header.rawValue
        menu.addItem(headerItem)

        if snapshot.isExposurePaused {
            let exposureItem = NSMenuItem(
                title: L10n.string("menubar.status.paused", fallback: "Paused (Mission Control / Show Desktop)"),
                action: nil,
                keyEquivalent: ""
            )
            exposureItem.isEnabled = false
            exposureItem.tag = MenuItemTag.statusWarning.rawValue
            menu.addItem(exposureItem)
        } else if let degradation = snapshot.degradationMode, degradation != .privateSpace {
            let fallbackItem = NSMenuItem(
                title: String(
                    format: L10n.string("menubar.status.stash_fallback_format", fallback: "Stash Fallback: %@"),
                    Self.stashMethodDisplayName(degradation)
                ),
                action: nil,
                keyEquivalent: ""
            )
            fallbackItem.isEnabled = false
            fallbackItem.tag = MenuItemTag.statusWarning.rawValue
            menu.addItem(fallbackItem)
        }

        menu.addItem(.separator())

        let stagesHeader = NSMenuItem(
            title: L10n.string("stagesbar.title", fallback: "Stages"),
            action: nil,
            keyEquivalent: ""
        )
        stagesHeader.isEnabled = false
        menu.addItem(stagesHeader)

        for (index, stage) in snapshot.stages.enumerated() {
            let key = index < 9 ? "\(index + 1)" : ""
            let stageTitle = "\(stage.name) (\(stage.windowCount))"
            let stageItem = NSMenuItem(
                title: stageTitle,
                action: #selector(handleSelectStageMenuItem(_:)),
                keyEquivalent: key
            )
            if index < 9 {
                stageItem.keyEquivalentModifierMask = [.option]
            }
            stageItem.target = self
            stageItem.state = stage.isActive ? .on : .off
            stageItem.representedObject = stage.id
            stageItem.tag = MenuItemTag.stage.rawValue
            let windowSubmenu = buildWindowSubmenu(for: stage, allStages: snapshot.stages)
            stageItem.submenu = windowSubmenu
            // AppKit swallows direct clicks on NSMenuItems that own a submenu; hosting a clickable row view
            // allows clicking the Stage row directly to switch immediately while hovering still reveals its submenu.
            stageItem.view = ClickableMenuRowView(
                title: stageTitle,
                shortcutHint: index < 9 ? "⌥\(index + 1)" : "",
                isChecked: stage.isActive,
                hasSubmenuChevron: true
            ) { [weak self, weak menu] in
                menu?.cancelTracking()
                self?.enqueueAction { [weak self] in
                    _ = await self?.triggerSwitchStage(stage.id)
                }
            }
            menu.addItem(stageItem)
        }

        menu.addItem(.separator())

        let modeHeader = NSMenuItem(
            title: L10n.string("menubar.layout_mode", fallback: "Layout Mode"),
            action: nil,
            keyEquivalent: ""
        )
        modeHeader.isEnabled = false
        menu.addItem(modeHeader)

        for mode in DefaultWindowMode.allCases {
            let modeItem = NSMenuItem(
                title: Self.modeDisplayName(mode),
                action: #selector(handleSelectModeMenuItem(_:)),
                keyEquivalent: ""
            )
            modeItem.target = self
            modeItem.state = (snapshot.activeMode == mode) ? .on : .off
            modeItem.representedObject = mode.rawValue
            modeItem.tag = MenuItemTag.mode.rawValue
            modeItem.isEnabled = snapshot.activeStageID != nil
            menu.addItem(modeItem)
        }

        if let presets = bentoPresetsProvider?(), !presets.isEmpty {
            let presetsRoot = NSMenuItem(
                title: L10n.string("menubar.tabbed_presets", fallback: "Tabbed Presets"),
                action: nil,
                keyEquivalent: ""
            )
            let presetsSubmenu = NSMenu(title: presetsRoot.title)
            presetsSubmenu.autoenablesItems = false
            for preset in presets {
                let pItem = NSMenuItem(
                    title: preset.name,
                    action: #selector(handleSelectBentoPresetMenuItem(_:)),
                    keyEquivalent: ""
                )
                pItem.target = self
                pItem.state = preset.isAssigned ? .on : .off
                pItem.representedObject = preset.id
                pItem.isEnabled = snapshot.activeStageID != nil
                presetsSubmenu.addItem(pItem)
            }
            presetsRoot.submenu = presetsSubmenu
            menu.addItem(presetsRoot)
        }

        menu.addItem(.separator())

        let newStageItem = NSMenuItem(
            title: L10n.string("menubar.new_stage", fallback: "New Stage"),
            action: #selector(handleNewStageMenuItem(_:)),
            keyEquivalent: "n"
        )
        newStageItem.target = self
        newStageItem.tag = MenuItemTag.newStage.rawValue
        menu.addItem(newStageItem)

        let toggleBarItem = NSMenuItem(
            title: L10n.string("menubar.toggle_stages_bar", fallback: "Toggle StageStrip"),
            action: #selector(handleToggleStagesBarMenuItem(_:)),
            keyEquivalent: "b"
        )
        toggleBarItem.target = self
        toggleBarItem.tag = MenuItemTag.toggleStagesBar.rawValue
        menu.addItem(toggleBarItem)

        let openOverviewItem = NSMenuItem(
            title: L10n.string("menubar.open_tabstack_overview", fallback: "TabStack Overview"),
            action: #selector(handleOpenTabStackOverviewMenuItem(_:)),
            keyEquivalent: ""
        )
        openOverviewItem.target = self
        openOverviewItem.tag = MenuItemTag.openTabStackOverview.rawValue
        menu.addItem(openOverviewItem)

        let openSwitcherItem = NSMenuItem(
            title: L10n.string("menubar.open_switcher", fallback: "Open Switcher"),
            action: #selector(handleOpenSwitcherMenuItem(_:)),
            keyEquivalent: ""
        )
        openSwitcherItem.target = self
        openSwitcherItem.tag = MenuItemTag.openSwitcher.rawValue
        menu.addItem(openSwitcherItem)

        let openSnapWheelItem = NSMenuItem(
            title: L10n.string("menubar.open_snap_wheel", fallback: "Open SnapDeck"),
            action: #selector(handleOpenSnapWheelMenuItem(_:)),
            keyEquivalent: ""
        )
        openSnapWheelItem.target = self
        openSnapWheelItem.tag = MenuItemTag.openSnapWheel.rawValue
        menu.addItem(openSnapWheelItem)

        let openAIStagingItem = NSMenuItem(
            title: L10n.string("menubar.open_ai_staging", fallback: "AI Staging…"),
            action: #selector(handleOpenAIStagingMenuItem(_:)),
            keyEquivalent: ""
        )
        openAIStagingItem.target = self
        openAIStagingItem.tag = MenuItemTag.openAIStaging.rawValue
        menu.addItem(openAIStagingItem)

        menu.addItem(.separator())

        if let candidate = availableUpdateCandidate {
            let updateTitle = String(
                format: L10n.string("menubar.update_available_fmt", fallback: "Update Available: %@…"),
                candidate.displayTitle
            )
            let updateItem = NSMenuItem(
                title: updateTitle,
                action: #selector(handleOpenAvailableUpdateMenuItem(_:)),
                keyEquivalent: ""
            )
            updateItem.target = self
            updateItem.tag = MenuItemTag.updateAvailable.rawValue
            updateItem.representedObject = candidate
            if let icon = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: updateTitle) {
                icon.isTemplate = true
                updateItem.image = icon
            }
            menu.addItem(updateItem)
        }

        let checkUpdatesTitle = isCheckingForUpdates
            ? L10n.string("settings.update_support.checking", fallback: "Checking for updates…")
            : L10n.string("menubar.check_for_updates", fallback: "Check for Updates…")
        let checkUpdatesItem = NSMenuItem(
            title: checkUpdatesTitle,
            action: #selector(handleCheckForUpdatesMenuItem(_:)),
            keyEquivalent: ""
        )
        checkUpdatesItem.target = self
        checkUpdatesItem.tag = MenuItemTag.checkForUpdates.rawValue
        checkUpdatesItem.isEnabled = !isCheckingForUpdates
        menu.addItem(checkUpdatesItem)

        menu.addItem(.separator())

        if let activeRemoteApp = remoteWindowActiveAppName, !activeRemoteApp.isEmpty {
            let activeTitle = String(
                format: L10n.string("menubar.remote_window.active_fmt", fallback: "Remote Window: %@"),
                activeRemoteApp
            )
            let activeItem = NSMenuItem(
                title: activeTitle,
                action: #selector(handleOpenRemoteWindowSettingsMenuItem(_:)),
                keyEquivalent: ""
            )
            activeItem.target = self
            menu.addItem(activeItem)

            let disconnectItem = NSMenuItem(
                title: L10n.string("menubar.remote_window.disconnect", fallback: "Disconnect Remote Window"),
                action: #selector(handleDisconnectRemoteWindowMenuItem(_:)),
                keyEquivalent: ""
            )
            disconnectItem.target = self
            menu.addItem(disconnectItem)
        }

        if let summary = dailyRhythmStatusSummary, !summary.isEmpty {
            let rhythmItem = NSMenuItem(
                title: summary,
                action: #selector(handleOpenDailyRhythmMenuItem(_:)),
                keyEquivalent: ""
            )
            rhythmItem.target = self
            menu.addItem(rhythmItem)
        }
        if showDailyRhythmWindDownAction {
            let wdItem = NSMenuItem(
                title: L10n.string("menubar.daily_rhythm.open_wind_down", fallback: "Open Shutdown Note…"),
                action: #selector(handleOpenDailyRhythmWindDownMenuItem(_:)),
                keyEquivalent: ""
            )
            wdItem.target = self
            menu.addItem(wdItem)
        }
        if showDailyRhythmEmergencyPassAction {
            let passItem = NSMenuItem(
                title: L10n.string("menubar.daily_rhythm.emergency_pass", fallback: "Emergency Pass…"),
                action: #selector(handleOpenDailyRhythmEmergencyPassMenuItem(_:)),
                keyEquivalent: ""
            )
            passItem.target = self
            menu.addItem(passItem)
        }
        if onToggleDeepWorkShield != nil {
            let dwTitle = isDeepWorkActive
                ? L10n.string("menubar.daily_rhythm.stop_deep_work", fallback: "End Deep Work Shield")
                : String(
                    format: L10n.string("menubar.daily_rhythm.start_deep_work_fmt", fallback: "Start Deep Work Shield (%dm)"),
                    deepWorkDurationMinutes
                )
            let dwItem = NSMenuItem(
                title: dwTitle,
                action: #selector(handleToggleDeepWorkMenuItem(_:)),
                keyEquivalent: ""
            )
            dwItem.target = self
            menu.addItem(dwItem)
        }

        if hasActiveExternalOrPackSurface && onDismissActiveSurface != nil {
            let clearItem = NSMenuItem(
                title: L10n.string("menubar.extensions.clear_overlay", fallback: "Clear Active Overlay"),
                action: #selector(handleDismissActiveSurfaceMenuItem(_:)),
                keyEquivalent: ""
            )
            clearItem.target = self
            menu.addItem(clearItem)
        }

        if onOpenExtensionsSettings != nil {
            let extItem = NSMenuItem(
                title: L10n.string("menubar.extensions.open_settings", fallback: "Modules & Control…"),
                action: #selector(handleOpenExtensionsSettingsMenuItem(_:)),
                keyEquivalent: ""
            )
            extItem.target = self
            menu.addItem(extItem)
        }

        let settingsItem = NSMenuItem(
            title: L10n.string("menubar.open_settings", fallback: "Settings…"),
            action: #selector(handleOpenSettingsMenuItem(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        settingsItem.tag = MenuItemTag.settings.rawValue
        menu.addItem(settingsItem)

        let rescueWindowsItem = NSMenuItem(
            title: L10n.string("menubar.rescue_windows", fallback: "Rescue Windows…"),
            action: #selector(handleRescueWindowsMenuItem(_:)),
            keyEquivalent: ""
        )
        rescueWindowsItem.target = self
        rescueWindowsItem.tag = MenuItemTag.rescueWindows.rawValue
        menu.addItem(rescueWindowsItem)

        let revealLogItem = NSMenuItem(
            title: L10n.string("menubar.reveal_diagnostic_log", fallback: "Reveal Diagnostic Log…"),
            action: #selector(handleRevealDiagnosticLogMenuItem(_:)),
            keyEquivalent: ""
        )
        revealLogItem.target = self
        revealLogItem.tag = MenuItemTag.revealDiagnosticLog.rawValue
        menu.addItem(revealLogItem)

        menu.addItem(.separator())

        let restartItem = NSMenuItem(
            title: L10n.string("menubar.restart", fallback: "Restart OpenStage"),
            action: #selector(handleRestartMenuItem(_:)),
            keyEquivalent: ""
        )
        restartItem.target = self
        restartItem.tag = MenuItemTag.restart.rawValue
        menu.addItem(restartItem)

        let quitItem = NSMenuItem(
            title: L10n.string("menubar.quit", fallback: "Quit OpenStage"),
            action: #selector(handleQuitMenuItem(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        quitItem.tag = MenuItemTag.quit.rawValue
        menu.addItem(quitItem)
    }

    private func buildWindowSubmenu(
        for stage: MenuBarStageItem,
        allStages: [MenuBarStageItem]
    ) -> NSMenu {
        let submenu = NSMenu(title: stage.name)
        submenu.autoenablesItems = false

        let otherStages = allStages.filter { $0.id != stage.id }

        if stage.windows.isEmpty {
            let emptyItem = NSMenuItem(
                title: L10n.string("stagesbar.empty_stage", fallback: "No Windows"),
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
        } else {
            for window in stage.windows {
                // Primary window row has NO submenu so AppKit never swallows clicks when focusing a window.
                let item = NSMenuItem(
                    title: window.displayTitle,
                    action: #selector(handleFocusWindowMenuItem(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.state = window.isFocused ? .on : .off
                item.representedObject = window.windowID
                submenu.addItem(item)
            }

            if !otherStages.isEmpty {
                submenu.addItem(.separator())
                let moveRoot = NSMenuItem(
                    title: L10n.string("menubar.move_to_stage", fallback: "Move Window to Stage"),
                    action: nil,
                    keyEquivalent: ""
                )
                let moveMenu = NSMenu(title: moveRoot.title)
                moveMenu.autoenablesItems = false
                for window in stage.windows {
                    let windowMoveItem = NSMenuItem(title: window.displayTitle, action: nil, keyEquivalent: "")
                    let destSubmenu = NSMenu(title: window.displayTitle)
                    destSubmenu.autoenablesItems = false
                    for destination in otherStages {
                        let moveItem = NSMenuItem(
                            title: destination.name,
                            action: #selector(handleMoveWindowMenuItem(_:)),
                            keyEquivalent: ""
                        )
                        moveItem.target = self
                        moveItem.representedObject = MoveWindowMenuPayload(
                            windowID: window.windowID,
                            targetStageID: destination.id
                        )
                        destSubmenu.addItem(moveItem)
                    }
                    windowMoveItem.submenu = destSubmenu
                    moveMenu.addItem(windowMoveItem)
                }
                moveRoot.submenu = moveMenu
                submenu.addItem(moveRoot)
            }

            submenu.addItem(.separator())
            let behaviorRoot = NSMenuItem(
                title: L10n.string("window_behavior.menu_item", fallback: "Window Behavior…"),
                action: nil,
                keyEquivalent: ""
            )
            let behaviorMenu = NSMenu(title: behaviorRoot.title)
            behaviorMenu.autoenablesItems = false
            for window in stage.windows {
                let winItem = NSMenuItem(
                    title: window.displayTitle,
                    action: #selector(handleWindowBehaviorMenuItem(_:)),
                    keyEquivalent: ""
                )
                winItem.target = self
                winItem.representedObject = window.windowID
                behaviorMenu.addItem(winItem)
            }
            behaviorRoot.submenu = behaviorMenu
            submenu.addItem(behaviorRoot)

            if allStages.count > 1 {
                let showStagesRoot = NSMenuItem(
                    title: L10n.string("window_stages.menu_item"),
                    action: nil,
                    keyEquivalent: ""
                )
                let showStagesMenu = NSMenu(title: showStagesRoot.title)
                showStagesMenu.autoenablesItems = false
                for window in stage.windows {
                    let winItem = NSMenuItem(
                        title: window.displayTitle,
                        action: #selector(handleShowInStagesMenuItem(_:)),
                        keyEquivalent: ""
                    )
                    winItem.target = self
                    winItem.representedObject = window.windowID
                    showStagesMenu.addItem(winItem)
                }
                showStagesRoot.submenu = showStagesMenu
                submenu.addItem(showStagesRoot)

                let sharedWindows = stage.windows.filter {
                    stageManager.stagesContaining(windowID: $0.windowID).count >= 2
                }
                if !sharedWindows.isEmpty {
                    let removeRoot = NSMenuItem(
                        title: L10n.string("window_stages.remove_from_this_stage"),
                        action: nil,
                        keyEquivalent: ""
                    )
                    let removeMenu = NSMenu(title: removeRoot.title)
                    removeMenu.autoenablesItems = false
                    for window in sharedWindows {
                        let winItem = NSMenuItem(
                            title: window.displayTitle,
                            action: #selector(handleRemoveFromStageMenuItem(_:)),
                            keyEquivalent: ""
                        )
                        winItem.target = self
                        winItem.representedObject = MoveWindowMenuPayload(
                            windowID: window.windowID,
                            targetStageID: stage.id
                        )
                        removeMenu.addItem(winItem)
                    }
                    removeRoot.submenu = removeMenu
                    submenu.addItem(removeRoot)
                }
            }
        }

        if !stage.isActive {
            submenu.addItem(.separator())
            let switchItem = NSMenuItem(
                title: String(
                    format: L10n.string("menubar.switch_to_stage_format", fallback: "Switch to %@"),
                    stage.name
                ),
                action: #selector(handleSelectStageMenuItem(_:)),
                keyEquivalent: ""
            )
            switchItem.target = self
            switchItem.representedObject = stage.id
            submenu.addItem(switchItem)
        }

        return submenu
    }

    // MARK: - Programmatic & NSMenu Actions

    @discardableResult
    public func triggerSwitchStage(_ stageID: StageID) async -> StageSwitchResult? {
        let result = try? await stageManager.switchToStage(stageID, reason: .menuBar)
        refresh()
        if let result {
            onAfterStageSwitch?(result)
        }
        return result
    }

    @discardableResult
    public func triggerCreateStage(name: String? = nil) async -> Stage? {
        let candidateName = name ?? String(
            format: L10n.string("stagesbar.default_stage_name", fallback: "Stage %d"),
            stageManager.stages.count + 1
        )
        let created = try? await stageManager.createStage(name: candidateName, switchToNewStage: true)
        refresh()
        return created
    }

    public func triggerSetMode(_ mode: DefaultWindowMode) {
        guard let activeID = stageManager.activeStageID else { return }
        try? stageManager.setStageMode(id: activeID, mode: mode)
        refresh()
    }

    public func triggerToggleStagesBar() {
        onToggleStagesBar?()
    }

    public func triggerOpenSwitcher() {
        if let onOpenSwitcher {
            onOpenSwitcher()
        } else if let app = NSApp, let url = URL(string: "openstage://switcher/show") {
            app.delegate?.application?(app, open: [url])
        }
    }

    public func triggerOpenSnapWheel() {
        if let onOpenSnapWheel {
            onOpenSnapWheel()
        } else if let app = NSApp, let url = URL(string: "openstage://snap-wheel/show") {
            app.delegate?.application?(app, open: [url])
        }
    }

    public func triggerOpenAIStaging() {
        if let onOpenAIStaging {
            onOpenAIStaging()
        } else if let app = NSApp, let url = URL(string: "openstage://ai-staging/open") {
            app.delegate?.application?(app, open: [url])
        }
    }

    public func triggerOpenSettings() {
        onOpenSettings?()
    }

    @objc private func handleOpenDailyRhythmMenuItem(_ sender: NSMenuItem) {
        onOpenDailyRhythmSettings?()
    }

    @objc private func handleOpenDailyRhythmWindDownMenuItem(_ sender: NSMenuItem) {
        onOpenDailyRhythmWindDown?()
    }

    @objc private func handleOpenDailyRhythmEmergencyPassMenuItem(_ sender: NSMenuItem) {
        onOpenDailyRhythmEmergencyPass?()
    }

    @objc private func handleToggleDeepWorkMenuItem(_ sender: NSMenuItem) {
        onToggleDeepWorkShield?()
    }

    @objc private func handleOpenRemoteWindowSettingsMenuItem(_ sender: NSMenuItem) {
        onOpenRemoteWindowSettings?()
    }

    @objc private func handleDisconnectRemoteWindowMenuItem(_ sender: NSMenuItem) {
        onDisconnectRemoteWindow?()
    }

    @objc private func handleOpenExtensionsSettingsMenuItem(_ sender: NSMenuItem) {
        onOpenExtensionsSettings?()
    }

    @objc private func handleDismissActiveSurfaceMenuItem(_ sender: NSMenuItem) {
        onDismissActiveSurface?()
    }

    public func triggerCheckForUpdates() {
        onCheckForUpdates?()
    }

    public func triggerOpenAvailableUpdate() {
        guard let availableUpdateCandidate else { return }
        onOpenAvailableUpdate?(availableUpdateCandidate)
    }

    public func triggerRescueWindows() {
        onRescueWindows?()
    }

    public func triggerRevealDiagnosticLog() {
        onRevealDiagnosticLog?()
    }

    public func triggerRestart() {
        onRestart?()
    }

    public func triggerQuit() {
        if let onQuit {
            onQuit()
        } else {
            NSApp?.terminate(nil)
        }
    }

    public func triggerFocusWindow(_ windowID: WindowID, preferredStageID: StageID? = nil) async {
        let owningStage = preferredStageID.flatMap { stageID in
            stageManager.stage(for: stageID).flatMap { $0.windows.contains(windowID) ? $0 : nil }
        } ?? stageManager.stageContaining(windowID: windowID)
        await onBeforeActivateWindow?(windowID, owningStage?.id ?? stageManager.activeStageID)
        if let owningStage,
           !stageManager.isWindowCurrentlyVisibleInStage(windowID, stageID: owningStage.id) {
            let scope = stageManager.recommendedWindowFocusSwitchScope(forWindowID: windowID, inStageID: owningStage.id)
            let result = try? await stageManager.switchToStage(owningStage.id, scope: scope, reason: .menuBar)
            guard let result, stageManager.isWindowCurrentlyVisibleInStage(windowID, stageID: owningStage.id) else {
                refresh()
                return
            }
            switch result {
            case .switched, .alreadyActive:
                break
            case .deferred, .coalesced, .cancelled:
                refresh()
                return
            }
        }
        guard !desktopExposure.isExposureActive else {
            refresh()
            return
        }
        await stageManager.ensureWindowVisible(windowID)
        activateApplicationForWindow(windowID)
        try? await windowAccessibility.raiseWindow(windowID)
        try? await windowAccessibility.focusWindow(windowID)
        activateApplicationForWindow(windowID)
        refresh()
    }

    private func activateApplicationForWindow(_ windowID: WindowID) {
        let pid = windowTracker.window(for: windowID)?.pid
            ?? WindowAccessibility.liveWindowServerPIDLookup(windowID)
        guard let pid, pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated else {
            return
        }
        if app.isHidden {
            app.unhide()
        }
        NSApp?.yieldActivation(to: app)
        _ = app.activate()
    }

    public func triggerMoveWindow(_ windowID: WindowID, toStageID targetStageID: StageID) async {
        try? await stageManager.moveWindow(windowID, toStageID: targetStageID, atZIndex: nil)
        refresh()
    }

    @objc private func handleSelectStageMenuItem(_ sender: NSMenuItem) {
        guard let stageID = sender.representedObject as? StageID else { return }
        enqueueAction { [weak self] in
            _ = await self?.triggerSwitchStage(stageID)
        }
    }

    @objc private func handleSelectModeMenuItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = DefaultWindowMode(rawValue: raw) else {
            return
        }
        triggerSetMode(mode)
    }

    @objc private func handleSelectBentoPresetMenuItem(_ sender: NSMenuItem) {
        guard let presetID = sender.representedObject as? UUID else { return }
        onSelectBentoPreset?(presetID)
    }

    @objc private func handleOpenTabStackOverviewMenuItem(_ sender: NSMenuItem) {
        onOpenTabStackOverview?()
    }

    @objc private func handleNewStageMenuItem(_ sender: NSMenuItem) {
        enqueueAction { [weak self] in
            _ = await self?.triggerCreateStage()
        }
    }

    @objc private func handleToggleStagesBarMenuItem(_ sender: NSMenuItem) {
        triggerToggleStagesBar()
    }

    @objc private func handleOpenSwitcherMenuItem(_ sender: NSMenuItem) {
        triggerOpenSwitcher()
    }

    @objc private func handleOpenSnapWheelMenuItem(_ sender: NSMenuItem) {
        triggerOpenSnapWheel()
    }

    @objc private func handleOpenAIStagingMenuItem(_ sender: NSMenuItem) {
        triggerOpenAIStaging()
    }

    @objc private func handleOpenSettingsMenuItem(_ sender: NSMenuItem) {
        triggerOpenSettings()
    }

    @objc private func handleCheckForUpdatesMenuItem(_ sender: NSMenuItem) {
        triggerCheckForUpdates()
    }

    @objc private func handleOpenAvailableUpdateMenuItem(_ sender: NSMenuItem) {
        if let candidate = sender.representedObject as? ReleaseCandidate {
            onOpenAvailableUpdate?(candidate)
        } else {
            triggerOpenAvailableUpdate()
        }
    }

    @objc private func handleRescueWindowsMenuItem(_ sender: NSMenuItem) {
        triggerRescueWindows()
    }

    @objc private func handleRevealDiagnosticLogMenuItem(_ sender: NSMenuItem) {
        triggerRevealDiagnosticLog()
    }

    @objc private func handleRestartMenuItem(_ sender: NSMenuItem) {
        triggerRestart()
    }

    @objc private func handleQuitMenuItem(_ sender: NSMenuItem) {
        triggerQuit()
    }

    @objc private func handleFocusWindowMenuItem(_ sender: NSMenuItem) {
        guard let windowID = sender.representedObject as? WindowID else { return }
        let preferredStageID = (sender.parent?.representedObject as? StageID)
            ?? sender.menu.flatMap { submenu in
                menu.items.first { $0.submenu === submenu }?.representedObject as? StageID
            }
        enqueueAction { [weak self] in
            await self?.triggerFocusWindow(windowID, preferredStageID: preferredStageID)
        }
    }

    @objc private func handleMoveWindowMenuItem(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? MoveWindowMenuPayload else { return }
        enqueueAction { [weak self] in
            await self?.triggerMoveWindow(payload.windowID, toStageID: payload.targetStageID)
        }
    }

    @objc private func handleWindowBehaviorMenuItem(_ sender: NSMenuItem) {
        guard let windowID = sender.representedObject as? WindowID else { return }
        onOpenWindowBehavior?(windowID)
    }

    @objc private func handleShowInStagesMenuItem(_ sender: NSMenuItem) {
        guard let windowID = sender.representedObject as? WindowID else { return }
        onOpenWindowStagesPicker?(windowID)
    }

    @objc private func handleRemoveFromStageMenuItem(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? MoveWindowMenuPayload else { return }
        enqueueAction { [weak self] in
            guard let self else { return }
            do {
                try await self.stageManager.removeWindow(payload.windowID, fromStageID: payload.targetStageID)
            } catch {
                OpenStageLog.stage.debug(
                    "MenuBar cannot remove window \(payload.windowID.rawValue) from stage \(payload.targetStageID.rawValue): \(error.localizedDescription)"
                )
            }
            self.refresh()
        }
    }

    private func enqueueAction(_ operation: @escaping @MainActor () async -> Void) {
        let taskID = UUID()
        let resources = self.resources
        let task = Task { @MainActor in
            await operation()
            resources.removeActionTask(taskID)
        }
        resources.registerActionTask(taskID, task: task)
    }

    // MARK: - Subscriptions & Helpers

    private func installSubscriptions() {
        let stageCancellable = Self.subscribeStageEvents(
            publisher: stageManager.eventsPublisher,
            resources: resources,
            owner: self
        )
        let trackerCancellable = Self.subscribeTrackerEvents(
            publisher: windowTracker.windowsPublisher,
            resources: resources,
            owner: self
        )
        resources.setCancellables(stage: stageCancellable, tracker: trackerCancellable)

        let token = Self.subscribeExposure(provider: desktopExposure, owner: self)
        resources.setExposure(token: token, provider: desktopExposure)
    }

    private nonisolated static func subscribeStageEvents(
        publisher: AnyPublisher<StageManagerEvent, Never>,
        resources: MenuBarResources,
        owner: MenuBarManager
    ) -> AnyCancellable {
        publisher
            .sink { [weak owner, resources] _ in
                let task = Task { @MainActor [weak owner] in
                    guard !Task.isCancelled else { return }
                    owner?.refresh()
                }
                resources.setRefreshTask(task)
            }
    }

    private nonisolated static func subscribeTrackerEvents(
        publisher: AnyPublisher<[TrackedWindow], Never>,
        resources: MenuBarResources,
        owner: MenuBarManager
    ) -> AnyCancellable {
        publisher
            .dropFirst()
            .sink { [weak owner, resources] _ in
                let task = Task { @MainActor [weak owner] in
                    guard !Task.isCancelled else { return }
                    owner?.refresh()
                }
                resources.setRefreshTask(task)
            }
    }

    private nonisolated static func subscribeExposure(
        provider: any DesktopExposureProviding,
        owner: MenuBarManager
    ) -> UUID {
        provider.addObserver { [weak owner] _ in
            Task { @MainActor [weak owner] in
                owner?.refresh()
            }
        }
    }

    private static func buildSnapshot(
        stageManager: StageManager,
        windowTracker: any WindowTrackingProviding,
        desktopExposure: any DesktopExposureProviding,
        displayModes: [DefaultWindowMode] = []
    ) -> MenuBarSnapshot {
        let trackedByID = Dictionary(uniqueKeysWithValues: windowTracker.windows.map { ($0.windowID, $0) })
        let activeID = stageManager.activeStageID
        let stageItems = stageManager.stages.map { stage -> MenuBarStageItem in
            let windowItems = stage.windows.map { wid -> MenuBarWindowItem in
                if let tracked = trackedByID[wid] {
                    return MenuBarWindowItem(
                        windowID: wid,
                        title: tracked.title,
                        appName: tracked.appName,
                        bundleIdentifier: tracked.bundleIdentifier,
                        isFocused: stage.focusedWindowID == wid || tracked.isFocused,
                        isMinimized: tracked.isMinimized,
                        isFullscreen: tracked.isFullscreen
                    )
                }
                let record = stage.windowRecords[wid]
                return MenuBarWindowItem(
                    windowID: wid,
                    title: record?.title ?? "",
                    appName: record?.appName,
                    bundleIdentifier: record?.bundleIdentifier,
                    isFocused: stage.focusedWindowID == wid,
                    isMinimized: record?.isMinimized ?? false,
                    isFullscreen: record?.isNativeFullScreen ?? false
                )
            }
            return MenuBarStageItem(
                id: stage.id,
                name: stage.name,
                mode: stage.mode,
                windowCount: windowItems.count,
                isActive: stage.id == activeID,
                windows: windowItems
            )
        }

        let activeStage = stageItems.first(where: { $0.isActive })
        let activeMode = activeStage?.mode ?? .native
        let resolvedDisplayModes = displayModes.isEmpty ? [activeMode] : displayModes
        return MenuBarSnapshot(
            activeStageID: activeID,
            activeStageName: activeStage?.name ?? String(format: L10n.string("stagesbar.default_stage_name", fallback: "Stage %d"), 1),
            activeMode: activeMode,
            connectedDisplayModes: resolvedDisplayModes,
            degradationMode: stageManager.lastDegradationMode,
            isExposurePaused: desktopExposure.isExposureActive,
            stages: stageItems
        )
    }

    public static func stashMethodDisplayName(_ method: StashMethod) -> String {
        switch method {
        case .privateSpace:
            return L10n.string("menubar.stash_method.private_space", fallback: "Private Space")
        case .alphaOffscreenHide:
            return L10n.string("menubar.stash_method.alpha_offscreen", fallback: "Alpha Off-screen")
        case .miniaturizeHide:
            return L10n.string("menubar.stash_method.miniaturize", fallback: "Minimize / Hide")
        }
    }

    public static func modeDisplayName(_ mode: DefaultWindowMode) -> String {
        switch mode {
        case .native:
            return L10n.string("mode.native", fallback: "macOS Native")
        case .bentoBox:
            return L10n.string("mode.bento_box", fallback: "TileGrid")
        case .tabbedLayout:
            return L10n.string("mode.tabstack", fallback: "TabStack")
        }
    }

    public static func symbolName(for mode: DefaultWindowMode) -> String {
        switch mode {
        case .native:
            return "square.stack.3d.up"
        case .bentoBox:
            return "rectangle.grid.2x2"
        case .tabbedLayout:
            return "rectangle.topthird.inset.filled"
        }
    }

    public enum MenuItemTag: Int {
        case header = 100
        case statusWarning = 101
        case stage = 200
        case mode = 300
        case newStage = 400
        case toggleStagesBar = 401
        case openAIStaging = 402
        case openSwitcher = 403
        case openSnapWheel = 404
        case openTabStackOverview = 405
        case settings = 500
        case rescueWindows = 501
        case revealDiagnosticLog = 502
        case updateAvailable = 503
        case checkForUpdates = 504
        case quit = 600
        case restart = 601
    }
}

private final class MoveWindowMenuPayload: NSObject {
    let windowID: WindowID
    let targetStageID: StageID

    init(windowID: WindowID, targetStageID: StageID) {
        self.windowID = windowID
        self.targetStageID = targetStageID
    }
}

@MainActor
private final class ClickableMenuRowView: NSView {
    private let title: String
    private let shortcutHint: String
    private let isChecked: Bool
    private let hasSubmenuChevron: Bool
    private let onClick: @MainActor () -> Void
    private var isHovered: Bool = false

    init(
        title: String,
        shortcutHint: String,
        isChecked: Bool,
        hasSubmenuChevron: Bool,
        onClick: @escaping @MainActor () -> Void
    ) {
        self.title = title
        self.shortcutHint = shortcutHint
        self.isChecked = isChecked
        self.hasSubmenuChevron = hasSubmenuChevron
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 256, height: 24))
        self.autoresizingMask = [.width]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        guard bounds.contains(location) else { return }
        onClick()
    }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = isHovered || (enclosingMenuItem?.isHighlighted == true)
        if highlighted {
            let pillRect = bounds.insetBy(dx: 5, dy: 1)
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 5, yRadius: 5).fill()
        }

        let primaryColor: NSColor = highlighted ? .selectedMenuItemTextColor : .labelColor
        let secondaryColor: NSColor = highlighted
            ? .selectedMenuItemTextColor.withAlphaComponent(0.85)
            : .secondaryLabelColor

        let font = NSFont.menuFont(ofSize: 13)
        if isChecked {
            if let checkmark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil) {
                let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [primaryColor]))
                let configured = checkmark.withSymbolConfiguration(config) ?? checkmark
                configured.draw(in: NSRect(x: 10, y: 5, width: 11, height: 11))
            }
        }

        let titleParagraphStyle = NSMutableParagraphStyle()
        titleParagraphStyle.lineBreakMode = .byTruncatingTail
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: primaryColor,
            .paragraphStyle: titleParagraphStyle
        ]
        let titleRect = NSRect(x: 26, y: 3, width: max(40, bounds.width - 82), height: 18)
        NSString(string: title).draw(in: titleRect, withAttributes: titleAttrs)

        if !shortcutHint.isEmpty {
            let hintAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.menuFont(ofSize: 12),
                .foregroundColor: secondaryColor
            ]
            let hintSize = NSString(string: shortcutHint).size(withAttributes: hintAttrs)
            let rightEdge = bounds.width - (hasSubmenuChevron ? 24 : 12)
            NSString(string: shortcutHint).draw(
                at: NSPoint(x: rightEdge - hintSize.width, y: 4),
                withAttributes: hintAttrs
            )
        }

        if hasSubmenuChevron {
            let chevronAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: secondaryColor
            ]
            NSString(string: "›").draw(at: NSPoint(x: bounds.width - 16, y: 4), withAttributes: chevronAttrs)
        }
    }
}
