import AppKit
import Combine
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import os

/// Domain coordinator orchestrating drag-to-snap, BSP insertion, TabStack merge/swap, and resize drags (P3-5).
extension AppContainer {
    func handleDragEvent(_ event: DragInteractionEvent) {
        var readyHoverTargetID: WindowID?
        var completedHoverTargetID: WindowID?
        switch event.kind {
        case .began, .moved:
            isDragInteractionActive = true
            clearStageSwitchSettleWindow()
        case .ended:
            isDragInteractionActive = false
            readyHoverTargetID = nativeStackHoverReadyTargetWindowID
            completedHoverTargetID = nativeStackHoverCompletedTargetWindowID
            nativeStackHoverTask?.cancel()
            nativeStackHoverTask = nil
            nativeStackHoverTargetWindowID = nil
            nativeStackHoverReadyTargetWindowID = nil
            nativeStackHoverCompletedTargetWindowID = nil
        case .cancelled:
            isDragInteractionActive = false
            nativeStackHoverTask?.cancel()
            nativeStackHoverTask = nil
            nativeStackHoverTargetWindowID = nil
            nativeStackHoverReadyTargetWindowID = nil
            nativeStackHoverCompletedTargetWindowID = nil
        }

        if event.kind == .cancelled {
            stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)
            snapOverlayController.dismiss()
            bspInsertionOverlayController.dismiss()
            bspResizeGhostOverlayController.dismiss()
            tabStackDropOverlayController.dismiss()
            presetPaneTabOverlayController.clearAllDropHighlights()
            return
        }

        let monitors = monitorManager.connectedMonitors()
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
        let appKitLocation = CGPoint(x: event.location.x, y: primaryHeight - event.location.y)

        // StagesBar hot-edge drag reveal & drop onto a Stage card (P1-4 / #22).
        if event.kind == .moved || event.kind == .began {
            stagesBarController.handleCursorMoved(toAppKitPoint: appKitLocation)
        }
        if stagesBarController.visibilityState.isVisible,
           let panelFrame = stagesBarController.activePanel?.frame,
           panelFrame.contains(appKitLocation) {
            let stageCards = stagesBarController.cards
            let hoveredStageID = Self.stagesBarCardID(
                atAppKitPoint: appKitLocation,
                panelFrame: panelFrame,
                cards: stageCards,
                edge: stagesBarController.configuration.edge
            )
            let isOptionShare = event.modifiers.contains(.option) || NSEvent.modifierFlags.contains(.option)

            if event.kind == .began || event.kind == .moved {
                stagesBarController.setExternalDropTarget(stageID: hoveredStageID, optionShare: isOptionShare)
                nativeStackHoverTask?.cancel()
                nativeStackHoverTask = nil
                nativeStackHoverTargetWindowID = nil
                nativeStackHoverReadyTargetWindowID = nil
                snapOverlayController.dismiss()
                bspInsertionOverlayController.dismiss()
                tabStackDropOverlayController.dismiss()
                presetPaneTabOverlayController.clearAllDropHighlights()
                return
            } else if event.kind == .ended {
                stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)
                let draggedID = WindowID(event.window.windowID)
                if let targetStageID = hoveredStageID {
                    let sourceDisplayKey = activeMonitor(for: draggedID)?.stableKey
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if isOptionShare {
                            try? await self.stageManager.shareWindow(draggedID, toStageID: targetStageID, atZIndex: nil)
                        } else {
                            try? await self.stageManager.moveWindow(draggedID, toStageID: targetStageID, atZIndex: nil)
                            if self.preferencesStore.stageSwitchOnSend,
                               !self.stageManager.isStageVisibleOnAnyDisplay(targetStageID) {
                                let scope = self.resolvedSendSwitchScope(
                                    forWindowID: draggedID,
                                    targetStageID: targetStageID,
                                    sourceDisplayKey: sourceDisplayKey
                                )
                                _ = try? await self.stageManager.switchToStage(targetStageID, scope: scope, reason: .userAction)
                            }
                        }
                    }
                }
                snapOverlayController.dismiss()
                bspInsertionOverlayController.dismiss()
                tabStackDropOverlayController.dismiss()
                presetPaneTabOverlayController.clearAllDropHighlights()
                return
            }
        } else {
            stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)
        }

        // TabStack dual-target pane drop handling (#2: Join as Tab / Drop to Swap / Edge Split %).
        if let monForTab = monitorManager.monitor(containingCGPoint: event.location) ?? monitors.first(where: \.isMain) ?? monitors.first,
           let activeForTab = stageManager.activeStage(forDisplayKey: monForTab.stableKey) ?? stageManager.activeStage,
           windowBehaviorRules.resolvedDisplayMode(for: monForTab.stableKey, stageMode: activeForTab.mode) == .tabbedLayout {
            let draggedID = WindowID(event.window.windowID)
            let isOptionHeld = event.modifiers.contains(.option) || (NSApp != nil && NSEvent.modifierFlags.contains(.option))
            let sourceOverlayPaneID = presetPaneTabOverlayController.paneID(containingWindowID: draggedID)
                ?? overlayToRealPaneID.first(where: { entry in
                    let sdKey = StageDisplayKey(
                        stageID: (stageManager.activeStage(forDisplayKey: entry.value.displayKey) ?? activeForTab).id,
                        displayKey: entry.value.displayKey
                    )
                    return bentoPaneStatesByStageDisplay[sdKey]?[entry.value.realPaneID]?.windowIDs.contains(draggedID) == true
                })?.key
            let requireIntentionalDockZone = (sourceOverlayPaneID == nil)
                && (preferencesStore.tabStackNewWindowPlacement == .keepFloating
                    || windowBehaviorRules.runtimeWindowBehaviorOverride(for: draggedID) == .keepFloating)
            let clampedTabPoint: CGPoint
            if event.location.y < monForTab.safeAreaFrame.minY {
                clampedTabPoint = CGPoint(x: event.location.x, y: monForTab.safeAreaFrame.minY + 2)
            } else {
                clampedTabPoint = event.location
            }
            let directPaneID = presetPaneTabOverlayController.paneID(containingCGPoint: event.location)
            let effectiveTabPoint = (directPaneID != nil) ? event.location : clampedTabPoint
            let resolvedTargetPaneID = directPaneID ?? presetPaneTabOverlayController.paneID(containingCGPoint: clampedTabPoint)

            if requireIntentionalDockZone && (event.kind == .began || event.kind == .moved) && resolvedTargetPaneID != nil {
                if !presetPaneTabOverlayController.forceRevealTabBarsForDrag {
                    presetPaneTabOverlayController.forceRevealTabBarsForDrag = true
                    refreshActiveOverlaysFromStoredState()
                }
            }

            if let targetOverlayPaneID = resolvedTargetPaneID,
               let resolvedDrop = resolveTabStackDrop(
                   atCGPoint: effectiveTabPoint,
                   targetOverlayPaneID: targetOverlayPaneID,
                   sourceOverlayPaneID: sourceOverlayPaneID,
                   optionPressed: isOptionHeld,
                   active: activeForTab,
                   requireIntentionalDockZone: requireIntentionalDockZone
               ) {
                let isSelfPaneNoOpDrop: Bool = {
                    guard sourceOverlayPaneID == targetOverlayPaneID else { return false }
                    if resolvedDrop.resolution.highlight == .joinAsTab {
                        return true
                    }
                    let resolvedSource = resolveOverlayPaneContext(overlayPaneID: targetOverlayPaneID, active: activeForTab)
                    let sourcePresetLocked = resolvedSource.flatMap { src -> Bool? in
                        let effMode = windowBehaviorRules.resolvedDisplayMode(for: src.monitor.stableKey, stageMode: src.stage.mode)
                        return resolvedPresetAndTabConfig(for: src.stage, displayKey: src.monitor.stableKey, effectiveMode: effMode)?.preset.isLockedStructure
                    } ?? false
                    let sourceWindowCount = resolvedSource.flatMap {
                        bentoPaneStatesByStageDisplay[$0.sdKey]?[$0.realPaneID]?.windowIDs.count
                    } ?? 0
                    return sourcePresetLocked || sourceWindowCount <= 1
                }()
                if isSelfPaneNoOpDrop {
                    presetPaneTabOverlayController.clearAllDropHighlights()
                    tabStackDropOverlayController.dismiss()
                    snapOverlayController.dismiss()
                    bspInsertionOverlayController.dismiss()
                    if event.kind == .ended && !desktopExposureMonitor.isExposureActive {
                        Task { @MainActor [weak self] in
                            await self?.retileActiveStage(forceInNativeMode: false, recordUndo: false)
                        }
                    }
                    return
                }
                switch event.kind {
                case .began, .moved:
                    presetPaneTabOverlayController.clearDropHighlights(except: targetOverlayPaneID)
                    presetPaneTabOverlayController.setDropHighlight(
                        Self.overlayHighlight(from: resolvedDrop.resolution.highlight),
                        forPane: targetOverlayPaneID
                    )
                    let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitors)
                    tabStackDropOverlayController.showDropPreview(
                        for: resolvedDrop.resolution,
                        pane: resolvedDrop.pane,
                        primaryDisplayHeight: primaryHeight,
                        language: preferencesStore.languageOverride
                    )
                case .ended:
                    presetPaneTabOverlayController.clearAllDropHighlights()
                    tabStackDropOverlayController.dismiss()
                    let res = resolvedDrop.resolution
                    Task { @MainActor [weak self] in
                        await self?.executeTabStackDropResolution(
                            res,
                            draggedWindowID: draggedID,
                            sourceOverlayPaneID: sourceOverlayPaneID,
                            targetOverlayPaneID: targetOverlayPaneID
                        )
                    }
                case .cancelled:
                    presetPaneTabOverlayController.clearAllDropHighlights()
                    tabStackDropOverlayController.dismiss()
                }
                snapOverlayController.dismiss()
                bspInsertionOverlayController.dismiss()
                return
            }
            if event.kind != .began && event.kind != .moved || !requireIntentionalDockZone || resolvedTargetPaneID == nil {
                presetPaneTabOverlayController.clearAllDropHighlights()
            } else {
                presetPaneTabOverlayController.clearDropHighlights(except: nil)
            }
            tabStackDropOverlayController.dismiss()
            snapOverlayController.dismiss()
            bspInsertionOverlayController.dismiss()
            return
        } else {
            presetPaneTabOverlayController.clearAllDropHighlights()
            tabStackDropOverlayController.dismiss()
        }

        // P2-4 / #14: NativeStack drag-stacking & hover-delay stacking in Native mode.
        if preferencesStore.nativeStackEnabled,
           !preferencesStore.tilingAutoBSPEnabled,
           let monForNative = monitorManager.monitor(containingCGPoint: event.location) ?? monitors.first(where: \.isMain) ?? monitors.first,
           let activeForNative = stageManager.activeStage(forDisplayKey: monForNative.stableKey) ?? stageManager.activeStage,
           windowBehaviorRules.resolvedDisplayMode(for: monForNative.stableKey, stageMode: activeForNative.mode) == .native {
            let draggedID = WindowID(event.window.windowID)
            let activeSet = Set(activeForNative.windows)
            let modifierActive = Self.matchesNativeStackModifier(
                preferencesStore.nativeStackModifier,
                modifiers: event.modifiers
            )
            let zOrderRanks = Dictionary(
                activeForNative.zOrderWindowIDs.enumerated().map { ($0.element, $0.offset) },
                uniquingKeysWith: { first, _ in first }
            )
            let hitTarget = windowTracker.windows
                .enumerated()
                .filter { _, win in
                    win.windowID != draggedID
                        && activeSet.contains(win.windowID)
                        && !win.isMinimized
                        && !win.isHiddenByApp
                        && win.frame.contains(event.location)
                }
                .min { lhs, rhs in
                    let leftRank = zOrderRanks[lhs.element.windowID] ?? Int.max
                    let rightRank = zOrderRanks[rhs.element.windowID] ?? Int.max
                    if leftRank != rightRank {
                        return leftRank < rightRank
                    }
                    return lhs.offset < rhs.offset
                }?
                .element
            if let targetWindow = hitTarget {
                let targetID = targetWindow.windowID
                if event.kind == .moved || event.kind == .began {
                    if modifierActive || preferencesStore.nativeStackHoverEnabled {
                        if nativeStackHoverTargetWindowID != targetID {
                            nativeStackHoverTask?.cancel()
                            nativeStackHoverTargetWindowID = targetID
                            nativeStackHoverReadyTargetWindowID = nil
                            nativeStackHoverCompletedTargetWindowID = nil
                            if preferencesStore.nativeStackHoverEnabled && !modifierActive {
                                let rawDelay = preferencesStore.nativeStackHoverDelay
                                let delay = rawDelay.isFinite ? max(0.0, rawDelay) : 0.0
                                nativeStackHoverTask = Task { @MainActor [weak self] in
                                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                                    guard let self,
                                          !Task.isCancelled,
                                          self.isDragInteractionActive,
                                          self.nativeStackHoverTargetWindowID == targetID,
                                          !self.desktopExposureMonitor.isExposureActive else {
                                        return
                                    }
                                    self.nativeStackHoverReadyTargetWindowID = targetID
                                    self.nativeStackHoverCompletedTargetWindowID = targetID
                                    _ = await self.stackNativeTabGroup(draggedWindowID: draggedID, onto: targetID)
                                }
                            }
                        }
                    }
                } else if event.kind == .ended
                            && (modifierActive || readyHoverTargetID == targetID)
                            && completedHoverTargetID != targetID
                            && !desktopExposureMonitor.isExposureActive {
                    snapOverlayController.dismiss()
                    bspInsertionOverlayController.dismiss()
                    Task { @MainActor [weak self] in
                        _ = await self?.stackNativeTabGroup(draggedWindowID: draggedID, onto: targetID)
                    }
                    return
                }
            } else {
                nativeStackHoverTask?.cancel()
                nativeStackHoverTask = nil
                nativeStackHoverTargetWindowID = nil
                nativeStackHoverReadyTargetWindowID = nil
                nativeStackHoverCompletedTargetWindowID = nil
            }
        } else {
            nativeStackHoverTask?.cancel()
            nativeStackHoverTask = nil
            nativeStackHoverTargetWindowID = nil
            nativeStackHoverReadyTargetWindowID = nil
            nativeStackHoverCompletedTargetWindowID = nil
        }

        guard preferencesStore.dragToSnapEnabled || preferencesStore.dragToTileEnabled else {
            snapOverlayController.dismiss()
            bspInsertionOverlayController.dismiss()
            return
        }
        guard let monitor = monitorManager.monitor(containingCGPoint: event.location) ?? monitors.first(where: \.isMain) ?? monitors.first else {
            snapOverlayController.dismiss()
            bspInsertionOverlayController.dismiss()
            return
        }
        let activeForMonitor = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? stageManager.activeStage
        let effectiveModeForMonitor = activeForMonitor.map {
            windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: $0.mode)
        } ?? .native
        let hitMods = SnapHitModifiers(shortcutModifiers: event.modifiers)
        let resolvedZone = (preferencesStore.dragToSnapEnabled && effectiveModeForMonitor == .native)
            ? snapEngine.resolveZone(atCGPoint: event.location, in: monitor, modifiers: hitMods)
            : nil

        if let resolvedZone {
            bspInsertionOverlayController.dismiss()
            switch event.kind {
            case .began, .moved:
                snapOverlayController.showPreview(zone: resolvedZone, on: monitor, primaryDisplayHeight: primaryHeight)
            case .ended:
                snapOverlayController.dismiss()
                if !desktopExposureMonitor.isExposureActive,
                   let activeForMonitor = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? stageManager.activeStage,
                   windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: activeForMonitor.mode) == .native {
                    let wid = WindowID(event.window.windowID)
                    let frame = snapEngine.targetFrame(
                        for: resolvedZone,
                        in: monitor,
                        spacingOverride: effectiveSnapSpacingOverride(for: monitor)
                    )
                    Task { @MainActor [weak self] in
                        guard let self, !self.desktopExposureMonitor.isExposureActive else { return }
                        _ = try? await self.windowAccessibility.applyFrame(frame, to: wid, animated: false)
                    }
                }
            case .cancelled:
                snapOverlayController.dismiss()
            }
            return
        }

        snapOverlayController.dismiss()

        guard preferencesStore.dragToTileEnabled,
              let insertionPlan = resolveBSPInsertionPlan(
                  at: event.location,
                  draggedWindowID: WindowID(event.window.windowID),
                  on: monitor
              ) else {
            bspInsertionOverlayController.dismiss()
            return
        }

        switch event.kind {
        case .began, .moved:
            bspInsertionOverlayController.showInsertion(
                targetLeafCGFrame: insertionPlan.targetLeafFrame,
                axis: insertionPlan.axis,
                slot: insertionPlan.slot,
                ratio: 0.5,
                gap: insertionPlan.gap,
                primaryDisplayHeight: primaryHeight
            )
        case .ended:
            bspInsertionOverlayController.dismiss()
            if !desktopExposureMonitor.isExposureActive {
                let draggedID = WindowID(event.window.windowID)
                Task { @MainActor [weak self] in
                    await self?.commitBSPInsertion(
                        windowID: draggedID,
                        targetLeafID: insertionPlan.targetLeafID,
                        axis: insertionPlan.axis,
                        slot: insertionPlan.slot,
                        stageID: insertionPlan.stageID,
                        monitor: monitor
                    )
                }
            }
        case .cancelled:
            bspInsertionOverlayController.dismiss()
        }
    }


    // MARK: - Overlay Lifecycle Helpers (Observation #15)

    struct BSPInsertionPlan {
        let stageID: StageID
        let targetLeafID: WindowID
        let targetLeafFrame: CGRect
        let axis: TileSplitAxis
        let slot: TileChildSlot
        let gap: CGFloat
    }

    func resolveBSPInsertionPlan(
        at location: CGPoint,
        draggedWindowID: WindowID,
        on monitor: MonitorSnapshot
    ) -> BSPInsertionPlan? {
        guard let active = stageManager.activeStage else {
            return nil
        }
        let targetStage = stageManager.activeStage(forDisplayKey: monitor.stableKey) ?? active
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: targetStage.mode)
        let allowsBSPInsertion = (effectiveMode == .bentoBox && preferencesStore.dragToTileEnabled)
            || (effectiveMode == .native && preferencesStore.tilingAutoBSPEnabled && preferencesStore.dragToTileEnabled)
        guard allowsBSPInsertion else {
            return nil
        }
        let sdKey = StageDisplayKey(stageID: targetStage.id, displayKey: monitor.stableKey)
        let existingTree = tileTreesByStageDisplay[sdKey]
        let tree = existingTree ?? ensuredTileTree(for: targetStage, monitor: monitor)
        if tree.root == nil {
            return nil
        }
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)
        let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
        let frames = tileEngine.resolveFrames(tree: tree, in: tileRect, gap: gap)
        let candidateFrames = frames.filter { $0.key != draggedWindowID }
        let searchFrames = candidateFrames.isEmpty ? frames : candidateFrames
        guard !searchFrames.isEmpty else { return nil }

        let target: (key: WindowID, value: CGRect)
        if let hit = searchFrames.first(where: { $0.value.contains(location) }) {
            target = (hit.key, hit.value)
        } else if let focused = tree.focusedWindowID, let frame = searchFrames[focused] {
            target = (focused, frame)
        } else if let first = searchFrames.min(by: { $0.key.rawValue < $1.key.rawValue }) {
            target = (first.key, first.value)
        } else {
            return nil
        }

        let rect = target.value
        let width = max(1, rect.width)
        let height = max(1, rect.height)
        let isFloatingPopupInTileGrid = (effectiveMode == .bentoBox)
            && !tree.allWindowIDs.contains(draggedWindowID)
            && (preferencesStore.tabStackNewWindowPlacement == .keepFloating
                || windowBehaviorRules.runtimeWindowBehaviorOverride(for: draggedWindowID) == .keepFloating)
        if isFloatingPopupInTileGrid {
            guard rect.contains(location) else { return nil }
            let horizBand = min(width * 0.25, 88.0)
            let vertBand = min(height * 0.25, 88.0)
            let distLeftPx = location.x - rect.minX
            let distRightPx = rect.maxX - location.x
            let distTopPx = location.y - rect.minY
            let distBottomPx = rect.maxY - location.y
            let nearEdge = min(distLeftPx, distRightPx) <= horizBand
                || min(distTopPx, distBottomPx) <= vertBand
            guard nearEdge else { return nil }
        }
        let normX = min(max(0, (location.x - rect.minX) / width), 1)
        let normY = min(max(0, (location.y - rect.minY) / height), 1)
        let distLeft = normX
        let distRight = 1.0 - normX
        let distTop = normY
        let distBottom = 1.0 - normY
        let minHoriz = min(distLeft, distRight)
        let minVert = min(distTop, distBottom)

        let axis: TileSplitAxis
        let slot: TileChildSlot
        if minHoriz <= minVert {
            axis = .horizontal
            slot = distLeft <= distRight ? .first : .second
        } else {
            axis = .vertical
            slot = distTop <= distBottom ? .first : .second
        }
        return BSPInsertionPlan(
            stageID: targetStage.id,
            targetLeafID: target.key,
            targetLeafFrame: rect,
            axis: axis,
            slot: slot,
            gap: gap
        )
    }

    func transferDroppedWindowOwnershipIfNeeded(
        _ windowID: WindowID,
        to targetStage: Stage,
        on targetMonitor: MonitorSnapshot,
        targetFrame: CGRect?
    ) async {
        if !targetStage.windows.contains(windowID) {
            let priorStageIDs = stageManager.stagesContaining(windowID: windowID)
                .map(\.id)
                .filter { $0 != targetStage.id }
            isSuppressingAssignmentLayoutSync = true
            defer { isSuppressingAssignmentLayoutSync = false }
            restoreTabStackAlphaAndUnhide(windowID)
            let dragGroupPartners = removeWindowFromNativeTabGroup(
                windowID,
                asClosed: false,
                applyPartnerFramesImmediately: false
            )
            if !dragGroupPartners.isEmpty {
                await applyTargetFrames(dragGroupPartners)
            }
            for priorStageID in priorStageIDs {
                pruneStageLayoutState(forWindowID: windowID, inStageID: priorStageID)
                if var stageFrames = savedNativeFramesByStage[priorStageID],
                   stageFrames.removeValue(forKey: windowID) != nil {
                    if stageFrames.isEmpty {
                        savedNativeFramesByStage.removeValue(forKey: priorStageID)
                    } else {
                        savedNativeFramesByStage[priorStageID] = stageFrames
                    }
                }
            }
            try? await stageManager.moveWindow(
                windowID,
                toStageID: targetStage.id,
                atZIndex: nil,
                performVisibilityTransition: false
            )
        }
        if let targetFrame {
            stageManager.updateWindowFrameRecord(
                windowID,
                inStageID: targetStage.id,
                frame: PersistedRect(targetFrame),
                displayKey: targetMonitor.stableKey
            )
        }
        stageManager.recordFocusedWindow(
            windowID,
            inStageID: targetStage.id,
            displayKey: targetMonitor.stableKey
        )
    }

    func commitBSPInsertion(
        windowID: WindowID,
        targetLeafID: WindowID,
        axis: TileSplitAxis,
        slot: TileChildSlot,
        stageID: StageID,
        monitor: MonitorSnapshot
    ) async {
        guard !desktopExposureMonitor.isExposureActive,
              let stage = stageManager.stage(for: stageID) else {
            return
        }
        let sdKey = StageDisplayKey(stageID: stage.id, displayKey: monitor.stableKey)
        var tree = ensuredTileTree(for: stage, monitor: monitor)
        pushUndoSnapshot(reason: "bspInsert", for: stage)
        if windowBehaviorRules.runtimeWindowBehaviorOverride(for: windowID) == .keepFloating {
            windowBehaviorRules.setWindowFloating(false, windowID: windowID)
        }
        if windowID != targetLeafID {
            _ = tileEngine.removeWindow(windowID, from: &tree)
        }
        tileEngine.insertWindow(
            windowID,
            into: &tree,
            targetWindowID: targetLeafID,
            placement: .split(axis: axis, slot: slot),
            ratio: 0.5
        )
        tileTreesByStageDisplay[sdKey] = tree
        for (otherSDKey, var otherTree) in tileTreesByStageDisplay
        where otherSDKey.stageID == stage.id && otherSDKey.displayKey != monitor.stableKey {
            if tileEngine.removeWindow(windowID, from: &otherTree) {
                tileTreesByStageDisplay[otherSDKey] = otherTree
            }
        }
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: stage.mode)
        let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
        let resolvedFrames = tileEngine.resolveFrames(tree: tree, in: tileRect, gap: gap)
        let transferProtectedIDs: Set<WindowID> = [windowID]
        stageManager.beginCrossDisplayTransferProtection(for: transferProtectedIDs)
        defer { stageManager.endCrossDisplayTransferProtection(for: transferProtectedIDs) }
        await transferDroppedWindowOwnershipIfNeeded(
            windowID,
            to: stage,
            on: monitor,
            targetFrame: resolvedFrames[windowID]
        )
        refreshActiveOverlaysFromStoredState()
        await applyTargetFrames(resolvedFrames)
        let monitors = activeNonMirroredMonitors()
        if let targetFrame = resolvedFrames[windowID],
           windowTracker.window(for: windowID).flatMap({ resolvedMonitor(for: $0, in: monitors)?.stableKey }) != monitor.stableKey {
            if preferencesStore.springAnimationEnabled {
                _ = try? await windowAccessibility.applyFrame(targetFrame, to: windowID, animated: false)
            }
            await windowTracker.refreshNow()
        }
        lastRetileStructureSignature = currentLayoutSignature()
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func resolveOverlaySplitContext(
        overlaySplitID: UUID,
        active: Stage
    ) -> (monitor: MonitorSnapshot, stage: Stage, sdKey: StageDisplayKey, realSplitID: UUID)? {
        if let mapped = overlayToRealSplitID[overlaySplitID],
           let mon = monitor(forDisplayKey: mapped.displayKey) {
            let stageForMon = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
            return (mon, stageForMon, StageDisplayKey(stageID: stageForMon.id, displayKey: mon.stableKey), mapped.realSplitID)
        }
        guard let fallback = activeMonitor(for: active.focusedWindowID ?? active.windows.first) else {
            return nil
        }
        let stageForMon = stageManager.activeStage(forDisplayKey: fallback.stableKey) ?? active
        return (fallback, stageForMon, StageDisplayKey(stageID: stageForMon.id, displayKey: fallback.stableKey), overlaySplitID)
    }

    func resolveOverlayPaneContext(
        overlayPaneID: UUID,
        active: Stage,
        fallbackWindowID: WindowID? = nil
    ) -> (monitor: MonitorSnapshot, stage: Stage, sdKey: StageDisplayKey, realPaneID: UUID)? {
        if let mapped = overlayToRealPaneID[overlayPaneID],
           let mon = monitor(forDisplayKey: mapped.displayKey) {
            let stageForMon = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
            return (mon, stageForMon, StageDisplayKey(stageID: stageForMon.id, displayKey: mon.stableKey), mapped.realPaneID)
        }
        guard let fallback = activeMonitor(for: fallbackWindowID ?? active.focusedWindowID ?? active.windows.first) else {
            return nil
        }
        let stageForMon = stageManager.activeStage(forDisplayKey: fallback.stableKey) ?? active
        return (fallback, stageForMon, StageDisplayKey(stageID: stageForMon.id, displayKey: fallback.stableKey), overlayPaneID)
    }

    func previewSplitResizeGhost(splitID: UUID, ratio: CGFloat) {
        guard !desktopExposureMonitor.isExposureActive,
              let active = stageManager.activeStage,
              let resolved = resolveOverlaySplitContext(overlaySplitID: splitID, active: active) else {
            bspResizeGhostOverlayController.dismiss()
            return
        }
        guard preferencesStore.ghostFramePreviewEnabled else {
            bspResizeGhostOverlayController.dismiss()
            Task { @MainActor [weak self] in
                await self?.commitSplitResizeLive(splitID: splitID, ratio: ratio)
            }
            return
        }
        let monitor = resolved.monitor
        let targetStage = resolved.stage
        let sdKey = resolved.sdKey
        let realSplitID = resolved.realSplitID
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: targetStage.mode)
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)
        let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: monitorManager.connectedMonitors())
        let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })

        switch effectiveMode {
        case .native, .bentoBox:
            let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
            guard var previewTree = tileTreesByStageDisplay[sdKey] else { return }
            guard tileEngine.resizeSplit(splitID: realSplitID, newRatio: ratio, in: &previewTree, safeArea: tileRect, gap: gap) != nil else {
                return
            }
            let previewFrames = tileEngine.resolveFrames(tree: previewTree, in: tileRect, gap: gap)
            let targets: [BSPResizeGhostTarget] = previewFrames.map { wid, frame in
                let win = trackedByID[wid]
                return BSPResizeGhostTarget(
                    cgFrame: frame,
                    label: win?.title,
                    appName: win?.appName,
                    bundleIdentifier: win?.bundleIdentifier
                )
            }
            bspResizeGhostOverlayController.showGhostTargets(targets, primaryDisplayHeight: primaryHeight)

        case .tabbedLayout:
            guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: monitor.stableKey, effectiveMode: effectiveMode),
                  !config.preset.isLockedStructure else {
                return
            }
            var previewPreset = config.preset
            guard (try? bentoSolver.resizeSplit(splitID: realSplitID, newRatio: Double(ratio), in: &previewPreset)) != nil else {
                return
            }
            let paneStates = bentoPaneStatesByStageDisplay[sdKey] ?? bentoSolver.initialPaneStates(for: previewPreset)
            let solved = bentoSolver.solve(
                preset: previewPreset,
                in: safeArea,
                gap: gap,
                paneStates: paneStates,
                tabBarConfig: currentTabBarLayoutConfig(
                    for: config.preset,
                    reserveOverride: config.reserveTabBarSpace,
                    heightOverride: config.tabBarHeight
                )
            )
            let targets: [BSPResizeGhostTarget] = solved.panes.map { pane in
                let activeWin = pane.activeWindowID.flatMap { trackedByID[$0] }
                return BSPResizeGhostTarget(
                    cgFrame: pane.frame,
                    label: activeWin?.title ?? pane.runtime.title,
                    appName: activeWin?.appName,
                    bundleIdentifier: activeWin?.bundleIdentifier
                )
            }
            bspResizeGhostOverlayController.showGhostTargets(targets, primaryDisplayHeight: primaryHeight)
        }
    }

    func clearPendingSplitResizeSession(splitID: UUID) {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlaySplitContext(overlaySplitID: splitID, active: active) else {
            return
        }
        pendingSplitResizeUndoBySDKey.removeValue(forKey: resolved.sdKey)
    }

    func beginLiveSplitResizeSessionIfNeeded(splitID: UUID, forceReset: Bool = false) {
        guard !desktopExposureMonitor.isExposureActive,
              let active = stageManager.activeStage,
              let resolved = resolveOverlaySplitContext(overlaySplitID: splitID, active: active) else {
            return
        }
        if forceReset {
            pendingSplitResizeUndoBySDKey.removeValue(forKey: resolved.sdKey)
        }
        guard pendingSplitResizeUndoBySDKey[resolved.sdKey] == nil else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        let reason = (effectiveMode == .tabbedLayout) ? "bentoResizeSplit" : "resizeSplit"
        guard let captured = makeUndoSnapshotAndState(reason: reason, for: targetStage) else {
            return
        }
        let previousTree = tileTreesByStageDisplay[resolved.sdKey]
        let previousPreset = tabbedPresetStore.assignedPreset(for: targetStage.id)
            ?? tabbedPresetStore.allPresets().first
        pendingSplitResizeUndoBySDKey[resolved.sdKey] = PendingSplitResizeBaseline(
            stageID: targetStage.id,
            sdKey: resolved.sdKey,
            previousTree: previousTree,
            previousPreset: previousPreset,
            snapshot: captured.snapshot,
            multiState: captured.multiState
        )
    }

    /// Applies immediate window resizing without pushing an undo snapshot per drag delta (#3).
    func commitSplitResizeLive(splitID: UUID, ratio: CGFloat) async {
        guard !desktopExposureMonitor.isExposureActive,
              let active = stageManager.activeStage,
              let resolved = resolveOverlaySplitContext(overlaySplitID: splitID, active: active) else {
            return
        }
        let monitor = resolved.monitor
        let targetStage = resolved.stage
        let sdKey = resolved.sdKey
        let realSplitID = resolved.realSplitID
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: targetStage.mode)
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)

        switch effectiveMode {
        case .native, .bentoBox:
            let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
            guard var tree = tileTreesByStageDisplay[sdKey],
                  tileEngine.resizeSplit(splitID: realSplitID, newRatio: ratio, in: &tree, safeArea: tileRect, gap: gap) != nil else {
                return
            }
            beginLiveSplitResizeSessionIfNeeded(splitID: splitID)
            tileTreesByStageDisplay[sdKey] = tree
            let targets = tileEngine.resolveFrames(tree: tree, in: tileRect, gap: gap)
            syncManagedPaneTargetsAfterSplitResize(
                targets: targets,
                stageID: targetStage.id,
                displayKey: monitor.stableKey,
                monitorSafeArea: monitor.safeAreaFrame,
                effectiveMode: effectiveMode
            )
            await applyTargetFrames(targets)

        case .tabbedLayout:
            guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: monitor.stableKey, effectiveMode: effectiveMode),
                  !config.preset.isLockedStructure else {
                return
            }
            let basePreset = tabbedPresetStore.assignedPreset(for: targetStage.id)
                ?? tabbedPresetStore.allPresets().first
                ?? config.preset
            var resizedPreset = basePreset
            guard (try? bentoSolver.resizeSplit(splitID: realSplitID, newRatio: Double(ratio), in: &resizedPreset)) != nil else {
                return
            }
            beginLiveSplitResizeSessionIfNeeded(splitID: splitID)
            var preset = basePreset.isBuiltIn
                ? isolatedEditablePreset(from: basePreset, forStageID: targetStage.id)
                : basePreset
            preset.rootNode = resizedPreset.rootNode
            try? tabbedPresetStore.upsertPreset(preset, persist: true)
            if preset.id != basePreset.id {
                try? tabbedPresetStore.assignPreset(preset.id, to: targetStage.id, persist: true)
            }
            syncLastKnownBentoPreset(preset, primaryStageID: targetStage.id)

            let monitors = activeNonMirroredMonitors()
            var targets: [WindowID: CGRect] = [:]
            for mon in monitors {
                let monStage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
                let monSDKey = StageDisplayKey(stageID: monStage.id, displayKey: mon.stableKey)
                let monMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
                guard monMode == .bentoBox || monMode == .tabbedLayout,
                      let monConfig = resolvedPresetAndTabConfig(for: monStage, displayKey: mon.stableKey, effectiveMode: monMode),
                      monSDKey == sdKey || monStage.id == targetStage.id || monConfig.preset.id == preset.id else {
                    continue
                }
                var solvedPreset = (monSDKey == sdKey) ? preset : monConfig.preset
                if let overrideBounds = canvasBoundsOverrideByStageDisplay[monSDKey] {
                    solvedPreset.canvasBounds = BentoPreset.clampCanvasBounds(overrideBounds)
                }
                let (monSafeArea, monGap) = effectiveLayoutSafeArea(for: mon)
                let monPaneStates = bentoPaneStatesByStageDisplay[monSDKey] ?? bentoSolver.initialPaneStates(for: solvedPreset)
                let monSolved = bentoSolver.solve(
                    preset: solvedPreset,
                    in: monSafeArea,
                    gap: monGap,
                    paneStates: monPaneStates,
                    tabBarConfig: currentTabBarLayoutConfig(
                        for: solvedPreset,
                        reserveOverride: monConfig.reserveTabBarSpace,
                        heightOverride: monConfig.tabBarHeight
                    )
                )
                var monTargets: [WindowID: CGRect] = [:]
                for mutation in monSolved.windowMutations {
                    monTargets[mutation.windowID] = mutation.frame
                    targets[mutation.windowID] = mutation.frame
                }
                syncManagedPaneTargetsAfterSplitResize(
                    targets: monTargets,
                    stageID: monStage.id,
                    displayKey: mon.stableKey,
                    monitorSafeArea: mon.safeAreaFrame,
                    effectiveMode: monMode
                )
            }
            await applyTargetFrames(targets)
        }
    }

    func commitSplitResize(splitID: UUID, ratio: CGFloat) async {
        guard !desktopExposureMonitor.isExposureActive,
              let active = stageManager.activeStage,
              let resolved = resolveOverlaySplitContext(overlaySplitID: splitID, active: active) else {
            return
        }
        let monitor = resolved.monitor
        let targetStage = resolved.stage
        let sdKey = resolved.sdKey
        let realSplitID = resolved.realSplitID
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: targetStage.mode)
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)

        switch effectiveMode {
        case .native, .bentoBox:
            let tileRect = effectiveTileGridCanvasRect(for: sdKey, effectiveMode: effectiveMode, in: safeArea)
            guard var tree = tileTreesByStageDisplay[sdKey] else {
                pendingSplitResizeUndoBySDKey.removeValue(forKey: sdKey)
                return
            }
            let currentTree = tree
            guard tileEngine.resizeSplit(splitID: realSplitID, newRatio: ratio, in: &tree, safeArea: tileRect, gap: gap) != nil else {
                pendingSplitResizeUndoBySDKey.removeValue(forKey: sdKey)
                return
            }
            let pendingBaseline = pendingSplitResizeUndoBySDKey.removeValue(forKey: sdKey)
            let baselineTree = pendingBaseline?.previousTree ?? currentTree
            let didChangeFromBaseline = (tree != baselineTree)
            let didChangeFromCurrent = (tree != currentTree)
            guard didChangeFromBaseline || didChangeFromCurrent else {
                return
            }
            if didChangeFromBaseline {
                if let pendingBaseline {
                    pushCapturedUndoSnapshot(pendingBaseline.snapshot, multiState: pendingBaseline.multiState)
                } else {
                    pushUndoSnapshot(reason: "resizeSplit", for: targetStage)
                }
            }
            tileTreesByStageDisplay[sdKey] = tree
            let targets = tileEngine.resolveFrames(tree: tree, in: tileRect, gap: gap)
            syncManagedPaneTargetsAfterSplitResize(
                targets: targets,
                stageID: targetStage.id,
                displayKey: monitor.stableKey,
                monitorSafeArea: monitor.safeAreaFrame,
                effectiveMode: effectiveMode
            )
            refreshActiveOverlaysFromStoredState()
            await applyTargetFrames(targets)

        case .tabbedLayout:
            guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: monitor.stableKey, effectiveMode: effectiveMode),
                  !config.preset.isLockedStructure else {
                pendingSplitResizeUndoBySDKey.removeValue(forKey: sdKey)
                return
            }
            let basePreset = tabbedPresetStore.assignedPreset(for: targetStage.id)
                ?? tabbedPresetStore.allPresets().first
                ?? config.preset
            var resizedPreset = basePreset
            guard (try? bentoSolver.resizeSplit(splitID: realSplitID, newRatio: Double(ratio), in: &resizedPreset)) != nil else {
                pendingSplitResizeUndoBySDKey.removeValue(forKey: sdKey)
                return
            }
            let pendingBaseline = pendingSplitResizeUndoBySDKey.removeValue(forKey: sdKey)
            let baselinePreset = pendingBaseline?.previousPreset ?? basePreset
            let didChangeFromBaseline = (resizedPreset.rootNode.record != baselinePreset.rootNode.record)
            let didChangeFromCurrent = (resizedPreset.rootNode.record != basePreset.rootNode.record)
            guard didChangeFromBaseline || didChangeFromCurrent || pendingBaseline != nil else {
                return
            }
            if didChangeFromBaseline {
                if let pendingBaseline {
                    pushCapturedUndoSnapshot(pendingBaseline.snapshot, multiState: pendingBaseline.multiState)
                } else {
                    pushUndoSnapshot(reason: "bentoResizeSplit", for: targetStage)
                }
            }
            var preset = basePreset.isBuiltIn
                ? isolatedEditablePreset(from: basePreset, forStageID: targetStage.id)
                : basePreset
            preset.rootNode = resizedPreset.rootNode
            try? tabbedPresetStore.upsertPreset(preset, persist: true)
            if preset.id != basePreset.id {
                try? tabbedPresetStore.assignPreset(preset.id, to: targetStage.id, persist: true)
            }
            syncLastKnownBentoPreset(preset, primaryStageID: targetStage.id)

            let monitors = activeNonMirroredMonitors()
            let trackedByID = Dictionary(windowTracker.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
            var monitorsWithWindowsByStage: [StageID: Set<String>] = [:]
            for mon in monitors {
                let monStage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
                for wid in monStage.windows {
                    if let tracked = trackedByID[wid],
                       resolvedMonitor(for: tracked, in: monitors)?.stableKey == mon.stableKey {
                        monitorsWithWindowsByStage[monStage.id, default: []].insert(mon.stableKey)
                    }
                }
            }

            var targets: [WindowID: CGRect] = [:]
            var activePaneRaiseSpecs: [(stageID: StageID, orderedActiveWindows: [WindowID], focusedWindowID: WindowID?)] = []
            for mon in monitors {
                let monStage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? active
                let monSDKey = StageDisplayKey(stageID: monStage.id, displayKey: mon.stableKey)
                let monHasWindows = monitorsWithWindowsByStage[monStage.id]?.contains(mon.stableKey) == true
                let hasPaneWindows = bentoPaneStatesByStageDisplay[monSDKey]?.values.contains(where: { !$0.windowIDs.isEmpty }) == true
                let shouldInclude = monHasWindows
                    || hasPaneWindows
                    || monSDKey == sdKey
                    || ((monitorsWithWindowsByStage[monStage.id]?.isEmpty ?? true) && bentoPaneStatesByStageDisplay[monSDKey] != nil)
                guard shouldInclude else { continue }

                let monMode = windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
                guard monMode == .bentoBox || monMode == .tabbedLayout,
                      let monConfig = resolvedPresetAndTabConfig(for: monStage, displayKey: mon.stableKey, effectiveMode: monMode),
                      monStage.id == targetStage.id || monConfig.preset.id == preset.id else {
                    continue
                }
                let (monSafeArea, monGap) = effectiveLayoutSafeArea(for: mon)
                let monPaneStates = bentoPaneStatesByStageDisplay[monSDKey] ?? bentoSolver.initialPaneStates(for: monConfig.preset)
                let monSolved = bentoSolver.solve(
                    preset: monConfig.preset,
                    in: monSafeArea,
                    gap: monGap,
                    paneStates: monPaneStates,
                    tabBarConfig: currentTabBarLayoutConfig(
                        for: monConfig.preset,
                        reserveOverride: monConfig.reserveTabBarSpace,
                        heightOverride: monConfig.tabBarHeight
                    )
                )
                var monTargets: [WindowID: CGRect] = [:]
                for mutation in monSolved.windowMutations {
                    monTargets[mutation.windowID] = mutation.frame
                    targets[mutation.windowID] = mutation.frame
                }
                syncManagedPaneTargetsAfterSplitResize(
                    targets: monTargets,
                    stageID: monStage.id,
                    displayKey: mon.stableKey,
                    monitorSafeArea: mon.safeAreaFrame,
                    effectiveMode: monMode
                )
                let activeWindows = monConfig.preset.rootNode.allPaneIDs.compactMap { monPaneStates[$0]?.activeWindowID }
                let focusedOnMonitor = monStage.focusedWindowByDisplay[mon.stableKey] ?? monStage.focusedWindowID
                activePaneRaiseSpecs.append((stageID: monStage.id, orderedActiveWindows: activeWindows, focusedWindowID: focusedOnMonitor))
            }

            refreshActiveOverlaysFromStoredState()
            await applyTargetFrames(targets)
            await reevaluateCoveredBehindTabSiblingsIfNeeded()
            if !activePaneRaiseSpecs.isEmpty {
                await performOrSchedulePostAnimationRaise(specs: activePaneRaiseSpecs)
            }
        }
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func handlePresetSelectTab(paneID: UUID, index: Int) async {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode) else {
            return
        }
        var paneStates = bentoPaneStatesByStageDisplay[resolved.sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        if let windowIDs = paneStates[resolved.realPaneID]?.windowIDs,
           index >= 0,
           index < windowIDs.count {
            acknowledgeNotificationBadgeIfViewed(forWindowID: windowIDs[index], ignoreOverlayGuard: true)
        }
        guard (try? bentoSolver.selectTab(index: index, inPane: resolved.realPaneID, paneStates: &paneStates)) != nil else {
            return
        }
        await commitTabStackSelection(
            sdKey: resolved.sdKey,
            paneStates: paneStates,
            activeWindowID: paneStates[resolved.realPaneID]?.activeWindowID
        )
    }

    func enforceActiveTabContentFrameIfNeeded(for windowID: WindowID) async {
        guard !isShutDown,
              !desktopExposureMonitor.isExposureActive,
              !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !nativeFullscreenQuarantine.isQuarantined(windowID),
              !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: windowID),
              let rawTarget = unclampedTabContentFrameByWindowID[windowID]
                  ?? presetPaneTabOverlayController.contentFrame(forWindowID: windowID),
              rawTarget.width >= 1,
              rawTarget.height >= 1 else {
            return
        }
        let tracked = windowTracker.window(for: windowID)
        let targetFrame = nativeSpaceCoordinator.quantizeIfTerminal(
            frame: rawTarget,
            bundleIdentifier: tracked?.bundleIdentifier
        )
        let liveFrame: CGRect? = (windowAccessibility.usesLiveAXClient ? LiveWindowFrameParker.liveWindowServerFrameLookup(windowID) : nil)
            ?? tracked?.frame
        let needsUpdate: Bool
        if let liveFrame {
            needsUpdate = abs(liveFrame.origin.x - targetFrame.origin.x) > 1.0
                || abs(liveFrame.origin.y - targetFrame.origin.y) > 1.0
                || abs(liveFrame.width - targetFrame.width) > 1.0
                || abs(liveFrame.height - targetFrame.height) > 1.0
        } else {
            needsUpdate = true
        }
        guard needsUpdate else {
            _ = observedConstrainedFrameByWindowID.removeValue(forKey: windowID)
            if let mTarget = managedPaneTargetsByWindowID[windowID], isTargetCurrentlyActiveNonNative(mTarget) {
                provenConvergedPaneSizeByWindowID[windowID] = targetFrame.size
                _ = standaloneUnderflowSnapAttemptsByWindowID.removeValue(forKey: windowID)
                _ = exhaustedStandaloneUnderflowSnapByWindowID.removeValue(forKey: windowID)
            }
            return
        }

        lastRequestedFrameByWindowID[windowID] = targetFrame
        let result = try? await windowAccessibility.applyFrame(targetFrame, to: windowID, animated: false)
        if let applied = result?.appliedFrame {
            windowTracker.recordAppliedFrame(applied, for: windowID, emitSnapshotEvent: false)
            _ = recordObservedWindowFrameAfterResize(
                windowID: windowID,
                requestedFrame: targetFrame,
                actualFrame: applied,
                bundleIdentifier: tracked?.bundleIdentifier,
                fromDirectAXWrite: true
            )
        } else {
            windowTracker.recordAppliedFrame(targetFrame, for: windowID, emitSnapshotEvent: false)
        }
    }

    func completeTabStackUnminimize(
        _ windowID: WindowID,
        pid: pid_t,
        expectedEpoch: UInt64? = nil
    ) async {
        if let expectedEpoch, tabStackVisibilityEpochByWindowID[windowID] != expectedEpoch {
            return
        }
        let epochBefore = expectedEpoch ?? tabStackVisibilityEpochByWindowID[windowID]
        await windowAccessibility.unminimizeWindow(windowID, pid: pid)
        if tabStackVisibilityEpochByWindowID[windowID] == epochBefore {
            tabStackPendingUnminimizeWindowIDs.remove(windowID)
        }
    }

    @MainActor
    @discardableResult
    func completeTabStackUnpark(
        _ windowID: WindowID,
        pid: pid_t,
        originalFrame: PersistedRect,
        expectedEpoch: UInt64
    ) async -> Bool {
        let ok = await liveWindowFrameParker.restoreFrameAsync(
            windowID: windowID,
            pid: pid,
            originalFrame: originalFrame
        )
        if ok {
            windowTracker.recordAppliedFrame(originalFrame.cgRect, for: windowID, emitSnapshotEvent: false)
            try? stashJournal.removeRestoredParkedTabWindows([windowID])
            return true
        }
        if tabStackVisibilityEpochByWindowID[windowID] == expectedEpoch {
            tabStackParkedWindowIDs.insert(windowID)
            tabStackParkedOriginalFramesByWindowID[windowID] = originalFrame
            tabStackHiddenWindowIDs.insert(windowID)
        }
        return false
    }

    @discardableResult
    func prepareTabStackWindowForActivation(
        _ windowID: WindowID,
        activateApplication: Bool = true,
        deferAppUnhide: Bool = false
    ) -> (ownerPID: pid_t?, wasTrackedMinimized: Bool, didUnhideApplication: Bool, wasTrackedParked: Bool, restoredParkedFrame: PersistedRect?, epoch: UInt64) {
        let ownerPID = resolvePIDForTabWindow(windowID)
        let wasTrackedMinimized = tabStackMinimizedWindowIDs.contains(windowID)
            || retainedMinimizedTabWindowIDs.contains(windowID)
            || tabStackPendingUnminimizeWindowIDs.contains(windowID)
            || tabStackInFlightMinimizeWindowIDs.contains(windowID)
            || (windowTracker.window(for: windowID)?.isMinimized == true)
        let wasTrackedParked = tabStackParkedWindowIDs.contains(windowID)
            || retainedParkedTabWindowIDs.contains(windowID)
        let restoredParkedFrame = tabStackParkedOriginalFramesByWindowID.removeValue(forKey: windowID)
        var didUnhideApplication = tabStackAppHiddenWindowIDs.contains(windowID)
            || (windowTracker.window(for: windowID)?.isHiddenByApp == true)
        let epoch = nextTabStackVisibilityEpoch(for: windowID)
        if !isWindowAlphaOffscreenStashed(windowID) {
            _ = windowSpaceBridge.setWindowAlpha(1.0, for: windowID)
            retainedAlphaZeroTabWindowIDs.remove(windowID)
        }
        tabStackHiddenWindowIDs.remove(windowID)
        tabStackAppHiddenWindowIDs.remove(windowID)
        tabStackMinimizedWindowIDs.remove(windowID)
        retainedMinimizedTabWindowIDs.remove(windowID)
        tabStackParkedWindowIDs.remove(windowID)
        retainedParkedTabWindowIDs.remove(windowID)
        tabStackCoveredBehindWindowIDs.remove(windowID)
        tabStackInFlightMinimizeWindowIDs.remove(windowID)
        lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: windowID)
        if wasTrackedParked && (ownerPID == nil || ownerPID == 0) && windowTracker.window(for: windowID) == nil {
            try? stashJournal.removeRestoredParkedTabWindows([windowID])
        }
        if wasTrackedMinimized {
            tabStackPendingUnminimizeWindowIDs.insert(windowID)
            recordTabStackUnminimizeInitiated(for: windowID)
        }
        pruneOrphanedTabStackAppHiddenPIDs(unhideEligible: false)

        if let ownerPID, ownerPID > 0 {
            tabStackDeclinedHideRetryTasksByPID.removeValue(forKey: ownerPID)?.cancel()
            tabStackDeclinedHideRetryEpochByPID[ownerPID] = (tabStackDeclinedHideRetryEpochByPID[ownerPID] ?? 0) &+ 1
            stageManager.clearSelfHidingSuppression(pid: ownerPID)
            let removedPID = tabStackAppHiddenPIDs.remove(ownerPID) != nil
            lastTabStackHideUptimeByPID.removeValue(forKey: ownerPID)
            if isTabStackSIPFallbackEnabled {
                let driver = resolvedTabStackVisibilityDriver()
                if removedPID || driver.visibilityStatus(for: ownerPID) == .hidden {
                    didUnhideApplication = true
                    if !deferAppUnhide {
                        _ = driver.unhideApplication(pid: ownerPID)
                        windowTracker.markApplicationsUnhidden(pids: [ownerPID])
                    }
                }
            }
            if runtimeConfiguration.orderPanelsOnScreen,
               let app = NSRunningApplication(processIdentifier: ownerPID),
               !app.isTerminated {
                if app.isHidden {
                    didUnhideApplication = true
                    if !deferAppUnhide {
                        _ = app.unhide()
                    }
                }
                if activateApplication && !deferAppUnhide {
                    NSApp?.yieldActivation(to: app)
                    _ = app.activate(options: [])
                }
            }
        }
        return (ownerPID, wasTrackedMinimized, didUnhideApplication, wasTrackedParked, restoredParkedFrame, epoch)
    }

    typealias TabStackActivationPrep = (
        ownerPID: pid_t?,
        wasTrackedMinimized: Bool,
        didUnhideApplication: Bool,
        wasTrackedParked: Bool,
        restoredParkedFrame: PersistedRect?,
        epoch: UInt64
    )

    /// Activates the owning app of an incoming tab (only in live runtime).
    func activateTabStackApplication(pid: pid_t?) {
        guard runtimeConfiguration.orderPanelsOnScreen,
              let pid, pid > 0,
              let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated else {
            return
        }
        NSApp?.yieldActivation(to: app)
        _ = app.activate(options: [])
    }

    /// Unhides the owning app of an incoming tab WITHOUT activating it, so its windows come back
    /// behind the still-frontmost outgoing tab (show-before-hide, zero blank-wallpaper gap).
    func unhideTabStackApplicationWithoutActivating(pid: pid_t) async {
        guard pid > 0 else { return }
        if isTabStackSIPFallbackEnabled {
            let driver = resolvedTabStackVisibilityDriver()
            if driver.visibilityStatus(for: pid) == .hidden {
                _ = driver.unhideApplication(pid: pid)
            }
        }
        if runtimeConfiguration.orderPanelsOnScreen,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated,
           app.isHidden {
            _ = app.unhide()
            if app.isHidden, windowAccessibility.usesLiveAXClient {
                await windowAccessibility.setApplicationHidden(false, pid: pid)
            }
        }
        windowTracker.markApplicationsUnhidden(pids: [pid])
    }

    private var canVerifyTabWindowOnScreen: Bool {
        stageManager.isWindowOnScreenInWindowServerOverride != nil
            || (windowAccessibility.usesLiveAXClient && runtimeConfiguration.orderPanelsOnScreen && NSApp != nil)
    }

    private func isTabWindowOnScreen(_ windowID: WindowID) -> Bool {
        if let override = stageManager.isWindowOnScreenInWindowServerOverride {
            return override(windowID)
        }
        return StageManager.isWindowVisibleOnScreenInWindowServer(windowID)
    }

    /// Bounded wait for an unhidden (not yet activated) tab window to composite on screen.
    func waitForUnhiddenTabWindowReady(_ windowID: WindowID, pid: pid_t) async {
        guard canVerifyTabWindowOnScreen else { return }
        for _ in 0..<8 {
            let appHidden = (runtimeConfiguration.orderPanelsOnScreen && NSApp != nil)
                ? (NSRunningApplication(processIdentifier: pid)?.isHidden ?? false)
                : false
            if !appHidden && isTabWindowOnScreen(windowID) {
                return
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Parks (or alpha-hides) same-PID inactive sibling tabs that are still at on-screen frames while the
    /// owning app is hidden, so unhiding it never flashes a stale sibling before the swap.
    func preParkSamePIDInactiveSiblings(
        ownerPID: pid_t,
        activeWindowID: WindowID,
        visibility: (active: Set<WindowID>, inactive: Set<WindowID>)
    ) async {
        guard ownerPID > 0,
              isTabStackSIPFallbackEnabled,
              isTabStackCornerParkEnabled,
              !stageManager.hasActiveOrRecentOverlayWindow(forPID: ownerPID) else {
            return
        }
        let allStashedIDs = stashJournal.cachedStashedWindowIDs()
        let candidates = visibility.inactive.subtracting(visibility.active).filter { wid in
            wid != activeWindowID
                && resolvePIDForTabWindow(wid) == ownerPID
                && !allStashedIDs.contains(wid)
                && !tabStackParkedWindowIDs.contains(wid)
                && !retainedParkedTabWindowIDs.contains(wid)
                && !isWindowMinimizedByTabStack(wid)
                && !tabStackCoveredBehindWindowIDs.contains(wid)
                && windowTracker.window(for: wid)?.isMinimized != true
                && !liveWindowFrameParker.isWindowAlreadyCornerParkedInWindowServer(wid)
        }
        guard !candidates.isEmpty else { return }
        syncCachedDisplayBoundsForFrameParker()
        let cachedDisplayBounds = connectedDisplayBoundsLock.withLock { $0 }
        let parkedTimestamp = Date()
        var records: [ParkedTabWindowRecord] = []
        var items: [(windowID: WindowID, originalFrame: PersistedRect, epoch: UInt64)] = []
        for wid in candidates.sorted(by: { $0.rawValue < $1.rawValue }) {
            // Non-SIP live runtime: alpha concealment works and is what `syncTabStackInactiveVisibility`
            // would apply too, so mirror it instead of parking (this branch is a no-op under SIP).
            if windowSpaceBridge.setWindowAlpha(0.0, for: wid) {
                tabStackHiddenWindowIDs.insert(wid)
                continue
            }
            let originalFrame: PersistedRect? = {
                if let liveFrame = windowTracker.window(for: wid)?.frame,
                   !liveFrame.isNull, liveFrame.width > 0, liveFrame.height > 0,
                   cachedDisplayBounds.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(liveFrame, in: cachedDisplayBounds) {
                    return PersistedRect(liveFrame)
                }
                if let content = unclampedTabContentFrameByWindowID[wid],
                   !content.isNull, content.width > 0, content.height > 0 {
                    return PersistedRect(content)
                }
                if let req = lastRequestedFrameByWindowID[wid],
                   !req.isNull, req.width > 0, req.height > 0 {
                    return PersistedRect(req)
                }
                if let rec = stageManager.stageContaining(windowID: wid)?.windowRecords[wid]?.lastKnownFrame,
                   cachedDisplayBounds.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(rec.cgRect, in: cachedDisplayBounds) {
                    return rec
                }
                return nil
            }()
            guard let originalFrame else { continue }
            var owningStageID = stageManager.activeStageID ?? StageID()
            var owningDisplayKey = activeNonMirroredMonitors().first?.stableKey ?? ""
            var owningPaneID = UUID()
            for (sdKey, paneMap) in bentoPaneStatesByStageDisplay {
                if let match = paneMap.first(where: { $0.value.windowIDs.contains(wid) }) {
                    owningStageID = sdKey.stageID
                    owningDisplayKey = sdKey.displayKey
                    owningPaneID = match.key
                    break
                }
            }
            let bundleID = (windowTracker.window(for: wid)?.bundleIdentifier ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            records.append(
                ParkedTabWindowRecord(
                    windowID: wid,
                    pid: ownerPID,
                    bundleIdentifier: bundleID,
                    stageID: owningStageID,
                    displayKey: owningDisplayKey,
                    paneID: owningPaneID,
                    originalFrame: originalFrame,
                    parkedAt: parkedTimestamp
                )
            )
            items.append((wid, originalFrame, nextTabStackVisibilityEpoch(for: wid)))
        }
        guard !items.isEmpty else { return }
        // P3-3: Never park off-screen without Watchdog crash-recovery journal backing.
        do {
            try stashJournal.recordParkedTabWindows(records)
        } catch {
            return
        }
        for item in items {
            tabStackHiddenWindowIDs.insert(item.windowID)
            tabStackAppHiddenWindowIDs.remove(item.windowID)
            tabStackParkedWindowIDs.insert(item.windowID)
            tabStackParkedOriginalFramesByWindowID[item.windowID] = item.originalFrame
        }
        lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime
        for item in items {
            let rejectedBox = OSAllocatedUnfairLock<Bool>(initialState: false)
            let parkedOK = await liveWindowFrameParker.parkOffscreenAsync(
                windowID: item.windowID,
                pid: ownerPID,
                originalFrame: item.originalFrame,
                avoidAdjacentDisplaySpill: true,
                onRejectedByClamp: { _, _ in
                    rejectedBox.withLock { $0 = true }
                }
            )
            guard tabStackVisibilityEpochByWindowID[item.windowID] == item.epoch,
                  tabStackParkedWindowIDs.contains(item.windowID) else {
                continue
            }
            if parkedOK && !rejectedBox.withLock({ $0 }) {
                if let parkedFrame = liveWindowFrameParker.expectedParkedFrame(for: item.originalFrame.cgRect) {
                    windowTracker.recordAppliedFrame(parkedFrame, for: item.windowID, emitSnapshotEvent: false)
                }
                continue
            }
            // Hidden Qt/WeChat processes may reject or return unreadable frames; roll back cleanly so
            // the post-unhide swap re-parks (or degrades) this sibling deterministically.
            tabStackParkedWindowIDs.remove(item.windowID)
            tabStackParkedOriginalFramesByWindowID.removeValue(forKey: item.windowID)
            try? stashJournal.removeRestoredParkedTabWindows([item.windowID])
        }
    }

    private func resolveTabStackRestoreTarget(
        _ windowID: WindowID,
        restoredParkedFrame: PersistedRect?
    ) -> PersistedRect? {
        restoredParkedFrame
            ?? unclampedTabContentFrameByWindowID[windowID].map(PersistedRect.init)
            ?? stageManager.stageContaining(windowID: windowID)?.windowRecords[windowID]?.lastKnownFrame
    }

    /// Bumps the TabStack activation generation; any in-flight swap holding an older generation is stale.
    @discardableResult
    func beginTabStackActivation() -> UInt64 {
        tabStackActivationGeneration &+= 1
        return tabStackActivationGeneration
    }

    private func isTabStackSwapStale(activeWindowID: WindowID, generation: UInt64) -> Bool {
        generation != tabStackActivationGeneration
            || !collectActiveMonitorTabStackVisibilitySets().active.contains(activeWindowID)
    }

    /// Undoes exactly what a stale swap exposed, without touching the newer selection's windows:
    /// re-hides an app this swap unhid (if it owns no currently active tab) or re-parks the window it
    /// unparked / unhid. If the stale swap had already called `activateTabStackApplication`, re-asserts
    /// focus on the newest active tab (when it is already unparked/visible and no newer swap superseded
    /// it again) so macOS does not strand focus on an unrelated app after hiding the stale app.
    func rollbackStaleTabStackSwap(
        activeWindowID activeWin: WindowID,
        ownerPID: pid_t,
        didUnhide: Bool,
        didUnpark: Bool,
        didActivate: Bool
    ) async {
        let observedGeneration = tabStackActivationGeneration
        let current = collectActiveMonitorTabStackVisibilitySets()
        guard !current.active.contains(activeWin) else { return }
        let ownerStillActive = current.active.contains { resolvePIDForTabWindow($0) == ownerPID }
        if didUnhide, !ownerStillActive, isTabStackSIPFallbackEnabled {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            tabStackHiddenWindowIDs.insert(activeWin)
            tabStackAppHiddenWindowIDs.insert(activeWin)
            tabStackAppHiddenPIDs.insert(ownerPID)
            lastTabStackHideUptimeByPID[ownerPID] = nowUptime
            lastTabStackHideActionUptime = nowUptime
            let driver = resolvedTabStackVisibilityDriver()
            if driver.visibilityStatus(for: ownerPID) == .visible {
                _ = driver.hideApplication(pid: ownerPID)
            }
        } else if didUnpark || (didUnhide && ownerStillActive) {
            // Re-park both explicitly unparked windows and non-parked windows of a same-PID app that
            // this stale swap unhid (e.g. WeChat main -> 墨问 race), so rollback is self-contained
            // instead of relying on the newer swap's second pre-park pass.
            await preParkSamePIDInactiveSiblings(
                ownerPID: ownerPID,
                activeWindowID: current.active.first ?? WindowID(0),
                visibility: (active: current.active, inactive: [activeWin])
            )
        }
        guard didActivate,
              !isShutDown,
              !desktopExposureMonitor.isExposureActive,
              tabStackActivationGeneration == observedGeneration,
              tabStackSelectionInFlightCount <= 1,
              let newestActive = preferredNewestActiveTabWindowID(forStaleWindowID: activeWin, in: current.active),
              !isWindowConcealedByTabStack(newestActive),
              !liveWindowFrameParker.isWindowAlreadyCornerParkedInWindowServer(newestActive) else {
            return
        }
        if let newestPID = resolvePIDForTabWindow(newestActive),
           newestPID > 0,
           isTabStackSIPFallbackEnabled,
           resolvedTabStackVisibilityDriver().visibilityStatus(for: newestPID) == .hidden {
            return
        }
        await activateAndFocusWindow(newestActive)
    }

    private func preferredNewestActiveTabWindowID(
        forStaleWindowID staleWindowID: WindowID,
        in activeSet: Set<WindowID>
    ) -> WindowID? {
        guard !activeSet.isEmpty else { return nil }
        for paneMap in bentoPaneStatesByStageDisplay.values {
            if let pane = paneMap.values.first(where: { $0.windowIDs.contains(staleWindowID) }),
               let activeID = pane.activeWindowID,
               activeSet.contains(activeID) {
                return activeID
            }
        }
        return activeSet.sorted(by: { $0.rawValue < $1.rawValue }).first
    }

    private func waitForApplicationFrontmost(pid: pid_t) async {
        guard runtimeConfiguration.orderPanelsOnScreen, NSApp != nil else { return }
        for _ in 0..<6 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Zero-flash TabStack activation swap shared by explicit selection and implicit activation:
    /// - Hidden incoming app: unpark incoming + park same-PID siblings while still hidden, unhide WITHOUT
    ///   activating (behind the outgoing tab), activate, then raise + hide outgoing inside one short freeze.
    /// - Same-PID visible parked switch: unpark -> raise -> hide outgoing inside one short freeze, never
    ///   raising/focusing the incoming window while it is still at the parked corner.
    /// The freeze only spans unpark + raise + the synchronous hide; parking/minimizing outgoing windows
    /// (already covered by the raised incoming tab) completes after thaw. A swap that resumes after a newer
    /// selection is stale and rolls back only what it exposed (review P1-1).
    func performTabStackActivationSwap(
        activeWindowID activeWin: WindowID,
        prep: TabStackActivationPrep,
        generation: UInt64
    ) async {
        let didUnhide = prep.didUnhideApplication
        let wasParked = prep.wasTrackedParked
        let initialVisibility = collectActiveMonitorTabStackVisibilitySets()
        let restoreTarget = resolveTabStackRestoreTarget(activeWin, restoredParkedFrame: prep.restoredParkedFrame)
        guard let ownerPID = prep.ownerPID, ownerPID > 0 else {
            let visibilitySync = syncTabStackInactiveVisibility(
                activeWindows: initialVisibility.active,
                inactiveWindows: initialVisibility.inactive
            )
            if let visibilityTask = visibilitySync.task {
                await visibilityTask.value
            }
            guard !isTabStackSwapStale(activeWindowID: activeWin, generation: generation) else { return }
            await stageManager.ensureWindowVisible(activeWin, wasRecentlyUnhidden: didUnhide)
            await finishTabStackSelectionActivation(
                activeWindowID: activeWin,
                ownerPID: nil,
                minimizedByPID: visibilitySync.minimizedByPID,
                raiseBeforeFocus: true,
                ensureVisibleIfOffscreen: false
            )
            return
        }

        var didUnpark = false
        if didUnhide {
            var unparkOK = true
            if wasParked, let restoreTarget {
                unparkOK = await completeTabStackUnpark(
                    activeWin,
                    pid: ownerPID,
                    originalFrame: restoreTarget,
                    expectedEpoch: tabStackVisibilityEpochByWindowID[activeWin] ?? 0
                )
                didUnpark = true
            }
            if isTabStackSwapStale(activeWindowID: activeWin, generation: generation) {
                await rollbackStaleTabStackSwap(activeWindowID: activeWin, ownerPID: ownerPID, didUnhide: false, didUnpark: didUnpark, didActivate: false)
                return
            }
            await preParkSamePIDInactiveSiblings(
                ownerPID: ownerPID,
                activeWindowID: activeWin,
                visibility: collectActiveMonitorTabStackVisibilitySets()
            )
            if isTabStackSwapStale(activeWindowID: activeWin, generation: generation) {
                await rollbackStaleTabStackSwap(activeWindowID: activeWin, ownerPID: ownerPID, didUnhide: false, didUnpark: didUnpark, didActivate: false)
                return
            }
            await unhideTabStackApplicationWithoutActivating(pid: ownerPID)
            if prep.wasTrackedMinimized {
                await completeTabStackUnminimize(activeWin, pid: ownerPID, expectedEpoch: prep.epoch)
            }
            await waitForUnhiddenTabWindowReady(activeWin, pid: ownerPID)
            if isTabStackSwapStale(activeWindowID: activeWin, generation: generation) {
                await rollbackStaleTabStackSwap(activeWindowID: activeWin, ownerPID: ownerPID, didUnhide: didUnhide, didUnpark: didUnpark, didActivate: false)
                return
            }
            if wasParked, let restoreTarget,
               !unparkOK || liveWindowFrameParker.isWindowAlreadyCornerParkedInWindowServer(activeWin) {
                _ = await completeTabStackUnpark(
                    activeWin,
                    pid: ownerPID,
                    originalFrame: restoreTarget,
                    expectedEpoch: tabStackVisibilityEpochByWindowID[activeWin] ?? 0
                )
            }
        } else if prep.wasTrackedMinimized {
            await completeTabStackUnminimize(activeWin, pid: ownerPID, expectedEpoch: prep.epoch)
        }
        if isTabStackSwapStale(activeWindowID: activeWin, generation: generation) {
            await rollbackStaleTabStackSwap(activeWindowID: activeWin, ownerPID: ownerPID, didUnhide: didUnhide, didUnpark: didUnpark, didActivate: false)
            return
        }

        // Review P2-5: activate BEFORE hiding the outgoing app so it is no longer frontmost (avoids a
        // declined hide). The incoming tab is already composited, so activation is the visual swap itself.
        activateTabStackApplication(pid: ownerPID)
        await waitForApplicationFrontmost(pid: ownerPID)
        if isTabStackSwapStale(activeWindowID: activeWin, generation: generation) {
            await rollbackStaleTabStackSwap(activeWindowID: activeWin, ownerPID: ownerPID, didUnhide: didUnhide, didUnpark: didUnpark, didActivate: true)
            return
        }
        if didUnhide {
            // Catch any sibling whose park was rejected while hidden (normally a zero-IPC no-op).
            await preParkSamePIDInactiveSiblings(
                ownerPID: ownerPID,
                activeWindowID: activeWin,
                visibility: collectActiveMonitorTabStackVisibilitySets()
            )
        }
        if isTabStackSwapStale(activeWindowID: activeWin, generation: generation) {
            await rollbackStaleTabStackSwap(activeWindowID: activeWin, ownerPID: ownerPID, didUnhide: didUnhide, didUnpark: didUnpark, didActivate: true)
            return
        }

        var freezeToken = windowSpaceBridge.freezeCompositorToken(maxDuration: 0.25)
        defer {
            if let token = freezeToken {
                _ = windowSpaceBridge.thawCompositor(token: token)
            }
        }
        if wasParked, !didUnhide, let restoreTarget {
            _ = await completeTabStackUnpark(
                activeWin,
                pid: ownerPID,
                originalFrame: restoreTarget,
                expectedEpoch: tabStackVisibilityEpochByWindowID[activeWin] ?? 0
            )
            didUnpark = true
        }
        try? await windowAccessibility.raiseWindow(activeWin)
        if isTabStackSwapStale(activeWindowID: activeWin, generation: generation) {
            if let token = freezeToken {
                _ = windowSpaceBridge.thawCompositor(token: token)
                freezeToken = nil
            }
            await rollbackStaleTabStackSwap(activeWindowID: activeWin, ownerPID: ownerPID, didUnhide: didUnhide, didUnpark: didUnpark, didActivate: true)
            return
        }
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        let visibilitySync = syncTabStackInactiveVisibility(
            activeWindows: visibility.active,
            inactiveWindows: visibility.inactive
        )
        if let token = freezeToken {
            _ = windowSpaceBridge.thawCompositor(token: token)
            freezeToken = nil
        }
        if let visibilityTask = visibilitySync.task {
            await visibilityTask.value
        }
        guard !isTabStackSwapStale(activeWindowID: activeWin, generation: generation) else { return }
        await finishTabStackSelectionActivation(
            activeWindowID: activeWin,
            ownerPID: ownerPID,
            minimizedByPID: visibilitySync.minimizedByPID,
            raiseBeforeFocus: false,
            ensureVisibleIfOffscreen: didUnhide
        )
    }

    func finishTabStackSelectionActivation(
        activeWindowID activeWin: WindowID,
        ownerPID: pid_t?,
        minimizedByPID: [pid_t: [WindowID]],
        raiseBeforeFocus: Bool,
        ensureVisibleIfOffscreen: Bool
    ) async {
        refreshActiveOverlaysFromStoredState()
        syncManagedPaneTargetsAfterTabStackSelection(activeWindowID: activeWin)
        await enforceActiveTabContentFrameIfNeeded(for: activeWin)
        if ensureVisibleIfOffscreen, canVerifyTabWindowOnScreen, !isTabWindowOnScreen(activeWin) {
            await stageManager.ensureWindowVisible(activeWin, wasRecentlyUnhidden: true)
        }
        if runtimeConfiguration.orderPanelsOnScreen, let ownerPID, ownerPID > 0 {
            await windowAccessibility.setApplicationFrontmost(pid: ownerPID)
        }
        if raiseBeforeFocus {
            try? await windowAccessibility.raiseWindow(activeWin)
        }
        try? await windowAccessibility.focusWindow(activeWin)
        presetPaneTabOverlayController.syncPanelZOrder(forWindowID: activeWin)
        if let ownerPID,
           let samePIDMinimized = minimizedByPID[ownerPID],
           !samePIDMinimized.isEmpty {
            schedulePostSamePIDMinimizeFocusSettle(
                activeWindowID: activeWin,
                pid: ownerPID,
                minimizedWindowIDs: samePIDMinimized
            )
        }
        if !isActiveWindowManagementDragInProgress() {
            let tracked = windowTracker.windows
            if shouldScheduleManagedDriftConvergenceForSnapshot(tracked) {
                scheduleManagedWindowDriftConvergenceIfNeeded()
            } else if hasManagedPaneOverflow(for: tracked) || hasManagedPaneUnderflow(for: tracked) {
                scheduleManagedWindowFollowUpProbes()
            }
        }
    }

    struct TabStackVisibilitySyncResult {
        let task: Task<Void, Never>?
        let minimizedByPID: [pid_t: [WindowID]]
    }

    func cancelPendingPostAnimationRaise() {
        postAnimationRaiseTask?.cancel()
        postAnimationRaiseTask = nil
        postAnimationRaiseEpoch &+= 1
        postSamePIDMinimizeFocusTask?.cancel()
        postSamePIDMinimizeFocusTask = nil
        postSamePIDMinimizeFocusEpoch &+= 1
    }

    /// Re-asserts focus on `activeWindowID` after a same-PID sibling finishes its macOS Dock minimize
    /// animation (~1.1s for genie effect), preventing out-of-process `NSRemoteView` hosts (e.g. WeChat
    /// `WeChatAppEx` mini-programs) from leaving stale `ViewBridge` event-deferring rules after minimize.
    func schedulePostSamePIDMinimizeFocusSettle(
        activeWindowID: WindowID,
        pid: pid_t,
        minimizedWindowIDs: [WindowID]
    ) {
        guard runtimeConfiguration.orderPanelsOnScreen,
              NSApp != nil,
              !isShutDown,
              pid > 0,
              !minimizedWindowIDs.isEmpty else {
            return
        }
        postSamePIDMinimizeFocusTask?.cancel()
        postSamePIDMinimizeFocusEpoch &+= 1
        let expectedEpoch = postSamePIDMinimizeFocusEpoch
        postSamePIDMinimizeFocusTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = ContinuousClock.now + .milliseconds(1500)
            while !Task.isCancelled,
                  !self.isShutDown,
                  self.postSamePIDMinimizeFocusEpoch == expectedEpoch,
                  ContinuousClock.now < deadline {
                let allSettled = minimizedWindowIDs.allSatisfy { wid in
                    guard self.tabStackMinimizedWindowIDs.contains(wid) else { return true }
                    guard let win = self.windowTracker.window(for: wid) else { return true }
                    return win.isMinimized
                }
                if allSettled {
                    break
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled,
                  !self.isShutDown,
                  self.postSamePIDMinimizeFocusEpoch == expectedEpoch,
                  !self.stageManager.isSwitching,
                  !self.desktopExposureMonitor.isExposureActive,
                  !self.isAnyDisplayOrFocusedWindowInNativeFullscreen(),
                  !self.hasActiveInteractiveOpenStageSurface() else {
                return
            }
            let visibility = self.collectActiveMonitorTabStackVisibilitySets()
            guard visibility.active.contains(activeWindowID) else { return }
            if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
               frontPID != pid,
               frontPID != ProcessInfo.processInfo.processIdentifier {
                return
            }
            await self.activateAndFocusWindow(activeWindowID)
            guard !Task.isCancelled,
                  !self.isShutDown,
                  self.postSamePIDMinimizeFocusEpoch == expectedEpoch else {
                return
            }
            self.presetPaneTabOverlayController.syncPanelZOrder(forWindowID: activeWindowID)
        }
    }

    func commitTabStackSelection(
        sdKey: StageDisplayKey,
        paneStates: [UUID: BentoPaneRuntimeState],
        activeWindowID: WindowID?
    ) async {
        pendingOverviewFloatingSelection = nil
        clearRecentSystemChromeActivationClick()
        cancelPendingPostAnimationRaise()
        resetImplicitTabActivationOscillation(forPaneIDs: paneStates.keys)
        lastFinderActiveUptime = 0
        lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime
        tabStackSelectionInFlightCount += 1
        defer { tabStackSelectionInFlightCount = max(0, tabStackSelectionInFlightCount - 1) }
        bentoPaneStatesByStageDisplay[sdKey] = paneStates
        let activationGeneration = beginTabStackActivation()
        guard let activeWin = activeWindowID else {
            let visibility = collectActiveMonitorTabStackVisibilitySets()
            let visibilitySync = syncTabStackInactiveVisibility(
                activeWindows: visibility.active,
                inactiveWindows: visibility.inactive
            )
            refreshActiveOverlaysFromStoredState()
            if let visibilityTask = visibilitySync.task {
                await visibilityTask.value
            }
            scheduleWorkspaceLayoutSave(reason: .manual)
            return
        }
        acknowledgeNotificationBadgeIfViewed(forWindowID: activeWin, ignoreOverlayGuard: true)
        let prep = prepareTabStackWindowForActivation(
            activeWin,
            activateApplication: false,
            deferAppUnhide: true
        )
        if prep.wasTrackedParked || prep.didUnhideApplication {
            // Bugs 1 & 2: parked incoming tab and/or hidden incoming app use the show-before-hide swap.
            await performTabStackActivationSwap(activeWindowID: activeWin, prep: prep, generation: activationGeneration)
            scheduleWorkspaceLayoutSave(reason: .manual)
            return
        }
        if prep.wasTrackedMinimized, let ownerPID = prep.ownerPID, ownerPID > 0 {
            await completeTabStackUnminimize(activeWin, pid: ownerPID, expectedEpoch: prep.epoch)
            guard !isTabStackSwapStale(activeWindowID: activeWin, generation: activationGeneration) else {
                scheduleWorkspaceLayoutSave(reason: .manual)
                return
            }
        }
        activateTabStackApplication(pid: prep.ownerPID)
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        let visibilitySync = syncTabStackInactiveVisibility(
            activeWindows: visibility.active,
            inactiveWindows: visibility.inactive
        )
        refreshActiveOverlaysFromStoredState()
        if let visibilityTask = visibilitySync.task {
            await visibilityTask.value
        }
        guard !isTabStackSwapStale(activeWindowID: activeWin, generation: activationGeneration) else {
            scheduleWorkspaceLayoutSave(reason: .manual)
            return
        }
        await stageManager.ensureWindowVisible(activeWin, wasRecentlyUnhidden: false)
        await finishTabStackSelectionActivation(
            activeWindowID: activeWin,
            ownerPID: resolvePIDForTabWindow(activeWin),
            minimizedByPID: visibilitySync.minimizedByPID,
            raiseBeforeFocus: true,
            ensureVisibleIfOffscreen: false
        )
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func collectTabStackVisibilitySets(
        forStageID stageID: StageID
    ) -> (active: Set<WindowID>, inactive: Set<WindowID>) {
        guard let targetStage = stageManager.stage(for: stageID) else {
            return ([], [])
        }
        var activeSet = Set<WindowID>()
        var inactiveSet = Set<WindowID>()
        for mon in activeNonMirroredMonitors() {
            appendTabStackVisibilitySets(
                stage: targetStage,
                displayKey: mon.stableKey,
                intoActive: &activeSet,
                intoInactive: &inactiveSet
            )
        }
        return (activeSet, inactiveSet.subtracting(activeSet))
    }

    func collectActiveMonitorTabStackVisibilitySets() -> (active: Set<WindowID>, inactive: Set<WindowID>) {
        guard let activeStage = stageManager.activeStage else {
            return ([], [])
        }
        var activeSet = Set<WindowID>()
        var inactiveSet = Set<WindowID>()
        for mon in activeNonMirroredMonitors() {
            let stageForMon = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? activeStage
            appendTabStackVisibilitySets(
                stage: stageForMon,
                displayKey: mon.stableKey,
                intoActive: &activeSet,
                intoInactive: &inactiveSet
            )
        }
        return (activeSet, inactiveSet.subtracting(activeSet))
    }

    private func appendTabStackVisibilitySets(
        stage: Stage,
        displayKey: String,
        intoActive activeSet: inout Set<WindowID>,
        intoInactive inactiveSet: inout Set<WindowID>
    ) {
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: displayKey, stageMode: stage.mode)
        guard effectiveMode == .tabbedLayout else { return }
        let sdKey = StageDisplayKey(stageID: stage.id, displayKey: displayKey)
        guard let paneMap = bentoPaneStatesByStageDisplay[sdKey] else { return }
        if let zoomedID = zoomedPaneIDByStageDisplay[sdKey],
           let zoomedPane = paneMap[zoomedID] {
            if let activeWID = zoomedPane.activeWindowID {
                activeSet.insert(activeWID)
            }
            inactiveSet.formUnion(zoomedPane.inactiveWindowIDs)
            for (otherPaneID, otherPane) in paneMap where otherPaneID != zoomedID {
                inactiveSet.formUnion(otherPane.windowIDs)
            }
        } else {
            for paneState in paneMap.values {
                if let activeWID = paneState.activeWindowID {
                    activeSet.insert(activeWID)
                }
                inactiveSet.formUnion(paneState.inactiveWindowIDs)
            }
        }
    }

    func preferredActiveTabWindowID(forStageID stageID: StageID, displayKey: String?) -> WindowID? {
        guard let targetStage = stageManager.stage(for: stageID) else {
            return nil
        }
        let monitors = activeNonMirroredMonitors()
        let selectedMonitor: MonitorSnapshot? = {
            if let displayKey, let matched = monitors.first(where: { $0.stableKey == displayKey }) {
                return matched
            }
            return monitors.first(where: \.isMain) ?? monitors.first
        }()
        guard let mon = selectedMonitor else {
            return nil
        }
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(
            for: mon.stableKey,
            stageMode: targetStage.mode
        )
        guard effectiveMode == .tabbedLayout else {
            return nil
        }
        let sdKey = StageDisplayKey(stageID: targetStage.id, displayKey: mon.stableKey)
        guard let paneMap = bentoPaneStatesByStageDisplay[sdKey] else {
            return nil
        }
        let stageWindowSet = Set(targetStage.windows)
        if let zoomedID = zoomedPaneIDByStageDisplay[sdKey],
           let zoomedActive = paneMap[zoomedID]?.activeWindowID,
           stageWindowSet.contains(zoomedActive) {
            return zoomedActive
        }
        let orderedActiveCandidates = paneMap
            .sorted { $0.key.uuidString < $1.key.uuidString }
            .compactMap(\.value.activeWindowID)
            .filter { stageWindowSet.contains($0) }
        guard !orderedActiveCandidates.isEmpty else {
            return nil
        }
        let activeCandidateSet = Set(orderedActiveCandidates)
        let recordedFocus = targetStage.focusedWindowByDisplay[mon.stableKey] ?? targetStage.focusedWindowID
        if let recordedFocus, activeCandidateSet.contains(recordedFocus) {
            return recordedFocus
        }
        return orderedActiveCandidates.first
    }

    func alphaOffscreenStashedWindowIDs() -> Set<WindowID> {
        Set(
            ((try? stashJournal.pendingRescueEntries()) ?? [])
                .filter { $0.stashMethod == .alphaOffscreenHide }
                .map(\.windowID)
        )
    }

    func isWindowAlphaOffscreenStashed(_ windowID: WindowID) -> Bool {
        ((try? stashJournal.pendingRescueEntries()) ?? []).contains {
            $0.windowID == windowID && $0.stashMethod == .alphaOffscreenHide
        }
    }

    func activeStageVisibleAndInactiveOnlyWindowSets() -> (visible: Set<WindowID>, inactiveOnly: Set<WindowID>) {
        let connectedKeys = Set(activeNonMirroredMonitors().map(\.stableKey))
        var activeStageIDs = Set<StageID>()
        for (displayKey, stageID) in stageManager.activeStageIDByDisplay where connectedKeys.contains(displayKey) {
            activeStageIDs.insert(stageID)
        }
        if let primaryActiveID = stageManager.activeStageID {
            activeStageIDs.insert(primaryActiveID)
        }
        var visible = Set<WindowID>()
        var inactive = Set<WindowID>()
        for stage in stageManager.stages {
            if activeStageIDs.contains(stage.id) {
                visible.formUnion(stage.windows)
            } else {
                inactive.formUnion(stage.windows)
            }
        }
        return (visible, inactive.subtracting(visible))
    }

    @discardableResult
    func syncTabStackInactiveVisibility(
        activeWindows: Set<WindowID>,
        inactiveWindows: Set<WindowID>
    ) -> TabStackVisibilitySyncResult {
        syncCachedDisplayBoundsForFrameParker()
        let allStashedIDs = stashJournal.cachedStashedWindowIDs()
        let stageSets = activeStageVisibleAndInactiveOnlyWindowSets()
        let toHide = inactiveWindows.subtracting(activeWindows)
        let selfPID = ProcessInfo.processInfo.processIdentifier

        let activePIDs: Set<pid_t> = Set(activeWindows.compactMap { resolvePIDForTabWindow($0) }.filter { $0 > 0 })
        var protectedVisiblePIDs = activePIDs
        for win in windowTracker.windows where win.pid > 0 {
            if win.isFullscreen || nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: win.windowID) {
                protectedVisiblePIDs.insert(win.pid)
                continue
            }
            if !win.isMinimized,
               !win.isHiddenByApp,
               !allStashedIDs.contains(win.windowID),
               !toHide.contains(win.windowID),
               !(stageSets.inactiveOnly.contains(win.windowID) && !stageSets.visible.contains(win.windowID)) {
                protectedVisiblePIDs.insert(win.pid)
            }
        }
        let visibleStageIDs = Set(activeNonMirroredMonitors().compactMap { stageManager.activeStageID(forDisplayKey: $0.stableKey) })
            .union(stageManager.activeStageID.map { [$0] } ?? [])
        for stage in stageManager.stages where visibleStageIDs.contains(stage.id) {
            for wid in stage.windows {
                guard !toHide.contains(wid),
                      !allStashedIDs.contains(wid),
                      !isWindowMinimizedByTabStack(wid),
                      !retainedAlphaZeroTabWindowIDs.contains(wid),
                      stage.windowRecords[wid]?.isNativeFullScreen == true,
                      let pid = resolvePIDForTabWindow(wid),
                      pid > 0 else {
                    continue
                }
                protectedVisiblePIDs.insert(pid)
            }
        }

        // Restore any windows that are now active or no longer in the inactive set,
        // preserving `tabStackHiddenWindowIDs` clearing semantics while retaining inactive-stage
        // alpha-0 / minimized windows across Stage switches.
        let trackedHidden = tabStackHiddenWindowIDs
            .union(tabStackAppHiddenWindowIDs)
            .union(tabStackMinimizedWindowIDs)
            .union(tabStackParkedWindowIDs)
            .union(tabStackCoveredBehindWindowIDs)
        let toShow = trackedHidden.subtracting(inactiveWindows).union(activeWindows.intersection(trackedHidden))

        var candidateUnhidePIDs = Set<pid_t>()
        var windowsToUnminimize: [(windowID: WindowID, pid: pid_t, expectedEpoch: UInt64)] = []
        var windowsToUnpark: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect, expectedEpoch: UInt64)] = []
        var unparkedJournalIDsToRemove: [WindowID] = []

        for wid in toShow {
            let epoch = nextTabStackVisibilityEpoch(for: wid)
            let canRestoreLive = !allStashedIDs.contains(wid)
                && (!stageSets.inactiveOnly.contains(wid) || stageSets.visible.contains(wid) || activeWindows.contains(wid))
            if canRestoreLive {
                _ = windowSpaceBridge.setWindowAlpha(1.0, for: wid)
                retainedAlphaZeroTabWindowIDs.remove(wid)
            } else {
                retainedAlphaZeroTabWindowIDs.insert(wid)
            }

            let wasAppHidden = tabStackAppHiddenWindowIDs.remove(wid) != nil
            if canRestoreLive && wasAppHidden, let pid = resolvePIDForTabWindow(wid), pid > 0 {
                candidateUnhidePIDs.insert(pid)
            }

            tabStackCoveredBehindWindowIDs.remove(wid)
            let wasParked = (tabStackParkedWindowIDs.remove(wid) != nil)
                || (canRestoreLive && retainedParkedTabWindowIDs.remove(wid) != nil)
            if wasParked {
                if canRestoreLive {
                    retainedParkedTabWindowIDs.remove(wid)
                    unparkedJournalIDsToRemove.append(wid)
                    if let orig = tabStackParkedOriginalFramesByWindowID.removeValue(forKey: wid),
                       let pid = resolvePIDForTabWindow(wid),
                       pid > 0 {
                        windowsToUnpark.append((wid, pid, orig, epoch))
                    }
                } else {
                    retainedParkedTabWindowIDs.insert(wid)
                }
            }

            let wasMinimized = (tabStackMinimizedWindowIDs.remove(wid) != nil)
                || (tabStackInFlightMinimizeWindowIDs.remove(wid) != nil)
                || (canRestoreLive && retainedMinimizedTabWindowIDs.remove(wid) != nil)
            if wasMinimized {
                if canRestoreLive {
                    retainedMinimizedTabWindowIDs.remove(wid)
                    lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: wid)
                    if isTabStackSIPFallbackEnabled, let pid = resolvePIDForTabWindow(wid), pid > 0 {
                        tabStackPendingUnminimizeWindowIDs.insert(wid)
                        recordTabStackUnminimizeInitiated(for: wid)
                        windowsToUnminimize.append((wid, pid, epoch))
                    }
                } else {
                    retainedMinimizedTabWindowIDs.insert(wid)
                }
            }
            tabStackHiddenWindowIDs.remove(wid)
        }

        for wid in activeWindows where retainedAlphaZeroTabWindowIDs.contains(wid) && !allStashedIDs.contains(wid) {
            _ = windowSpaceBridge.setWindowAlpha(1.0, for: wid)
            retainedAlphaZeroTabWindowIDs.remove(wid)
        }
        for wid in activeWindows where retainedParkedTabWindowIDs.contains(wid) && !allStashedIDs.contains(wid) {
            let epoch = nextTabStackVisibilityEpoch(for: wid)
            retainedParkedTabWindowIDs.remove(wid)
            unparkedJournalIDsToRemove.append(wid)
            if let orig = tabStackParkedOriginalFramesByWindowID.removeValue(forKey: wid),
               let pid = resolvePIDForTabWindow(wid),
               pid > 0 {
                windowsToUnpark.append((wid, pid, orig, epoch))
            }
        }
        if !unparkedJournalIDsToRemove.isEmpty {
            try? stashJournal.removeRestoredParkedTabWindows(unparkedJournalIDsToRemove)
        }
        for wid in activeWindows where retainedMinimizedTabWindowIDs.contains(wid) && !allStashedIDs.contains(wid) {
            let epoch = nextTabStackVisibilityEpoch(for: wid)
            retainedMinimizedTabWindowIDs.remove(wid)
            lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: wid)
            if isTabStackSIPFallbackEnabled, let pid = resolvePIDForTabWindow(wid), pid > 0 {
                tabStackPendingUnminimizeWindowIDs.insert(wid)
                recordTabStackUnminimizeInitiated(for: wid)
                windowsToUnminimize.append((wid, pid, epoch))
            }
        }

        // Unhide previously TabStack-hidden apps that now own an active window or left the inactive tab set
        // (unless protected by an active stage-stash).
        if isTabStackSIPFallbackEnabled {
            let driver = resolvedTabStackVisibilityDriver()
            var unhiddenPIDs: [pid_t] = []
            for pid in activePIDs.union(candidateUnhidePIDs) where pid > 0 && pid != selfPID {
                tabStackDeclinedHideRetryTasksByPID.removeValue(forKey: pid)?.cancel()
                tabStackDeclinedHideRetryEpochByPID[pid] = (tabStackDeclinedHideRetryEpochByPID[pid] ?? 0) &+ 1
                let wasTabStackHiddenPID = tabStackAppHiddenPIDs.contains(pid)
                let shouldForceVisible = activePIDs.contains(pid) || protectedVisiblePIDs.contains(pid)
                guard wasTabStackHiddenPID || shouldForceVisible else { continue }
                let hasRemainingAppHiddenTab = !shouldForceVisible && tabStackAppHiddenWindowIDs.contains { remainingWID in
                    !toHide.contains(remainingWID) && resolvePIDForTabWindow(remainingWID) == pid
                }
                if hasRemainingAppHiddenTab {
                    continue
                }
                if liveWindowVisibilityController.isPIDHiddenByOpenStage(pid) && !shouldForceVisible {
                    continue
                }
                tabStackAppHiddenPIDs.remove(pid)
                if driver.visibilityStatus(for: pid) == .hidden, driver.unhideApplication(pid: pid) {
                    unhiddenPIDs.append(pid)
                } else if wasTabStackHiddenPID {
                    unhiddenPIDs.append(pid)
                }
            }
            if !unhiddenPIDs.isEmpty {
                windowTracker.markApplicationsUnhidden(pids: Set(unhiddenPIDs))
            }
        }

        // Hide inactive sibling tabs in TabStack panes so they never bleed through behind the active tab
        // or explode across desktop Mission Control under SIP.
        let sipFallbackEnabled = isTabStackSIPFallbackEnabled
        let driver = sipFallbackEnabled ? resolvedTabStackVisibilityDriver() : nil
        let nowUptime = ProcessInfo.processInfo.systemUptime
        var pidsHiddenThisCall = Set<pid_t>()
        var declinedHideRetryPIDs = Set<pid_t>()
        var windowsToMinimize: [(windowID: WindowID, pid: pid_t, expectedEpoch: UInt64)] = []
        var windowsToPark: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect, expectedEpoch: UInt64)] = []
        var parkedRecordsToPersist: [ParkedTabWindowRecord] = []
        let cornerParkEnabled = isTabStackCornerParkEnabled
        let cachedDisplayBounds = connectedDisplayBoundsLock.withLock { $0 }
        let parkedTimestamp = Date()

        for wid in toHide {
            retainedAlphaZeroTabWindowIDs.remove(wid)
            let wasAlreadyHidden = tabStackHiddenWindowIDs.contains(wid)
            if windowSpaceBridge.setWindowAlpha(0.0, for: wid) {
                tabStackHiddenWindowIDs.insert(wid)
                tabStackAppHiddenWindowIDs.remove(wid)
                tabStackMinimizedWindowIDs.remove(wid)
                tabStackParkedWindowIDs.remove(wid)
                retainedParkedTabWindowIDs.remove(wid)
                tabStackCoveredBehindWindowIDs.remove(wid)
                tabStackParkedOriginalFramesByWindowID.removeValue(forKey: wid)
                tabStackPendingUnminimizeWindowIDs.remove(wid)
                tabStackInFlightMinimizeWindowIDs.remove(wid)
                continue
            }

            guard sipFallbackEnabled,
                  let driver,
                  let pid = resolvePIDForTabWindow(wid),
                  pid > 0,
                  pid != selfPID else {
                if !wasAlreadyHidden {
                    tabStackHiddenWindowIDs.remove(wid)
                }
                continue
            }

            if stageManager.hasActiveOrRecentOverlayWindow(forPID: pid) {
                if !wasAlreadyHidden {
                    tabStackHiddenWindowIDs.remove(wid)
                }
                continue
            }

            if !protectedVisiblePIDs.contains(pid) {
                _ = nextTabStackVisibilityEpoch(for: wid)
                let hadPendingUnminimize = tabStackPendingUnminimizeWindowIDs.remove(wid) != nil
                let wasInFlightMinimize = tabStackInFlightMinimizeWindowIDs.remove(wid) != nil
                let wasAlreadyParked = (tabStackParkedWindowIDs.remove(wid) != nil)
                    || retainedParkedTabWindowIDs.contains(wid)
                let wasAlreadyMinimized = hadPendingUnminimize
                    || wasInFlightMinimize
                    || (tabStackMinimizedWindowIDs.remove(wid) != nil)
                    || retainedMinimizedTabWindowIDs.contains(wid)
                    || ((tabStackHiddenWindowIDs.contains(wid) || tabStackAppHiddenWindowIDs.contains(wid))
                        && windowTracker.window(for: wid)?.isMinimized == true)
                tabStackHiddenWindowIDs.insert(wid)
                tabStackAppHiddenWindowIDs.insert(wid)
                if wasAlreadyParked {
                    retainedParkedTabWindowIDs.insert(wid)
                }
                if wasAlreadyMinimized {
                    // Preserve ownership while the owning app is hidden so retile does not mistake
                    // the still-minimized sibling window for a user Dock minimize and evict its tab.
                    retainedMinimizedTabWindowIDs.insert(wid)
                    if lastTabStackMinimizeUptimeByWindowID[wid] == nil {
                        lastTabStackMinimizeUptimeByWindowID[wid] = nowUptime
                    }
                }
                let wasNewlyHiddenPID = tabStackAppHiddenPIDs.insert(pid).inserted
                if !pidsHiddenThisCall.contains(pid) {
                    pidsHiddenThisCall.insert(pid)
                    if driver.visibilityStatus(for: pid) == .visible {
                        lastTabStackHideUptimeByPID[pid] = nowUptime
                        lastTabStackHideActionUptime = nowUptime
                        let hid = driver.hideApplication(pid: pid)
                        if !hid {
                            declinedHideRetryPIDs.insert(pid)
                        }
                    } else if wasNewlyHiddenPID {
                        lastTabStackHideUptimeByPID[pid] = nowUptime
                    }
                } else if wasNewlyHiddenPID {
                    lastTabStackHideUptimeByPID[pid] = nowUptime
                }
            } else {
                tabStackAppHiddenWindowIDs.remove(wid)
                if cornerParkEnabled {
                    if tabStackCoveredBehindWindowIDs.contains(wid) {
                        tabStackHiddenWindowIDs.insert(wid)
                        continue
                    }
                    let alreadyTrackedParked = (retainedParkedTabWindowIDs.remove(wid) != nil)
                        || tabStackParkedWindowIDs.contains(wid)
                    let alreadyTrackedMinimized = retainedMinimizedTabWindowIDs.contains(wid)
                        || tabStackMinimizedWindowIDs.contains(wid)
                    if alreadyTrackedMinimized && !tabStackInFlightMinimizeWindowIDs.contains(wid) {
                        retainedMinimizedTabWindowIDs.remove(wid)
                        tabStackHiddenWindowIDs.insert(wid)
                        tabStackMinimizedWindowIDs.insert(wid)
                        if lastTabStackMinimizeUptimeByWindowID[wid] == nil {
                            lastTabStackMinimizeUptimeByWindowID[wid] = nowUptime
                        }
                        continue
                    }
                    if alreadyTrackedParked,
                       let existingOrig = tabStackParkedOriginalFramesByWindowID[wid],
                       let liveFrame = windowTracker.window(for: wid)?.frame,
                       cachedDisplayBounds.isEmpty || LiveWindowFrameParker.isFrameCornerParked(liveFrame, in: cachedDisplayBounds) {
                        tabStackHiddenWindowIDs.insert(wid)
                        tabStackParkedWindowIDs.insert(wid)
                        tabStackParkedOriginalFramesByWindowID[wid] = existingOrig
                        continue
                    }
                    let nonParkedFrame: PersistedRect? = {
                        if let existing = tabStackParkedOriginalFramesByWindowID[wid],
                           cachedDisplayBounds.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(existing.cgRect, in: cachedDisplayBounds) {
                            return existing
                        }
                        if let liveFrame = windowTracker.window(for: wid)?.frame,
                           !liveFrame.isNull, liveFrame.width > 0, liveFrame.height > 0,
                           cachedDisplayBounds.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(liveFrame, in: cachedDisplayBounds) {
                            return PersistedRect(liveFrame)
                        }
                        if let content = unclampedTabContentFrameByWindowID[wid],
                           !content.isNull, content.width > 0, content.height > 0 {
                            return PersistedRect(content)
                        }
                        if let req = lastRequestedFrameByWindowID[wid],
                           !req.isNull, req.width > 0, req.height > 0 {
                            return PersistedRect(req)
                        }
                        if let rec = stageManager.stageContaining(windowID: wid)?.windowRecords[wid]?.lastKnownFrame,
                           cachedDisplayBounds.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(rec.cgRect, in: cachedDisplayBounds) {
                            return rec
                        }
                        return nil
                    }()
                    if let originalFrame = nonParkedFrame {
                        let epoch = nextTabStackVisibilityEpoch(for: wid)
                        tabStackHiddenWindowIDs.insert(wid)
                        tabStackParkedWindowIDs.insert(wid)
                        tabStackParkedOriginalFramesByWindowID[wid] = originalFrame
                        lastTabStackHideActionUptime = nowUptime
                        var owningStageID = stageManager.activeStageID ?? StageID()
                        var owningDisplayKey = activeNonMirroredMonitors().first?.stableKey ?? ""
                        var owningPaneID = UUID()
                        for (sdKey, paneMap) in bentoPaneStatesByStageDisplay {
                            if let match = paneMap.first(where: { $0.value.windowIDs.contains(wid) }) {
                                owningStageID = sdKey.stageID
                                owningDisplayKey = sdKey.displayKey
                                owningPaneID = match.key
                                break
                            }
                        }
                        let bundleID = (windowTracker.window(for: wid)?.bundleIdentifier ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .lowercased()
                        parkedRecordsToPersist.append(
                            ParkedTabWindowRecord(
                                windowID: wid,
                                pid: pid,
                                bundleIdentifier: bundleID,
                                stageID: owningStageID,
                                displayKey: owningDisplayKey,
                                paneID: owningPaneID,
                                originalFrame: originalFrame,
                                parkedAt: parkedTimestamp
                            )
                        )
                        windowsToPark.append((wid, pid, originalFrame, epoch))
                        continue
                    }
                }
                let hadPendingUnminimize = tabStackPendingUnminimizeWindowIDs.remove(wid) != nil
                let alreadyTrackedMinimized = retainedMinimizedTabWindowIDs.remove(wid) != nil
                    || tabStackMinimizedWindowIDs.contains(wid)
                    || (hadPendingUnminimize && windowTracker.window(for: wid)?.isMinimized == true)
                if alreadyTrackedMinimized && !tabStackInFlightMinimizeWindowIDs.contains(wid) {
                    tabStackHiddenWindowIDs.insert(wid)
                    tabStackMinimizedWindowIDs.insert(wid)
                    if lastTabStackMinimizeUptimeByWindowID[wid] == nil {
                        lastTabStackMinimizeUptimeByWindowID[wid] = nowUptime
                    }
                    continue
                }
                let epoch = nextTabStackVisibilityEpoch(for: wid)
                tabStackHiddenWindowIDs.insert(wid)
                tabStackMinimizedWindowIDs.insert(wid)
                tabStackInFlightMinimizeWindowIDs.insert(wid)
                lastTabStackMinimizeUptimeByWindowID[wid] = nowUptime
                lastTabStackHideActionUptime = nowUptime
                windowsToMinimize.append((wid, pid, epoch))
            }
        }

        if !parkedRecordsToPersist.isEmpty {
            do {
                try stashJournal.recordParkedTabWindows(parkedRecordsToPersist)
            } catch {
                // P3-3: Never park off-screen without Watchdog crash-recovery journal backing.
                let unpersistedIDs = Set(parkedRecordsToPersist.map(\.windowID))
                OpenStageLog.stage.warning(
                    "Failed to persist parkedTabEntries (\(unpersistedIDs.count) window(s)): \(error.localizedDescription); skipping corner-park."
                )
                windowsToPark.removeAll { unpersistedIDs.contains($0.windowID) }
                for wid in unpersistedIDs {
                    tabStackParkedWindowIDs.remove(wid)
                    tabStackParkedOriginalFramesByWindowID.removeValue(forKey: wid)
                    tabStackHiddenWindowIDs.remove(wid)
                }
            }
        }

        pruneOrphanedTabStackAppHiddenPIDs(unhideEligible: true)

        var minimizedByPID: [pid_t: [WindowID]] = [:]
        for item in windowsToMinimize {
            minimizedByPID[item.pid, default: []].append(item.windowID)
        }

        let axVisibilityTask: Task<Void, Never>?
        if !windowsToUnpark.isEmpty || !windowsToUnminimize.isEmpty || !windowsToPark.isEmpty || !windowsToMinimize.isEmpty {
            axVisibilityTask = Task { @MainActor [weak self] in
                guard let self else { return }
                for item in windowsToUnpark {
                    guard self.tabStackVisibilityEpochByWindowID[item.windowID] == item.expectedEpoch,
                          !self.tabStackParkedWindowIDs.contains(item.windowID) else {
                        continue
                    }
                    _ = await self.completeTabStackUnpark(
                        item.windowID,
                        pid: item.pid,
                        originalFrame: item.originalFrame,
                        expectedEpoch: item.expectedEpoch
                    )
                }
                for item in windowsToUnminimize {
                    await self.completeTabStackUnminimize(
                        item.windowID,
                        pid: item.pid,
                        expectedEpoch: item.expectedEpoch
                    )
                }
                for item in windowsToPark {
                    guard self.tabStackVisibilityEpochByWindowID[item.windowID] == item.expectedEpoch,
                          self.tabStackParkedWindowIDs.contains(item.windowID) else {
                        continue
                    }
                    let rejectedBox = OSAllocatedUnfairLock<Bool>(initialState: false)
                    let parkedOK = await self.liveWindowFrameParker.parkOffscreenAsync(
                        windowID: item.windowID,
                        pid: item.pid,
                        originalFrame: item.originalFrame,
                        avoidAdjacentDisplaySpill: true,
                        onRejectedByClamp: { _, _ in
                            rejectedBox.withLock { $0 = true }
                        }
                    )
                    guard self.tabStackVisibilityEpochByWindowID[item.windowID] == item.expectedEpoch,
                          self.tabStackParkedWindowIDs.contains(item.windowID) else {
                        continue
                    }
                    if !parkedOK || rejectedBox.withLock({ $0 }) {
                        // FR-003: Clamp rejection fallback — coveredBehind when active tab encloses
                        // the rolled-back window, otherwise degrade ONLY this single window to AXMinimized.
                        self.tabStackParkedWindowIDs.remove(item.windowID)
                        self.tabStackParkedOriginalFramesByWindowID.removeValue(forKey: item.windowID)
                        try? self.stashJournal.removeRestoredParkedTabWindows([item.windowID])

                        let activeCoveringFrame: CGRect? = {
                            for paneMap in self.bentoPaneStatesByStageDisplay.values {
                                if let pane = paneMap.values.first(where: { $0.windowIDs.contains(item.windowID) }),
                                   let activeID = pane.activeWindowID,
                                   activeID != item.windowID {
                                    if let liveActive = self.windowTracker.window(for: activeID)?.frame,
                                       !liveActive.isNull, liveActive.width > 0, liveActive.height > 0 {
                                        return liveActive
                                    }
                                    return self.lastRequestedFrameByWindowID[activeID]
                                        ?? self.unclampedTabContentFrameByWindowID[activeID]
                                }
                            }
                            return nil
                        }()
                        let displayBoundsForCheck = self.connectedDisplayBoundsLock.withLock { $0 }
                        let rolledBackFrame: CGRect = {
                            if let liveFrame = self.liveWindowFrameParker.readFrame(of: item.windowID)?.cgRect,
                               !liveFrame.isNull, liveFrame.width > 0, liveFrame.height > 0,
                               displayBoundsForCheck.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(liveFrame, in: displayBoundsForCheck) {
                                return liveFrame
                            }
                            if let trackedFrame = self.windowTracker.window(for: item.windowID)?.frame,
                               !trackedFrame.isNull, trackedFrame.width > 0, trackedFrame.height > 0,
                               displayBoundsForCheck.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(trackedFrame, in: displayBoundsForCheck) {
                                return trackedFrame
                            }
                            return item.originalFrame.cgRect
                        }()
                        let isCovered = activeCoveringFrame.map {
                            $0.insetBy(dx: -1.0, dy: -1.0).contains(rolledBackFrame)
                        } ?? false
                        if isCovered {
                            self.tabStackCoveredBehindWindowIDs.insert(item.windowID)
                            self.tabStackHiddenWindowIDs.insert(item.windowID)
                        } else {
                            let fallbackEpoch = self.nextTabStackVisibilityEpoch(for: item.windowID)
                            self.tabStackMinimizedWindowIDs.insert(item.windowID)
                            self.tabStackHiddenWindowIDs.insert(item.windowID)
                            self.tabStackInFlightMinimizeWindowIDs.insert(item.windowID)
                            self.lastTabStackMinimizeUptimeByWindowID[item.windowID] = ProcessInfo.processInfo.systemUptime
                            let ok = await self.windowAccessibility.minimizeWindow(item.windowID, pid: item.pid)
                            guard self.tabStackVisibilityEpochByWindowID[item.windowID] == fallbackEpoch else {
                                continue
                            }
                            self.tabStackInFlightMinimizeWindowIDs.remove(item.windowID)
                            if !ok,
                               self.windowTracker.window(for: item.windowID)?.isMinimized != true {
                                self.tabStackMinimizedWindowIDs.remove(item.windowID)
                                self.tabStackHiddenWindowIDs.remove(item.windowID)
                                self.lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: item.windowID)
                            }
                        }
                    }
                }
                for item in windowsToMinimize {
                    guard self.tabStackVisibilityEpochByWindowID[item.windowID] == item.expectedEpoch,
                          self.tabStackMinimizedWindowIDs.contains(item.windowID) else {
                        continue
                    }
                    let ok = await self.windowAccessibility.minimizeWindow(item.windowID, pid: item.pid)
                    guard self.tabStackVisibilityEpochByWindowID[item.windowID] == item.expectedEpoch else {
                        continue
                    }
                    self.tabStackInFlightMinimizeWindowIDs.remove(item.windowID)
                    if !ok,
                       self.windowTracker.window(for: item.windowID)?.isMinimized != true {
                        self.tabStackMinimizedWindowIDs.remove(item.windowID)
                        self.tabStackHiddenWindowIDs.remove(item.windowID)
                        self.lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: item.windowID)
                    }
                }
            }
        } else {
            axVisibilityTask = nil
        }

        for retryPID in declinedHideRetryPIDs {
            tabStackDeclinedHideRetryTasksByPID[retryPID]?.cancel()
            let retryEpoch = (tabStackDeclinedHideRetryEpochByPID[retryPID] ?? 0) &+ 1
            tabStackDeclinedHideRetryEpochByPID[retryPID] = retryEpoch
            tabStackDeclinedHideRetryTasksByPID[retryPID] = Task { @MainActor [weak self] in
                defer {
                    if let self, self.tabStackDeclinedHideRetryEpochByPID[retryPID] == retryEpoch {
                        self.tabStackDeclinedHideRetryTasksByPID.removeValue(forKey: retryPID)
                    }
                }
                try? await Task.sleep(for: .milliseconds(80))
                guard let self,
                      !Task.isCancelled,
                      !self.isShutDown,
                      !self.stageManager.isSwitching,
                      self.tabStackDeclinedHideRetryEpochByPID[retryPID] == retryEpoch,
                      self.tabStackAppHiddenPIDs.contains(retryPID),
                      !self.stageManager.hasActiveOrRecentOverlayWindow(forPID: retryPID) else {
                    return
                }
                let liveVisibility = self.collectActiveMonitorTabStackVisibilitySets()
                guard !liveVisibility.active.contains(where: { self.resolvePIDForTabWindow($0) == retryPID }) else {
                    return
                }
                let driver = self.resolvedTabStackVisibilityDriver()
                self.lastTabStackHideUptimeByPID[retryPID] = ProcessInfo.processInfo.systemUptime
                if driver.visibilityStatus(for: retryPID) == .visible,
                   !driver.hideApplication(pid: retryPID) {
                    let matchingWIDs = Array(self.tabStackAppHiddenWindowIDs.filter {
                        self.resolvePIDForTabWindow($0) == retryPID && !liveVisibility.active.contains($0)
                    })
                    guard !matchingWIDs.isEmpty else { return }
                    let fallbackUptime = ProcessInfo.processInfo.systemUptime
                    var fallbackMinimizeItems: [(windowID: WindowID, expectedEpoch: UInt64)] = []
                    for w in matchingWIDs {
                        self.tabStackAppHiddenWindowIDs.remove(w)
                        _ = self.retainedMinimizedTabWindowIDs.remove(w)
                        let epoch = self.nextTabStackVisibilityEpoch(for: w)
                        self.tabStackHiddenWindowIDs.insert(w)
                        self.tabStackMinimizedWindowIDs.insert(w)
                        self.tabStackInFlightMinimizeWindowIDs.insert(w)
                        self.lastTabStackMinimizeUptimeByWindowID[w] = fallbackUptime
                        self.lastTabStackHideActionUptime = fallbackUptime
                        fallbackMinimizeItems.append((w, epoch))
                    }
                    self.pruneOrphanedTabStackAppHiddenPIDs(unhideEligible: false)
                    for item in fallbackMinimizeItems {
                        guard !Task.isCancelled,
                              !self.isShutDown,
                              self.tabStackVisibilityEpochByWindowID[item.windowID] == item.expectedEpoch,
                              self.tabStackMinimizedWindowIDs.contains(item.windowID) else {
                            continue
                        }
                        let minimized = await self.windowAccessibility.minimizeWindow(item.windowID, pid: retryPID)
                        guard self.tabStackVisibilityEpochByWindowID[item.windowID] == item.expectedEpoch else {
                            continue
                        }
                        self.tabStackInFlightMinimizeWindowIDs.remove(item.windowID)
                        if !minimized,
                           self.windowTracker.window(for: item.windowID)?.isMinimized != true {
                            self.tabStackMinimizedWindowIDs.remove(item.windowID)
                            self.tabStackHiddenWindowIDs.remove(item.windowID)
                            self.lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: item.windowID)
                        }
                    }
                }
            }
        }

        refreshHitTesterAndTitleBarMirrors()
        return TabStackVisibilitySyncResult(task: axVisibilityTask, minimizedByPID: minimizedByPID)
    }

    func restoreAllTabStackHiddenWindows(
        synchronous: Bool = false,
        includeRetainedMinimized: Bool = false,
        includeRetainedParked: Bool? = nil
    ) {
        let restoreRetainedParked = includeRetainedParked ?? includeRetainedMinimized
        let allStashedIDs = stashJournal.cachedStashedWindowIDs()
        let stageSets = activeStageVisibleAndInactiveOnlyWindowSets()
        let activeRetainedMinimized = retainedMinimizedTabWindowIDs.filter {
            !allStashedIDs.contains($0) && !stageSets.inactiveOnly.contains($0)
        }
        let activeRetainedParked = retainedParkedTabWindowIDs.filter {
            !allStashedIDs.contains($0) && !stageSets.inactiveOnly.contains($0)
        }
        let hasAny = !tabStackHiddenWindowIDs.isEmpty
            || !tabStackAppHiddenWindowIDs.isEmpty
            || !tabStackAppHiddenPIDs.isEmpty
            || !tabStackMinimizedWindowIDs.isEmpty
            || !tabStackParkedWindowIDs.isEmpty
            || !tabStackCoveredBehindWindowIDs.isEmpty
            || !tabStackPendingUnminimizeWindowIDs.isEmpty
            || !tabStackInFlightMinimizeWindowIDs.isEmpty
            || !tabStackDeclinedHideRetryTasksByPID.isEmpty
            || !activeRetainedMinimized.isEmpty
            || !activeRetainedParked.isEmpty
            || (includeRetainedMinimized && !retainedMinimizedTabWindowIDs.isEmpty)
            || (restoreRetainedParked && !retainedParkedTabWindowIDs.isEmpty)
        guard hasAny else { return }

        let parkedRestoreTargets: Set<WindowID> = restoreRetainedParked
            ? tabStackParkedWindowIDs.union(retainedParkedTabWindowIDs)
            : tabStackParkedWindowIDs.union(activeRetainedParked)
        var parkedBatch: [(windowID: WindowID, pid: pid_t, originalFrame: PersistedRect, expectedEpoch: UInt64)] = []
        var deadParkedJournalIDs: [WindowID] = []
        var keptParkedItems: [(windowID: WindowID, originalFrame: PersistedRect, retained: Bool)] = []
        for wid in parkedRestoreTargets {
            let epoch = nextTabStackVisibilityEpoch(for: wid)
            let blocked = allStashedIDs.contains(wid) || (!restoreRetainedParked && stageSets.inactiveOnly.contains(wid))
            if blocked {
                retainedParkedTabWindowIDs.insert(wid)
                continue
            }
            let wasRetained = retainedParkedTabWindowIDs.remove(wid) != nil
            let orig = tabStackParkedOriginalFramesByWindowID[wid]
            let pid = resolvePIDForTabWindow(wid)
            if let orig, let pid, pid > 0 {
                parkedBatch.append((windowID: wid, pid: pid, originalFrame: orig, expectedEpoch: epoch))
            } else if windowTracker.window(for: wid) == nil && (pid == nil || pid == 0) {
                tabStackParkedOriginalFramesByWindowID.removeValue(forKey: wid)
                deadParkedJournalIDs.append(wid)
            } else if let orig {
                // Live window missing PID temporarily: keep journal & parked tracking intact.
                keptParkedItems.append((windowID: wid, originalFrame: orig, retained: wasRetained))
            }
        }
        var confirmedJournalIDs = deadParkedJournalIDs
        if !parkedBatch.isEmpty {
            if synchronous {
                let batchInput = parkedBatch.map { (windowID: $0.windowID, pid: $0.pid, originalFrame: $0.originalFrame) }
                let results = liveWindowFrameParker.restoreFramesBatchSynchronously(batchInput, totalTimeout: .milliseconds(600))
                for item in parkedBatch {
                    if results[item.windowID] == true {
                        tabStackParkedOriginalFramesByWindowID.removeValue(forKey: item.windowID)
                        confirmedJournalIDs.append(item.windowID)
                    } else {
                        keptParkedItems.append((windowID: item.windowID, originalFrame: item.originalFrame, retained: restoreRetainedParked))
                    }
                }
            } else {
                let asyncItems = parkedBatch
                for item in asyncItems {
                    tabStackParkedOriginalFramesByWindowID.removeValue(forKey: item.windowID)
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for item in asyncItems {
                        _ = await self.completeTabStackUnpark(
                            item.windowID,
                            pid: item.pid,
                            originalFrame: item.originalFrame,
                            expectedEpoch: item.expectedEpoch
                        )
                    }
                }
            }
        }
        if !confirmedJournalIDs.isEmpty {
            try? stashJournal.removeRestoredParkedTabWindows(confirmedJournalIDs)
        }
        tabStackParkedWindowIDs.removeAll()
        tabStackCoveredBehindWindowIDs.removeAll()
        if restoreRetainedParked {
            retainedParkedTabWindowIDs.removeAll()
        }
        for item in keptParkedItems {
            tabStackParkedWindowIDs.insert(item.windowID)
            if item.retained {
                retainedParkedTabWindowIDs.insert(item.windowID)
            }
            tabStackParkedOriginalFramesByWindowID[item.windowID] = item.originalFrame
        }

        for (_, task) in tabStackDeclinedHideRetryTasksByPID {
            task.cancel()
        }
        tabStackDeclinedHideRetryTasksByPID.removeAll()
        tabStackDeclinedHideRetryEpochByPID.removeAll()
        tabStackInFlightMinimizeWindowIDs.removeAll()

        for wid in tabStackHiddenWindowIDs {
            if !allStashedIDs.contains(wid) && !stageSets.inactiveOnly.contains(wid) {
                _ = windowSpaceBridge.setWindowAlpha(1.0, for: wid)
                retainedAlphaZeroTabWindowIDs.remove(wid)
            } else {
                retainedAlphaZeroTabWindowIDs.insert(wid)
            }
        }

        if isTabStackSIPFallbackEnabled {
            let driver = resolvedTabStackVisibilityDriver()
            var unhiddenPIDs: [pid_t] = []
            for pid in tabStackAppHiddenPIDs where pid > 0 {
                let blockedByStash = stageManager.stages.contains { stage in
                    stage.windows.contains { wid in
                        (allStashedIDs.contains(wid) || stageSets.inactiveOnly.contains(wid))
                            && resolvePIDForTabWindow(wid) == pid
                    }
                }
                if !blockedByStash && !liveWindowVisibilityController.isPIDHiddenByOpenStage(pid) {
                    if driver.visibilityStatus(for: pid) == .hidden {
                        _ = driver.unhideApplication(pid: pid)
                    }
                    unhiddenPIDs.append(pid)
                }
            }
            if !unhiddenPIDs.isEmpty {
                windowTracker.markApplicationsUnhidden(pids: Set(unhiddenPIDs))
            }

            let minTargets: Set<WindowID> = includeRetainedMinimized
                ? tabStackMinimizedWindowIDs
                    .union(retainedMinimizedTabWindowIDs)
                    .union(tabStackPendingUnminimizeWindowIDs)
                : tabStackMinimizedWindowIDs
                    .union(activeRetainedMinimized)
                    .union(tabStackPendingUnminimizeWindowIDs)
            var windowsToUnminimize: [(WindowID, pid_t, UInt64)] = []
            for wid in minTargets {
                let epoch = nextTabStackVisibilityEpoch(for: wid)
                let blocked = allStashedIDs.contains(wid) || (!includeRetainedMinimized && stageSets.inactiveOnly.contains(wid))
                if blocked {
                    tabStackPendingUnminimizeWindowIDs.remove(wid)
                    retainedMinimizedTabWindowIDs.insert(wid)
                    continue
                }
                retainedMinimizedTabWindowIDs.remove(wid)
                lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: wid)
                if let pid = resolvePIDForTabWindow(wid), pid > 0 {
                    if synchronous {
                        tabStackPendingUnminimizeWindowIDs.remove(wid)
                        _ = unminimizeTabStackWindowSynchronouslyIfNeeded(wid, pid: pid)
                    } else {
                        tabStackPendingUnminimizeWindowIDs.insert(wid)
                        recordTabStackUnminimizeInitiated(for: wid)
                        windowsToUnminimize.append((wid, pid, epoch))
                    }
                } else {
                    tabStackPendingUnminimizeWindowIDs.remove(wid)
                }
            }
            if !windowsToUnminimize.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for (wid, pid, epoch) in windowsToUnminimize {
                        await self.completeTabStackUnminimize(wid, pid: pid, expectedEpoch: epoch)
                    }
                }
            }
        }

        tabStackHiddenWindowIDs.removeAll()
        for item in keptParkedItems {
            tabStackHiddenWindowIDs.insert(item.windowID)
        }
        tabStackAppHiddenWindowIDs.removeAll()
        tabStackAppHiddenPIDs.removeAll()
        tabStackMinimizedWindowIDs.removeAll()
        tabStackInFlightMinimizeWindowIDs.removeAll()
        lastTabStackMinimizeUptimeByWindowID.removeAll()
        if includeRetainedMinimized {
            retainedMinimizedTabWindowIDs.removeAll()
        }
        refreshHitTesterAndTitleBarMirrors()
    }

    /// P3-2: Re-evaluates clamp-fallback `coveredBehind` siblings after pane geometry changes
    /// (resize/split/retile), promoting any now-uncovered sibling to single-window `AXMinimized`.
    @MainActor
    func reevaluateCoveredBehindTabSiblingsIfNeeded() async {
        guard !tabStackCoveredBehindWindowIDs.isEmpty else { return }
        let displayBounds = connectedDisplayBoundsLock.withLock { $0 }
        let candidates = Array(tabStackCoveredBehindWindowIDs)
        for wid in candidates {
            guard tabStackCoveredBehindWindowIDs.contains(wid) else { continue }
            var activeCoveringFrame: CGRect?
            for paneMap in bentoPaneStatesByStageDisplay.values {
                if let pane = paneMap.values.first(where: { $0.windowIDs.contains(wid) }),
                   let activeID = pane.activeWindowID,
                   activeID != wid {
                    if let liveActive = windowTracker.window(for: activeID)?.frame,
                       !liveActive.isNull, liveActive.width > 0, liveActive.height > 0 {
                        activeCoveringFrame = liveActive
                    } else {
                        activeCoveringFrame = lastRequestedFrameByWindowID[activeID]
                            ?? unclampedTabContentFrameByWindowID[activeID]
                    }
                    break
                }
            }
            guard let activeCoveringFrame else {
                tabStackCoveredBehindWindowIDs.remove(wid)
                continue
            }
            let coveredFrame: CGRect? = {
                if let live = liveWindowFrameParker.readFrame(of: wid)?.cgRect,
                   !live.isNull, live.width > 0, live.height > 0,
                   displayBounds.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(live, in: displayBounds) {
                    return live
                }
                if let tracked = windowTracker.window(for: wid)?.frame,
                   !tracked.isNull, tracked.width > 0, tracked.height > 0,
                   displayBounds.isEmpty || !LiveWindowFrameParker.isFrameCornerParked(tracked, in: displayBounds) {
                    return tracked
                }
                return nil
            }()
            guard let coveredFrame,
                  !activeCoveringFrame.insetBy(dx: -1.0, dy: -1.0).contains(coveredFrame) else {
                continue
            }
            tabStackCoveredBehindWindowIDs.remove(wid)
            guard let pid = resolvePIDForTabWindow(wid), pid > 0 else {
                tabStackHiddenWindowIDs.remove(wid)
                continue
            }
            let fallbackEpoch = nextTabStackVisibilityEpoch(for: wid)
            tabStackMinimizedWindowIDs.insert(wid)
            tabStackHiddenWindowIDs.insert(wid)
            tabStackInFlightMinimizeWindowIDs.insert(wid)
            lastTabStackMinimizeUptimeByWindowID[wid] = ProcessInfo.processInfo.systemUptime
            let ok = await windowAccessibility.minimizeWindow(wid, pid: pid)
            guard tabStackVisibilityEpochByWindowID[wid] == fallbackEpoch else { continue }
            tabStackInFlightMinimizeWindowIDs.remove(wid)
            if !ok, windowTracker.window(for: wid)?.isMinimized != true {
                tabStackMinimizedWindowIDs.remove(wid)
                tabStackHiddenWindowIDs.remove(wid)
                lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: wid)
            }
        }
    }

    /// Computes the floating frame for a window detached ("↗") from a Tabbed pane so it clears
    /// active top/bottom/side tab strips cleanly and never sits hidden under the top tab bar.
    public static func detachedFloatFrame(
        for windowSize: CGSize,
        in monitor: MonitorSnapshot,
        tabBarConfig: BentoTabBarLayoutConfig,
        paneTabBarFrames: [CGRect] = []
    ) -> CGRect {
        let visible = monitor.safeAreaFrame.isEmpty ? monitor.visibleFrame : monitor.safeAreaFrame
        guard visible.width > 1, visible.height > 1 else {
            return .zero
        }

        let barMargin: CGFloat = 12.0
        var reservedTop = visible.minY
        var reservedBottom = visible.maxY
        var reservedLeft = visible.minX
        var reservedRight = visible.maxX

        if !tabBarConfig.autoHideTabBar {
            let pad2 = max(0, tabBarConfig.tabBarPadding) * 2.0
            switch tabBarConfig.placement {
            case .top:
                reservedTop = max(reservedTop, visible.minY + tabBarConfig.tabBarHeight + pad2 + barMargin)
            case .bottom:
                reservedBottom = min(reservedBottom, visible.maxY - (tabBarConfig.tabBarHeight + pad2 + barMargin))
            case .left:
                let railWidth = tabBarConfig.displayMode == .iconsOnly
                    ? tabBarConfig.iconRailWidth
                    : tabBarConfig.verticalBarWidth
                reservedLeft = max(reservedLeft, visible.minX + railWidth + pad2 + barMargin)
            case .right:
                let railWidth = tabBarConfig.displayMode == .iconsOnly
                    ? tabBarConfig.iconRailWidth
                    : tabBarConfig.verticalBarWidth
                reservedRight = min(reservedRight, visible.maxX - (railWidth + pad2 + barMargin))
            }
        }

        for bar in paneTabBarFrames where !bar.isEmpty && bar.intersects(visible) {
            if bar.width >= bar.height {
                if bar.midY < visible.midY {
                    reservedTop = max(reservedTop, bar.maxY + barMargin)
                } else {
                    reservedBottom = min(reservedBottom, bar.minY - barMargin)
                }
            } else {
                if bar.midX < visible.midX {
                    reservedLeft = max(reservedLeft, bar.maxX + barMargin)
                } else {
                    reservedRight = min(reservedRight, bar.minX - barMargin)
                }
            }
        }

        let safeLeft = ceil(min(reservedLeft, visible.maxX - 1))
        let safeTop = ceil(min(reservedTop, visible.maxY - 1))
        let safeRight = floor(min(visible.maxX, max(safeLeft + 1, reservedRight)))
        let safeBottom = floor(min(visible.maxY, max(safeTop + 1, reservedBottom)))

        let usableWidth = max(1, safeRight - safeLeft)
        let usableHeight = max(1, safeBottom - safeTop)

        let targetWidth: CGFloat = (windowSize.width > 80 && windowSize.width.isFinite)
            ? min(windowSize.width, usableWidth)
            : max(min(680, usableWidth), usableWidth * 0.70)
        let targetHeight: CGFloat = (windowSize.height > 80 && windowSize.height.isFinite)
            ? min(windowSize.height, usableHeight)
            : max(min(480, usableHeight), usableHeight * 0.70)

        let centeredX = safeLeft + max(0, (usableWidth - targetWidth) * 0.5)
        let centeredY = safeTop + max(0, (usableHeight - targetHeight) * 0.5)
        return CGRect(
            x: max(safeLeft, centeredX.rounded()),
            y: max(safeTop, centeredY.rounded()),
            width: min(usableWidth, max(1, targetWidth.rounded())),
            height: min(usableHeight, max(1, targetHeight.rounded()))
        )
    }

    func handlePresetTearOffTab(paneID: UUID, windowID: WindowID) async {
        await handlePresetTearOffTabs(paneID: paneID, windowIDs: [windowID])
    }

    func handlePresetTearOffTabs(paneID: UUID, windowIDs: [WindowID]) async {
        var uniqueIDs: [WindowID] = []
        var seen = Set<WindowID>()
        for wid in windowIDs where seen.insert(wid).inserted {
            uniqueIDs.append(wid)
        }
        guard let firstWID = uniqueIDs.first else { return }
        autoRetileTask?.cancel()
        autoRetileTask = nil
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active, fallbackWindowID: firstWID) else {
            return
        }
        let monitor = resolved.monitor
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: monitor.stableKey, effectiveMode: effectiveMode) else {
            return
        }
        var paneStates = bentoPaneStatesByStageDisplay[resolved.sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        let previousSourceActive = paneStates[resolved.realPaneID]?.activeWindowID
        let tabBarConfig = currentTabBarLayoutConfig(
            for: config.preset,
            reserveOverride: config.reserveTabBarSpace,
            heightOverride: config.tabBarHeight
        )
        let paneTabBarFrames = presetPaneTabOverlayController.activeModels.values.map(\.cgTabBarFrame)
        var detachedMutations: [WindowFrameMutation] = []
        for (offsetIndex, wid) in uniqueIDs.enumerated() {
            let baseFloatFrame = Self.detachedFloatFrame(
                for: windowTracker.window(for: wid)?.frame.size ?? .zero,
                in: monitor,
                tabBarConfig: tabBarConfig,
                paneTabBarFrames: paneTabBarFrames
            )
            let cascade = CGFloat(offsetIndex) * 24.0
            let safe = monitor.safeAreaFrame
            let maxX = max(safe.minX, safe.maxX - baseFloatFrame.width)
            let maxY = max(safe.minY, safe.maxY - baseFloatFrame.height)
            let cascadedFrame = CGRect(
                x: min(max(safe.minX, baseFloatFrame.origin.x + cascade), maxX),
                y: min(max(safe.minY, baseFloatFrame.origin.y + cascade), maxY),
                width: baseFloatFrame.width,
                height: baseFloatFrame.height
            )
            if let mutation = try? bentoSolver.tearOffToFloat(wid, fromPane: resolved.realPaneID, floatFrame: cascadedFrame, paneStates: &paneStates) {
                detachedMutations.append(mutation)
            }
        }
        guard !detachedMutations.isEmpty else { return }

        pushUndoSnapshot(reason: "tearOffTab", for: targetStage)
        for mutation in detachedMutations {
            windowBehaviorRules.setWindowFloating(true, windowID: mutation.windowID)
        }
        zoomedPaneIDByStageDisplay.removeValue(forKey: resolved.sdKey)
        bentoPaneStatesByStageDisplay[resolved.sdKey] = paneStates
        let promotedSourceActive = paneStates[resolved.realPaneID]?.activeWindowID
        typealias TabStackActivationPrep = (ownerPID: pid_t?, wasTrackedMinimized: Bool, didUnhideApplication: Bool, wasTrackedParked: Bool, restoredParkedFrame: PersistedRect?, epoch: UInt64)
        var promotedPrep: TabStackActivationPrep?
        if let promotedSourceActive, promotedSourceActive != previousSourceActive {
            promotedPrep = prepareTabStackWindowForActivation(promotedSourceActive)
            if promotedPrep?.wasTrackedParked == true,
               let pid = promotedPrep?.ownerPID, pid > 0,
               let orig = promotedPrep?.restoredParkedFrame
                   ?? unclampedTabContentFrameByWindowID[promotedSourceActive].map(PersistedRect.init)
                   ?? stageManager.stageContaining(windowID: promotedSourceActive)?.windowRecords[promotedSourceActive]?.lastKnownFrame {
                _ = await completeTabStackUnpark(promotedSourceActive, pid: pid, originalFrame: orig, expectedEpoch: promotedPrep?.epoch ?? 0)
            }
        }
        var detachedPreps: [WindowID: Bool] = [:]
        for mutation in detachedMutations {
            let prep = prepareTabStackWindowForActivation(mutation.windowID)
            if prep.wasTrackedParked,
               let ownerPID = prep.ownerPID, ownerPID > 0,
               let orig = prep.restoredParkedFrame
                   ?? unclampedTabContentFrameByWindowID[mutation.windowID].map(PersistedRect.init)
                   ?? stageManager.stageContaining(windowID: mutation.windowID)?.windowRecords[mutation.windowID]?.lastKnownFrame {
                _ = await completeTabStackUnpark(mutation.windowID, pid: ownerPID, originalFrame: orig, expectedEpoch: prep.epoch)
            }
            if prep.wasTrackedMinimized, let ownerPID = prep.ownerPID, ownerPID > 0 {
                await completeTabStackUnminimize(mutation.windowID, pid: ownerPID, expectedEpoch: prep.epoch)
            }
            restoreTabStackAlphaAndUnhide(mutation.windowID)
            detachedPreps[mutation.windowID] = prep.didUnhideApplication
            lastRequestedFrameByWindowID.removeValue(forKey: mutation.windowID)
        }
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        syncTabStackInactiveVisibility(activeWindows: visibility.active, inactiveWindows: visibility.inactive)
        refreshActiveOverlaysFromStoredState()
        if let promotedSourceActive, let promotedPrep, promotedSourceActive != previousSourceActive {
            if promotedPrep.wasTrackedMinimized, let pid = promotedPrep.ownerPID, pid > 0 {
                await completeTabStackUnminimize(promotedSourceActive, pid: pid, expectedEpoch: promotedPrep.epoch)
            }
            await stageManager.ensureWindowVisible(promotedSourceActive, wasRecentlyUnhidden: promotedPrep.didUnhideApplication)
        }
        for mutation in detachedMutations {
            await stageManager.ensureWindowVisible(
                mutation.windowID,
                wasRecentlyUnhidden: detachedPreps[mutation.windowID] ?? false
            )
            _ = try? await windowAccessibility.applyFrame(mutation.frame, to: mutation.windowID, animated: false)
            _ = try? await windowAccessibility.raiseWindow(mutation.windowID)
        }
        if runtimeConfiguration.orderPanelsOnScreen,
           let leadWID = detachedMutations.last?.windowID,
           let pid = windowTracker.window(for: leadWID)?.pid ?? targetStage.windowRecords[leadWID]?.pid,
           pid > 0 {
            NSRunningApplication(processIdentifier: pid)?.activate()
        }
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func handlePresetLaunchApp(paneID: UUID, bundleID: String) {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode) else {
            return
        }
        var paneStates = bentoPaneStatesByStageDisplay[resolved.sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        guard (try? bentoSolver.launchAppInEmptyPane(bundleID: bundleID, paneID: resolved.realPaneID, paneStates: &paneStates)) != nil else {
            return
        }
        bentoPaneStatesByStageDisplay[resolved.sdKey] = paneStates
        refreshActiveOverlaysFromStoredState()
        stageManager.suppressAppRouting(
            forBundleIdentifier: bundleID,
            targetStageID: targetStage.id,
            duration: 12.0
        )
        if runtimeConfiguration.orderPanelsOnScreen,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        }
    }

    @discardableResult
    func handlePresetMergeDrop(windowID: WindowID, sourcePaneID: UUID?, targetPaneID: UUID) async -> Bool {
        await handlePresetMergeDrop(
            windowIDs: [windowID],
            leadWindowID: windowID,
            sourcePaneID: sourcePaneID,
            targetPaneID: targetPaneID
        )
    }

    @discardableResult
    func handlePresetMergeDrop(
        windowIDs: [WindowID],
        leadWindowID: WindowID? = nil,
        sourcePaneID: UUID?,
        targetPaneID: UUID
    ) async -> Bool {
        var uniqueIDs: [WindowID] = []
        var seen = Set<WindowID>()
        for wid in windowIDs where seen.insert(wid).inserted {
            uniqueIDs.append(wid)
        }
        guard let firstWID = uniqueIDs.first else { return false }
        let effectiveLead = leadWindowID.flatMap { seen.contains($0) ? $0 : nil } ?? firstWID
        guard let active = stageManager.activeStage,
              let resolvedTarget = resolveOverlayPaneContext(overlayPaneID: targetPaneID, active: active, fallbackWindowID: effectiveLead) else {
            return false
        }
        let targetMonitor = resolvedTarget.monitor
        let targetStage = resolvedTarget.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: targetMonitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: targetMonitor.stableKey, effectiveMode: effectiveMode) else {
            return false
        }

        let resolvedSource = sourcePaneID.flatMap { resolveOverlayPaneContext(overlayPaneID: $0, active: active) }
        let sameDisplaySourcePaneID: UUID? = (resolvedSource?.sdKey == resolvedTarget.sdKey) ? resolvedSource?.realPaneID : nil

        var paneStates = bentoPaneStatesByStageDisplay[resolvedTarget.sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        let previousSourceActive: WindowID? = {
            guard let resolvedSource else { return nil }
            if resolvedSource.sdKey == resolvedTarget.sdKey {
                return paneStates[resolvedSource.realPaneID]?.activeWindowID
            }
            return bentoPaneStatesByStageDisplay[resolvedSource.sdKey]?[resolvedSource.realPaneID]?.activeWindowID
        }()
        let wasAlreadyActiveInTarget = uniqueIDs.count == 1
            && (sameDisplaySourcePaneID == resolvedTarget.realPaneID)
            && (paneStates[resolvedTarget.realPaneID]?.activeWindowID == effectiveLead)
            && (windowBehaviorRules.runtimeWindowBehaviorOverride(for: effectiveLead) != .keepFloating)
        var mergedAny = false
        for wid in uniqueIDs {
            if (try? bentoSolver.mergeTab(
                wid,
                fromPane: sameDisplaySourcePaneID,
                intoPane: resolvedTarget.realPaneID,
                activate: (wid == effectiveLead),
                preset: config.preset,
                paneStates: &paneStates
            )) != nil {
                mergedAny = true
            }
        }
        guard mergedAny else {
            return false
        }
        if var targetPaneState = paneStates[resolvedTarget.realPaneID],
           let leadIdx = targetPaneState.windowIDs.firstIndex(of: effectiveLead) {
            targetPaneState.activeTabIndex = leadIdx
            targetPaneState.recordMRUFocus(effectiveLead)
            paneStates[resolvedTarget.realPaneID] = targetPaneState
        }
        cancelPendingPostAnimationRaise()
        resetImplicitTabActivationOscillation(forPaneIDs: paneStates.keys)
        lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime
        tabStackSelectionInFlightCount += 1
        defer { tabStackSelectionInFlightCount = max(0, tabStackSelectionInFlightCount - 1) }
        if !wasAlreadyActiveInTarget {
            pushUndoSnapshot(reason: "mergeTab", for: targetStage)
        }
        zoomedPaneIDByStageDisplay.removeValue(forKey: resolvedTarget.sdKey)
        for wid in uniqueIDs where windowBehaviorRules.runtimeWindowBehaviorOverride(for: wid) == .keepFloating {
            windowBehaviorRules.setWindowFloating(false, windowID: wid)
        }
        var promotedCrossDisplayActive: WindowID?
        if let resolvedSource,
           resolvedSource.sdKey != resolvedTarget.sdKey,
           var sourceStates = bentoPaneStatesByStageDisplay[resolvedSource.sdKey],
           var sourcePane = sourceStates[resolvedSource.realPaneID] {
            sourcePane.removeWindowsWithMRUFallback(Set(uniqueIDs))
            promotedCrossDisplayActive = sourcePane.activeWindowID
            sourceStates[resolvedSource.realPaneID] = sourcePane
            bentoPaneStatesByStageDisplay[resolvedSource.sdKey] = sourceStates
        }
        bentoPaneStatesByStageDisplay[resolvedTarget.sdKey] = paneStates
        let promotedSourceActive: WindowID? = {
            guard let resolvedSource, resolvedSource.realPaneID != resolvedTarget.realPaneID || resolvedSource.sdKey != resolvedTarget.sdKey else {
                return nil
            }
            let current = (resolvedSource.sdKey == resolvedTarget.sdKey)
                ? paneStates[resolvedSource.realPaneID]?.activeWindowID
                : promotedCrossDisplayActive
            return (current != previousSourceActive) ? current : nil
        }()
        let (safeArea, gap) = effectiveLayoutSafeArea(for: targetMonitor)
        let solved = bentoSolver.solve(
            preset: config.preset,
            in: safeArea,
            gap: gap,
            paneStates: paneStates,
            tabBarConfig: currentTabBarLayoutConfig(
                for: config.preset,
                reserveOverride: config.reserveTabBarSpace,
                heightOverride: config.tabBarHeight
            )
        )
        let fallbackTargetFrame = solved.pane(id: resolvedTarget.realPaneID)?.contentFrame ?? safeArea
        let transferProtectedIDs = Set(uniqueIDs)
        stageManager.beginCrossDisplayTransferProtection(for: transferProtectedIDs)
        defer { stageManager.endCrossDisplayTransferProtection(for: transferProtectedIDs) }
        for wid in uniqueIDs {
            let winFrame = solved.windowMutations.first(where: { $0.windowID == wid })?.frame ?? fallbackTargetFrame
            await transferDroppedWindowOwnershipIfNeeded(
                wid,
                to: targetStage,
                on: targetMonitor,
                targetFrame: winFrame
            )
        }
        let targetFrame = solved.windowMutations.first(where: { $0.windowID == effectiveLead })?.frame ?? fallbackTargetFrame
        let prep = prepareTabStackWindowForActivation(effectiveLead)
        if prep.wasTrackedParked,
           let ownerPID = prep.ownerPID, ownerPID > 0,
           let orig = prep.restoredParkedFrame
               ?? unclampedTabContentFrameByWindowID[effectiveLead].map(PersistedRect.init)
               ?? stageManager.stageContaining(windowID: effectiveLead)?.windowRecords[effectiveLead]?.lastKnownFrame {
            _ = await completeTabStackUnpark(effectiveLead, pid: ownerPID, originalFrame: orig, expectedEpoch: prep.epoch)
        }
        if prep.wasTrackedMinimized, let ownerPID = prep.ownerPID, ownerPID > 0 {
            await completeTabStackUnminimize(effectiveLead, pid: ownerPID, expectedEpoch: prep.epoch)
        }
        var promotedPrep: (ownerPID: pid_t?, wasTrackedMinimized: Bool, didUnhideApplication: Bool, wasTrackedParked: Bool, restoredParkedFrame: PersistedRect?, epoch: UInt64)?
        if let promotedSourceActive {
            promotedPrep = prepareTabStackWindowForActivation(promotedSourceActive)
            if promotedPrep?.wasTrackedParked == true,
               let pid = promotedPrep?.ownerPID, pid > 0,
               let orig = promotedPrep?.restoredParkedFrame
                   ?? unclampedTabContentFrameByWindowID[promotedSourceActive].map(PersistedRect.init)
                   ?? stageManager.stageContaining(windowID: promotedSourceActive)?.windowRecords[promotedSourceActive]?.lastKnownFrame {
                _ = await completeTabStackUnpark(promotedSourceActive, pid: pid, originalFrame: orig, expectedEpoch: promotedPrep?.epoch ?? 0)
            }
            if promotedPrep?.wasTrackedMinimized == true, let pid = promotedPrep?.ownerPID, pid > 0 {
                await completeTabStackUnminimize(promotedSourceActive, pid: pid, expectedEpoch: promotedPrep?.epoch)
            }
        }
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        syncTabStackInactiveVisibility(activeWindows: visibility.active, inactiveWindows: visibility.inactive)
        if let promotedSourceActive, let promotedPrep {
            await stageManager.ensureWindowVisible(promotedSourceActive, wasRecentlyUnhidden: promotedPrep.didUnhideApplication)
        }
        await stageManager.ensureWindowVisible(effectiveLead, wasRecentlyUnhidden: prep.didUnhideApplication)
        var targets: [WindowID: CGRect] = [:]
        for mutation in solved.windowMutations {
            guard !tabStackAppHiddenWindowIDs.contains(mutation.windowID),
                  !isWindowMinimizedByTabStack(mutation.windowID) else {
                continue
            }
            targets[mutation.windowID] = mutation.frame
        }
        refreshActiveOverlaysFromStoredState()
        await applyTargetFrames(targets)
        let monitors = activeNonMirroredMonitors()
        if windowTracker.window(for: effectiveLead).flatMap({ resolvedMonitor(for: $0, in: monitors)?.stableKey }) != targetMonitor.stableKey {
            if preferencesStore.springAnimationEnabled {
                _ = try? await windowAccessibility.applyFrame(targetFrame, to: effectiveLead, animated: false)
            }
            await windowTracker.refreshNow()
        }
        let activeWindows = config.preset.rootNode.allPaneIDs.compactMap { paneStates[$0]?.activeWindowID }
        await performOrSchedulePostAnimationRaise(
            specs: [(stageID: targetStage.id, orderedActiveWindows: activeWindows, focusedWindowID: effectiveLead)],
            activateFocusedTab: true
        )
        lastRetileStructureSignature = currentLayoutSignature()
        scheduleWorkspaceLayoutSave(reason: .manual)
        return true
    }

    func handlePresetOptionSwap(sourcePaneID: UUID, targetPaneID: UUID, swapAllTabs: Bool = false) async {
        guard let active = stageManager.activeStage,
              let resolvedTarget = resolveOverlayPaneContext(overlayPaneID: targetPaneID, active: active),
              let resolvedSource = resolveOverlayPaneContext(overlayPaneID: sourcePaneID, active: active),
              resolvedSource.sdKey == resolvedTarget.sdKey else {
            return
        }
        let monitor = resolvedTarget.monitor
        let targetStage = resolvedTarget.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: monitor.stableKey, effectiveMode: effectiveMode) else {
            return
        }
        var paneStates = bentoPaneStatesByStageDisplay[resolvedTarget.sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        guard (try? bentoSolver.optionSwap(paneA: resolvedSource.realPaneID, paneB: resolvedTarget.realPaneID, swapAllTabs: swapAllTabs, preset: config.preset, paneStates: &paneStates)) != nil else {
            return
        }
        tabStackSelectionInFlightCount += 1
        defer { tabStackSelectionInFlightCount = max(0, tabStackSelectionInFlightCount - 1) }
        pushUndoSnapshot(reason: "optionSwap", for: targetStage)
        bentoPaneStatesByStageDisplay[resolvedTarget.sdKey] = paneStates
        let (safeArea, gap) = effectiveLayoutSafeArea(for: monitor)
        let solved = bentoSolver.solve(
            preset: config.preset,
            in: safeArea,
            gap: gap,
            paneStates: paneStates,
            tabBarConfig: currentTabBarLayoutConfig(
                for: config.preset,
                reserveOverride: config.reserveTabBarSpace,
                heightOverride: config.tabBarHeight
            )
        )
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        syncTabStackInactiveVisibility(activeWindows: visibility.active, inactiveWindows: visibility.inactive)
        refreshActiveOverlaysFromStoredState()
        var targets: [WindowID: CGRect] = [:]
        for mutation in solved.windowMutations {
            guard !tabStackAppHiddenWindowIDs.contains(mutation.windowID),
                  !isWindowMinimizedByTabStack(mutation.windowID) else {
                continue
            }
            targets[mutation.windowID] = mutation.frame
        }
        await applyTargetFrames(targets)
        let activeWindows = config.preset.rootNode.allPaneIDs.compactMap { paneStates[$0]?.activeWindowID }
        let focusedOnMonitor = targetStage.focusedWindowByDisplay[monitor.stableKey] ?? targetStage.focusedWindowID
        await performOrSchedulePostAnimationRaise(
            specs: [(stageID: targetStage.id, orderedActiveWindows: activeWindows, focusedWindowID: focusedOnMonitor)]
        )
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func handlePresetReorderTab(paneID: UUID, windowID: WindowID, toIndex: Int) async {
        await handlePresetReorderTabs(paneID: paneID, windowIDs: [windowID], leadWindowID: windowID, toIndex: toIndex)
    }

    func handlePresetReorderTabs(paneID: UUID, windowIDs: [WindowID], leadWindowID: WindowID? = nil, toIndex: Int) async {
        guard let firstWID = windowIDs.first else { return }
        let effectiveLead = leadWindowID.flatMap { windowIDs.contains($0) ? $0 : nil } ?? firstWID
        presetPaneTabOverlayController.clearAllDropHighlights()
        tabStackDropOverlayController.dismiss()
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active, fallbackWindowID: effectiveLead) else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode) else {
            return
        }
        var paneStates = bentoPaneStatesByStageDisplay[resolved.sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        guard (try? bentoSolver.reorderTabs(
            windowIDs,
            leadWindowID: effectiveLead,
            toIndex: toIndex,
            inPane: resolved.realPaneID,
            paneStates: &paneStates
        )) != nil else {
            return
        }
        OpenStageLog.app.info(
            "Reordered \(windowIDs.count) tab window(s) (lead=\(effectiveLead.rawValue)) to index \(toIndex) in pane \(resolved.realPaneID.uuidString) on stage \(targetStage.name)."
        )
        pushUndoSnapshot(reason: "reorderTab", for: targetStage)
        await commitTabStackSelection(
            sdKey: resolved.sdKey,
            paneStates: paneStates,
            activeWindowID: effectiveLead
        )
    }

    func handlePresetSplitPane(paneID: UUID, axis: BentoSplitAxisRecord) async {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode),
              !config.preset.isLockedStructure else {
            return
        }
        let basePreset = tabbedPresetStore.assignedPreset(for: targetStage.id)
            ?? tabbedPresetStore.allPresets().first
            ?? config.preset
        var updatedPreset = isolatedEditablePreset(from: basePreset, forStageID: targetStage.id)
        var paneStates = bentoPaneStatesByStageDisplay[resolved.sdKey] ?? bentoSolver.initialPaneStates(for: updatedPreset)
        let nextPaneTitle = String(
            format: L10n.string("settings.bento_box.default_pane_name", language: preferencesStore.languageOverride),
            updatedPreset.rootNode.paneCount + 1
        )
        guard (try? bentoSolver.splitPane(
            targetPaneID: resolved.realPaneID,
            axis: axis,
            ratio: 0.5,
            newPaneTitle: nextPaneTitle,
            in: &updatedPreset,
            paneStates: &paneStates
        )) != nil else {
            return
        }
        pushUndoSnapshot(reason: "splitPane", for: targetStage)
        dismissedEmptyTabStageDisplays.remove(resolved.sdKey)
        zoomedPaneIDByStageDisplay.removeValue(forKey: resolved.sdKey)
        try? tabbedPresetStore.upsertPreset(updatedPreset, persist: true)
        try? tabbedPresetStore.assignPreset(updatedPreset.id, to: targetStage.id, persist: true)
        syncLastKnownBentoPreset(updatedPreset, primaryStageID: targetStage.id)
        bentoPaneStatesByStageDisplay[resolved.sdKey] = paneStates
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func handlePresetRemovePane(paneID: UUID, recordUndo: Bool = true) async {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode),
              !config.preset.isLockedStructure,
              config.preset.rootNode.paneCount > 1 else {
            return
        }
        var updatedPreset = isolatedEditablePreset(from: config.preset, forStageID: targetStage.id)
        var paneStates = bentoPaneStatesByStageDisplay[resolved.sdKey] ?? bentoSolver.initialPaneStates(for: updatedPreset)
        let survivingPaneID = updatedPreset.rootNode.allPaneIDs.first(where: { $0 != resolved.realPaneID })
        if let survivingPaneID,
           let displacedWindows = paneStates[resolved.realPaneID]?.windowIDs,
           !displacedWindows.isEmpty {
            for wid in displacedWindows {
                try? bentoSolver.mergeTab(
                    wid,
                    fromPane: resolved.realPaneID,
                    intoPane: survivingPaneID,
                    activate: false,
                    preset: updatedPreset,
                    paneStates: &paneStates
                )
            }
        }
        if let survivingPaneID {
            for (otherSDKey, var otherPaneStates) in bentoPaneStatesByStageDisplay
            where otherSDKey.stageID == targetStage.id && otherSDKey != resolved.sdKey {
                if let displaced = otherPaneStates[resolved.realPaneID]?.windowIDs, !displaced.isEmpty {
                    for wid in displaced {
                        try? bentoSolver.mergeTab(
                            wid,
                            fromPane: resolved.realPaneID,
                            intoPane: survivingPaneID,
                            activate: false,
                            preset: updatedPreset,
                            paneStates: &otherPaneStates
                        )
                    }
                    bentoPaneStatesByStageDisplay[otherSDKey] = otherPaneStates
                }
            }
        }
        guard (try? bentoSolver.removePane(resolved.realPaneID, from: &updatedPreset, paneStates: &paneStates)) != nil else {
            return
        }
        if recordUndo {
            pushUndoSnapshot(reason: "removePane", for: targetStage)
        }
        zoomedPaneIDByStageDisplay.removeValue(forKey: resolved.sdKey)
        try? tabbedPresetStore.upsertPreset(updatedPreset, persist: true)
        try? tabbedPresetStore.assignPreset(updatedPreset.id, to: targetStage.id, persist: true)
        syncLastKnownBentoPreset(updatedPreset, primaryStageID: targetStage.id)
        bentoPaneStatesByStageDisplay[resolved.sdKey] = paneStates
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    struct PreparedPresetApplication {
        let stageID: StageID
        let preset: BentoPreset
        let oldStageMode: DefaultWindowMode
        let oldMonitorModesByDisplay: [String: DefaultWindowMode]
        let resolvedModeByDisplay: [String: DefaultWindowMode]
        let targetMonitors: [MonitorSnapshot]
        let seededCandidateSignatureByDisplay: [String: [WindowID]]
    }

    static func resolvePresetApplyMode(
        explicitTargetMode: DefaultWindowMode?,
        presetPreferredMode: DefaultWindowMode?,
        globalTargetMode: PresetApplyTargetMode,
        currentStageMode: DefaultWindowMode
    ) -> DefaultWindowMode {
        if let explicitTargetMode {
            return explicitTargetMode
        }
        if let presetPreferredMode {
            return presetPreferredMode
        }
        return globalTargetMode.resolvedMode(currentStageMode: currentStageMode)
    }

    func requestPresetAssignmentFromSettings(
        presetID: UUID,
        targetMode: DefaultWindowMode? = nil
    ) {
        guard let prepared = preparePresetApplication(
            presetID: presetID,
            onMonitor: nil,
            preferActiveStage: true,
            targetMode: targetMode
        ) else {
            return
        }
        stageModeTransitionTask?.cancel()
        stageModeTransitionTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, !self.isShutDown else { return }
            await self.completePreparedPresetApplication(prepared)
        }
    }

    func handlePresetSelectPreset(
        _ presetID: UUID,
        onMonitor targetMonitor: MonitorSnapshot? = nil,
        targetMode: DefaultWindowMode? = nil
    ) async {
        guard let prepared = preparePresetApplication(
            presetID: presetID,
            onMonitor: targetMonitor,
            preferActiveStage: false,
            targetMode: targetMode
        ) else {
            return
        }
        stageModeTransitionTask?.cancel()
        stageModeTransitionTask = nil
        await completePreparedPresetApplication(prepared)
    }

    private func orderedPresetCandidates(
        for stage: Stage,
        on monitor: MonitorSnapshot,
        allMonitors: [MonitorSnapshot],
        stageMode: DefaultWindowMode,
        trackedByID: [WindowID: TrackedWindow]
    ) -> [(windowID: WindowID, bundleID: String?)] {
        var eligibleSet = Set<WindowID>()
        for wid in stage.windows {
            guard let tracked = trackedByID[wid],
                  resolvedMonitor(for: tracked, in: allMonitors)?.stableKey == monitor.stableKey else {
                continue
            }
            let candidate = layoutCandidateForRetile(for: tracked, in: stage)
            if windowBehaviorRules.evaluate(candidate, stageMode: stageMode, displayStableKey: monitor.stableKey).isTileEligible {
                eligibleSet.insert(wid)
            }
        }
        guard !eligibleSet.isEmpty else { return [] }

        var orderedIDs: [WindowID] = []
        var seen = Set<WindowID>()
        if let focused = stage.focusedWindowByDisplay[monitor.stableKey] ?? stage.focusedWindowID,
           eligibleSet.contains(focused),
           seen.insert(focused).inserted {
            orderedIDs.append(focused)
        }
        for wid in stage.zOrderWindowIDs.reversed() where eligibleSet.contains(wid) && seen.insert(wid).inserted {
            orderedIDs.append(wid)
        }
        for wid in stage.windows where eligibleSet.contains(wid) && seen.insert(wid).inserted {
            orderedIDs.append(wid)
        }
        return orderedIDs.map { wid in
            (windowID: wid, bundleID: trackedByID[wid]?.bundleIdentifier)
        }
    }

    private func resolvePresetTargetMonitors(
        for targetStage: Stage,
        explicitMonitor: MonitorSnapshot?
    ) -> [MonitorSnapshot] {
        if let explicitMonitor {
            return [explicitMonitor]
        }
        let monitors = activeNonMirroredMonitors()
        let activeID = stageManager.activeStageID
        let assigned = monitors.filter { mon in
            let monStageID = stageManager.activeStageID(forDisplayKey: mon.stableKey) ?? activeID
            return monStageID == targetStage.id
        }
        if !assigned.isEmpty {
            return assigned
        }
        if let main = monitors.first(where: \.isMain) ?? monitors.first {
            return [main]
        }
        return monitors
    }

    private func seedTileGridTrees(
        for stage: Stage,
        preset: BentoPreset,
        on monitors: [MonitorSnapshot],
        allMonitors: [MonitorSnapshot],
        keepExtraWindowsFloating: Bool
    ) -> [String: [WindowID]] {
        let trackedByID = Dictionary(
            windowTracker.windows.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let customBounds = (preset.canvasBounds != BentoPreset.fullScreenCanvasBounds)
            ? BentoPreset.clampCanvasBounds(preset.canvasBounds)
            : nil
        var seededByDisplay: [String: [WindowID]] = [:]

        for mon in monitors {
            let sdKey = StageDisplayKey(stageID: stage.id, displayKey: mon.stableKey)
            if let customBounds {
                canvasBoundsOverrideByStageDisplay[sdKey] = customBounds
            } else {
                canvasBoundsOverrideByStageDisplay.removeValue(forKey: sdKey)
            }
            let candidates = orderedPresetCandidates(
                for: stage,
                on: mon,
                allMonitors: allMonitors,
                stageMode: .bentoBox,
                trackedByID: trackedByID
            )
            seededByDisplay[mon.stableKey] = candidates.map(\.windowID)
            let (safeArea, gap) = effectiveLayoutSafeArea(for: mon)
            let result = PresetTileTreeBuilder.buildTileTree(
                preset: preset,
                candidates: candidates,
                stageID: stage.id,
                displayStableKey: mon.stableKey,
                safeArea: safeArea,
                gap: gap,
                keepExtraWindowsFloating: keepExtraWindowsFloating,
                focusedWindowID: stage.focusedWindowByDisplay[mon.stableKey] ?? stage.focusedWindowID,
                autoBSPPlanner: autoBSPPlanner
            )
            if result.tree.root != nil {
                tileTreesByStageDisplay[sdKey] = result.tree
            } else {
                tileTreesByStageDisplay.removeValue(forKey: sdKey)
            }
        }
        return seededByDisplay
    }

    func preparePresetApplication(
        presetID: UUID,
        onMonitor targetMonitor: MonitorSnapshot?,
        preferActiveStage: Bool,
        targetMode: DefaultWindowMode?
    ) -> PreparedPresetApplication? {
        let resolvedStage: Stage? = if preferActiveStage {
            stageManager.activeStage
        } else {
            targetMonitor.flatMap { stageManager.activeStage(forDisplayKey: $0.stableKey) }
                ?? focusedTargetStage()
                ?? stageManager.activeStage
        }
        guard let targetStage = resolvedStage,
              let preset = tabbedPresetStore.preset(id: presetID) else {
            return nil
        }

        pushUndoSnapshot(reason: "selectPreset", for: targetStage)

        let allMonitors = activeNonMirroredMonitors()
        let oldStageMode = targetStage.mode
        let referenceMonitor = targetMonitor
            ?? activeMonitor(for: targetStage.focusedWindowID)
            ?? allMonitors.first(where: { stageManager.activeStageID(forDisplayKey: $0.stableKey) == targetStage.id })
            ?? allMonitors.first(where: \.isMain)
            ?? allMonitors.first
        let referenceEffectiveMode = referenceMonitor.map {
            windowBehaviorRules.resolvedDisplayMode(for: $0.stableKey, stageMode: oldStageMode)
        } ?? oldStageMode

        let targetMonitors = resolvePresetTargetMonitors(for: targetStage, explicitMonitor: targetMonitor)
        let targetDisplayKeys = Set(targetMonitors.map(\.stableKey))
        var oldMonitorModesByDisplay: [String: DefaultWindowMode] = [:]
        for mon in targetMonitors {
            oldMonitorModesByDisplay[mon.stableKey] = windowBehaviorRules.resolvedDisplayMode(
                for: mon.stableKey,
                stageMode: oldStageMode
            )
        }

        let isMixedFollowStage = (preferencesStore.presetApplyTargetMode == .followStage
            && targetMode == nil
            && preset.preferredMode == nil)

        var resolvedModeByDisplay: [String: DefaultWindowMode] = [:]
        let primaryResolvedMode = Self.resolvePresetApplyMode(
            explicitTargetMode: targetMode,
            presetPreferredMode: preset.preferredMode,
            globalTargetMode: preferencesStore.presetApplyTargetMode,
            currentStageMode: referenceEffectiveMode
        )
        if isMixedFollowStage {
            for mon in targetMonitors {
                resolvedModeByDisplay[mon.stableKey] = oldMonitorModesByDisplay[mon.stableKey] ?? oldStageMode
            }
        } else {
            for mon in targetMonitors {
                resolvedModeByDisplay[mon.stableKey] = primaryResolvedMode
            }
        }

        let previousPresetID = lastKnownBentoPresetIDByStage[targetStage.id]
            ?? tabbedPresetStore.assignedPresetID(for: targetStage.id)
        let previousPreset = lastKnownBentoPresetByStage[targetStage.id]
            ?? previousPresetID.flatMap { tabbedPresetStore.preset(id: $0) }

        dismissedEmptyTabStageDisplays = dismissedEmptyTabStageDisplays.filter {
            !($0.stageID == targetStage.id && targetDisplayKeys.contains($0.displayKey))
        }
        for key in Array(zoomedPaneIDByStageDisplay.keys)
        where key.stageID == targetStage.id && targetDisplayKeys.contains(key.displayKey) {
            zoomedPaneIDByStageDisplay.removeValue(forKey: key)
        }
        for key in Array(pendingSplitResizeUndoBySDKey.keys)
        where key.stageID == targetStage.id && targetDisplayKeys.contains(key.displayKey) {
            pendingSplitResizeUndoBySDKey.removeValue(forKey: key)
        }

        try? tabbedPresetStore.assignPreset(presetID, to: targetStage.id, persist: true)
        lastKnownBentoPresetIDByStage[targetStage.id] = presetID
        lastKnownBentoPresetByStage[targetStage.id] = preset

        let fallbackActiveStageID = stageManager.activeStageID
        let targetStageSharedAcrossSiblingMonitors = allMonitors.contains { mon in
            guard let explicitMon = targetMonitor, mon.stableKey != explicitMon.stableKey else {
                return false
            }
            let monStageID = stageManager.activeStageID(forDisplayKey: mon.stableKey) ?? fallbackActiveStageID
            return monStageID == targetStage.id
        }
        if !isMixedFollowStage,
           let explicitMon = targetMonitor,
           allMonitors.count > 1,
           targetStageSharedAcrossSiblingMonitors {
            let oldMonMode = oldMonitorModesByDisplay[explicitMon.stableKey] ?? oldStageMode
            let newMonMode = resolvedModeByDisplay[explicitMon.stableKey] ?? oldMonMode
            if newMonMode != oldMonMode || windowBehaviorRules.allDisplayModeOverrides()[explicitMon.stableKey] != nil {
                windowBehaviorRules.setDisplayModeOverride(newMonMode, forDisplayStableKey: explicitMon.stableKey)
                preferencesStore.displayModeOverrides = windowBehaviorRules.allDisplayModeOverrides()
            }
        } else if !isMixedFollowStage {
            if allMonitors.count <= 1 {
                for mon in targetMonitors where windowBehaviorRules.allDisplayModeOverrides()[mon.stableKey] != nil {
                    windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: mon.stableKey)
                }
                preferencesStore.displayModeOverrides = windowBehaviorRules.allDisplayModeOverrides()
            } else {
                var didAdjustOverrides = false
                for mon in targetMonitors
                where windowBehaviorRules.allDisplayModeOverrides()[mon.stableKey] != nil
                    && windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: primaryResolvedMode) != primaryResolvedMode {
                    windowBehaviorRules.setDisplayModeOverride(nil, forDisplayStableKey: mon.stableKey)
                    didAdjustOverrides = true
                }
                if didAdjustOverrides {
                    preferencesStore.displayModeOverrides = windowBehaviorRules.allDisplayModeOverrides()
                }
            }
            if oldStageMode != primaryResolvedMode {
                suppressStageModeEventRetile = true
                _ = try? stageManager.setStageMode(id: targetStage.id, mode: primaryResolvedMode)
                suppressStageModeEventRetile = false
                lastKnownStageModes[targetStage.id] = primaryResolvedMode
            }
        }

        let trackedByID = Dictionary(
            windowTracker.windows.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seededSignature: [String: [WindowID]] = [:]

        for mon in targetMonitors {
            let sdKey = StageDisplayKey(stageID: targetStage.id, displayKey: mon.stableKey)
            let oldMonMode = oldMonitorModesByDisplay[mon.stableKey] ?? oldStageMode
            let newMonMode = resolvedModeByDisplay[mon.stableKey] ?? oldMonMode

            switch newMonMode {
            case .tabbedLayout:
                canvasBoundsOverrideByStageDisplay.removeValue(forKey: sdKey)
                tileTreesByStageDisplay.removeValue(forKey: sdKey)
                if previousPresetID != presetID, let oldStates = bentoPaneStatesByStageDisplay[sdKey] {
                    bentoPaneStatesByStageDisplay[sdKey] = bentoSolver.migratePaneStates(
                        from: oldStates,
                        oldPreset: previousPreset,
                        to: preset
                    )
                }
                if oldMonMode == .native {
                    captureNativeFramesIfNeeded(for: targetStage, displayKeyFilter: mon.stableKey)
                    if preferencesStore.nativeStackEnabled {
                        convertNativeGroupsToTabStackPanes(for: targetStage, displayKeyFilter: mon.stableKey)
                    }
                } else if oldMonMode == .bentoBox {
                    dissolveNativeGroupsForBentoMode(for: targetStage, displayKeyFilter: mon.stableKey)
                }

            case .bentoBox:
                bentoPaneStatesByStageDisplay.removeValue(forKey: sdKey)
                canvasBoundsOverrideByStageDisplay.removeValue(forKey: sdKey)
                if oldMonMode == .native {
                    captureNativeFramesIfNeeded(for: targetStage, displayKeyFilter: mon.stableKey)
                }
                if oldMonMode != .bentoBox {
                    dissolveNativeGroupsForBentoMode(for: targetStage, displayKeyFilter: mon.stableKey)
                }
                let stageForSeed = stageManager.stage(for: targetStage.id) ?? targetStage
                let seeded = seedTileGridTrees(
                    for: stageForSeed,
                    preset: preset,
                    on: [mon],
                    allMonitors: allMonitors,
                    keepExtraWindowsFloating: preferencesStore.tabStackNewWindowPlacement == .keepFloating
                )
                for (k, v) in seeded {
                    seededSignature[k] = v
                }

            case .native:
                bentoPaneStatesByStageDisplay.removeValue(forKey: sdKey)
                tileTreesByStageDisplay.removeValue(forKey: sdKey)
                canvasBoundsOverrideByStageDisplay.removeValue(forKey: sdKey)
                if oldMonMode != .native {
                    if var saved = savedNativeFramesByStage[targetStage.id] {
                        for wid in Array(saved.keys) {
                            let widMonKey: String? = if let tracked = trackedByID[wid] {
                                resolvedMonitor(for: tracked, in: allMonitors)?.stableKey
                            } else {
                                targetStage.windowRecords[wid]?.displayKey
                            }
                            if widMonKey == nil || widMonKey == mon.stableKey {
                                saved.removeValue(forKey: wid)
                            }
                        }
                        if saved.isEmpty {
                            savedNativeFramesByStage.removeValue(forKey: targetStage.id)
                        } else {
                            savedNativeFramesByStage[targetStage.id] = saved
                        }
                    }
                    if oldMonMode == .bentoBox {
                        dissolveNativeGroupsForBentoMode(for: targetStage, displayKeyFilter: mon.stableKey)
                    }
                }
            }
        }

        if targetStage.id == stageManager.activeStageID {
            let currentStage = stageManager.stage(for: targetStage.id) ?? targetStage
            let activeModes = allMonitors.compactMap { mon -> DefaultWindowMode? in
                let monStage = stageManager.activeStage(forDisplayKey: mon.stableKey) ?? currentStage
                guard monStage.id == targetStage.id else { return nil }
                return windowBehaviorRules.resolvedDisplayMode(for: mon.stableKey, stageMode: monStage.mode)
            }
            if !activeModes.contains(.tabbedLayout) {
                presetPaneTabOverlayController.dismiss()
            }
            if !activeModes.contains(where: { $0 == .bentoBox || ($0 == .native && preferencesStore.tilingAutoBSPEnabled) }) {
                bspResizeOverlayController.dismiss()
                bspResizeGhostOverlayController.dismiss()
            }
        }
        lastRetileStructureSignature = nil

        return PreparedPresetApplication(
            stageID: targetStage.id,
            preset: preset,
            oldStageMode: oldStageMode,
            oldMonitorModesByDisplay: oldMonitorModesByDisplay,
            resolvedModeByDisplay: resolvedModeByDisplay,
            targetMonitors: targetMonitors,
            seededCandidateSignatureByDisplay: seededSignature
        )
    }

    func completePreparedPresetApplication(_ prepared: PreparedPresetApplication) async {
        let exitedTabStack = prepared.targetMonitors.contains { mon in
            let oldMode = prepared.oldMonitorModesByDisplay[mon.stableKey] ?? prepared.oldStageMode
            let newMode = prepared.resolvedModeByDisplay[mon.stableKey] ?? oldMode
            return oldMode == .tabbedLayout && newMode != .tabbedLayout
        }
        if exitedTabStack {
            restoreAllTabStackHiddenWindows()
        }
        let changedAnyMode = prepared.targetMonitors.contains { mon in
            let oldMode = prepared.oldMonitorModesByDisplay[mon.stableKey] ?? prepared.oldStageMode
            let newMode = prepared.resolvedModeByDisplay[mon.stableKey] ?? oldMode
            return oldMode != newMode
        }
        if changedAnyMode {
            await ensureLiveDesktopWindowsTracked()
        }

        let bentoMonitors = prepared.targetMonitors.filter {
            prepared.resolvedModeByDisplay[$0.stableKey] == .bentoBox
        }
        let tabMonitors = prepared.targetMonitors.filter {
            prepared.resolvedModeByDisplay[$0.stableKey] == .tabbedLayout
        }
        let nativeMonitors = prepared.targetMonitors.filter {
            prepared.resolvedModeByDisplay[$0.stableKey] == .native
        }

        if !bentoMonitors.isEmpty, let stage = stageManager.stage(for: prepared.stageID) {
            let allMonitors = activeNonMirroredMonitors()
            let trackedByID = Dictionary(
                windowTracker.windows.map { ($0.windowID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let monitorsToReseed = bentoMonitors.filter { mon in
                let sdKey = StageDisplayKey(stageID: stage.id, displayKey: mon.stableKey)
                let currentEligible = orderedPresetCandidates(
                    for: stage,
                    on: mon,
                    allMonitors: allMonitors,
                    stageMode: .bentoBox,
                    trackedByID: trackedByID
                ).map(\.windowID)
                if tileTreesByStageDisplay[sdKey] == nil && !currentEligible.isEmpty {
                    return true
                }
                return prepared.seededCandidateSignatureByDisplay[mon.stableKey] != currentEligible
            }
            if !monitorsToReseed.isEmpty {
                _ = seedTileGridTrees(
                    for: stage,
                    preset: prepared.preset,
                    on: monitorsToReseed,
                    allMonitors: allMonitors,
                    keepExtraWindowsFloating: preferencesStore.tabStackNewWindowPlacement == .keepFloating
                )
                lastRetileStructureSignature = nil
            }
        }

        if !bentoMonitors.isEmpty || !tabMonitors.isEmpty {
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }

        if !nativeMonitors.isEmpty, let stage = stageManager.stage(for: prepared.stageID) {
            let allMonitors = activeNonMirroredMonitors()
            let trackedByID = Dictionary(
                windowTracker.windows.map { ($0.windowID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var allTargets: [WindowID: CGRect] = [:]
            for mon in nativeMonitors {
                let candidates = orderedPresetCandidates(
                    for: stage,
                    on: mon,
                    allMonitors: allMonitors,
                    stageMode: .native,
                    trackedByID: trackedByID
                )
                let (safeArea, gap) = effectiveLayoutSafeArea(for: mon)
                let plan = PresetTileTreeBuilder.solveNativePlacementFrames(
                    preset: prepared.preset,
                    candidates: candidates,
                    in: safeArea,
                    gap: gap
                )
                for (wid, frame) in plan.framesByWindowID {
                    allTargets[wid] = frame
                    stageManager.updateWindowFrameRecord(
                        wid,
                        inStageID: stage.id,
                        frame: PersistedRect(frame),
                        displayKey: mon.stableKey
                    )
                }
            }
            if !allTargets.isEmpty {
                await applyTargetFrames(allTargets)
            }
            if bentoMonitors.isEmpty && tabMonitors.isEmpty {
                refreshActiveOverlaysFromStoredState()
            }
        }

        menuBarManager.refresh()
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func handlePresetSelectCanvasBounds(paneID: UUID, canvasBounds: PersistedRect) async {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode),
              !config.preset.isLockedStructure else {
            return
        }
        let basePreset = tabbedPresetStore.assignedPreset(for: targetStage.id)
            ?? tabbedPresetStore.allPresets().first
            ?? config.preset
        let clampedBounds = BentoPreset.clampCanvasBounds(canvasBounds)
        pushUndoSnapshot(reason: "regionPlacement", for: targetStage)
        var updatedPreset = isolatedEditablePreset(from: basePreset, forStageID: targetStage.id)
        updatedPreset.canvasBounds = clampedBounds
        dismissedEmptyTabStageDisplays = dismissedEmptyTabStageDisplays.filter { $0.stageID != targetStage.id }
        for key in Array(canvasBoundsOverrideByStageDisplay.keys) where key.stageID == targetStage.id {
            canvasBoundsOverrideByStageDisplay.removeValue(forKey: key)
        }
        try? tabbedPresetStore.upsertPreset(updatedPreset, persist: true)
        if updatedPreset.id != basePreset.id {
            try? tabbedPresetStore.assignPreset(updatedPreset.id, to: targetStage.id, persist: true)
        }
        syncLastKnownBentoPreset(updatedPreset, primaryStageID: targetStage.id)
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func handlePresetToggleZoomPane(paneID: UUID) async {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        if zoomedPaneIDByStageDisplay[resolved.sdKey] == resolved.realPaneID {
            zoomedPaneIDByStageDisplay.removeValue(forKey: resolved.sdKey)
        } else {
            zoomedPaneIDByStageDisplay[resolved.sdKey] = resolved.realPaneID
        }
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
    }

    /// Snaps the tabbed workspace / active pane to a virtual-app snap zone triggered from the pane hover menu.
    func handlePresetSnapZone(paneID: UUID, zone: SnapZone) async {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        let activeWID = bentoPaneStatesByStageDisplay[resolved.sdKey]?[resolved.realPaneID]?.activeWindowID
        _ = await handleVirtualAppSnapZone(zone, targetWindowID: activeWID, monitor: resolved.monitor)
    }

    func handlePresetContainerDragChanged(
        paneID: UUID,
        translation: CGSize,
        globalAppKitPoint: CGPoint? = nil,
        optionPressed: Bool = false
    ) {
        guard !desktopExposureMonitor.isExposureActive,
              let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode) else {
            return
        }
        // In multi-pane Stages, dragging a single pane's tab bar moves ONLY that pane's tab group
        // (swap/merge/re-split/cross-stage) and never shifts or shrinks sibling panes on screen.
        if config.preset.rootNode.paneCount > 1 {
            guard let globalAppKitPoint,
                  let paneState = bentoPaneStatesByStageDisplay[resolved.sdKey]?[resolved.realPaneID],
                  !paneState.windowIDs.isEmpty,
                  let leadID = paneState.activeWindowID ?? paneState.windowIDs.first else {
                return
            }
            presetPaneTabOverlayController.showTabDragGhost(
                windowIDs: paneState.windowIDs,
                leadWindowID: leadID,
                inPane: paneID,
                atAppKitPoint: globalAppKitPoint
            )
            handleTabDualDragChanged(
                sourcePaneID: paneID,
                windowIDs: paneState.windowIDs,
                leadWindowID: leadID,
                globalAppKitPoint: globalAppKitPoint,
                optionPressed: optionPressed,
                ignoreSelfPaneDrop: true
            )
            return
        }
        let (safeArea, gap) = effectiveLayoutSafeArea(for: resolved.monitor)
        guard safeArea.width > 1, safeArea.height > 1 else { return }

        var state: ActivePresetContainerDragState
        if let existing = activePresetContainerDrag, existing.sdKey == resolved.sdKey {
            state = existing
        } else {
            let initial = canvasBoundsOverrideByStageDisplay[resolved.sdKey] ?? config.preset.canvasBounds
            state = ActivePresetContainerDragState(
                sdKey: resolved.sdKey,
                initialBounds: initial,
                baseBounds: initial,
                didAutoUnmaximize: false,
                safeArea: safeArea,
                monitor: resolved.monitor,
                stage: targetStage
            )
        }

        if state.initialBounds.width >= 0.98 && state.initialBounds.height >= 0.98 && !state.didAutoUnmaximize {
            guard hypot(translation.width, translation.height) >= 16 else {
                activePresetContainerDrag = state
                return
            }
            let unmaxWidth = 0.78
            let unmaxHeight = 0.82
            let cursorRelX: CGFloat = NSApp != nil
                ? (NSEvent.mouseLocation.x - safeArea.minX) / safeArea.width
                : 0.5
            let clampedRelX = min(max(0.0, Double(cursorRelX)), 1.0)
            let xFrac = min(max(0.0, clampedRelX - unmaxWidth * 0.5), 1.0 - unmaxWidth)
            state.baseBounds = PersistedRect(x: xFrac, y: 0.0, width: unmaxWidth, height: unmaxHeight)
            state.didAutoUnmaximize = true
        }
        activePresetContainerDrag = state

        let dx = Double(translation.width / safeArea.width)
        let dy = Double(translation.height / safeArea.height)
        let maxX = max(0.0, 1.0 - state.baseBounds.width)
        let maxY = max(0.0, 1.0 - state.baseBounds.height)
        let nextBounds = BentoPreset.clampCanvasBounds(
            PersistedRect(
                x: min(max(0.0, state.baseBounds.x + dx), maxX),
                y: min(max(0.0, state.baseBounds.y + dy), maxY),
                width: state.baseBounds.width,
                height: state.baseBounds.height
            )
        )
        zoomedPaneIDByStageDisplay.removeValue(forKey: resolved.sdKey)
        canvasBoundsOverrideByStageDisplay[resolved.sdKey] = nextBounds
        refreshActiveOverlaysFromStoredState()

        var solvedPreset = config.preset
        solvedPreset.canvasBounds = nextBounds
        let paneStates = bentoPaneStatesByStageDisplay[resolved.sdKey] ?? bentoSolver.initialPaneStates(for: solvedPreset)
        let solved = bentoSolver.solve(
            preset: solvedPreset,
            in: safeArea,
            gap: gap,
            paneStates: paneStates,
            tabBarConfig: currentTabBarLayoutConfig(
                for: solvedPreset,
                reserveOverride: config.reserveTabBarSpace,
                heightOverride: config.tabBarHeight
            )
        )
        let activeWindowIDs = Set(solved.panes.compactMap(\.activeWindowID))
        for mutation in solved.windowMutations where activeWindowIDs.contains(mutation.windowID) {
            pendingContainerDragFrames[mutation.windowID] = mutation.frame
        }
        guard liveContainerDragFrameTask == nil, !pendingContainerDragFrames.isEmpty else { return }
        liveContainerDragFrameTask = Task { @MainActor [weak self] in
            defer { self?.liveContainerDragFrameTask = nil }
            while let self, !Task.isCancelled, !self.pendingContainerDragFrames.isEmpty {
                let batch = self.pendingContainerDragFrames
                self.pendingContainerDragFrames.removeAll()
                for (wid, frame) in batch {
                    guard !Task.isCancelled else { break }
                    self.windowTracker.recordAppliedFrame(frame, for: wid, emitSnapshotEvent: false)
                    _ = try? await self.windowAccessibility.applyFrame(frame, to: wid, animated: false)
                }
            }
        }
    }

    func handlePresetContainerDragEnded(
        paneID: UUID,
        translation: CGSize,
        globalAppKitPoint: CGPoint? = nil,
        optionPressed: Bool = false
    ) async {
        let latched = activePresetContainerDrag
        activePresetContainerDrag = nil
        liveContainerDragFrameTask?.cancel()
        liveContainerDragFrameTask = nil
        pendingContainerDragFrames.removeAll()
        presetPaneTabOverlayController.dismissTabDragGhost()

        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)
            presetPaneTabOverlayController.clearAllDropHighlights()
            tabStackDropOverlayController.dismiss()
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode) else {
            return
        }
        if config.preset.rootNode.paneCount > 1 {
            guard let globalAppKitPoint,
                  let paneState = bentoPaneStatesByStageDisplay[resolved.sdKey]?[resolved.realPaneID],
                  !paneState.windowIDs.isEmpty,
                  let leadID = paneState.activeWindowID ?? paneState.windowIDs.first else {
                stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)
                presetPaneTabOverlayController.clearAllDropHighlights()
                tabStackDropOverlayController.dismiss()
                return
            }
            await handleTabDualDragEnded(
                sourcePaneID: paneID,
                windowIDs: paneState.windowIDs,
                leadWindowID: leadID,
                sourceIndex: 0,
                translation: translation,
                globalAppKitPoint: globalAppKitPoint,
                optionPressed: optionPressed,
                isWholePaneDrag: true
            )
            return
        }
        let (safeArea, _) = effectiveLayoutSafeArea(for: resolved.monitor)
        guard safeArea.width > 1, safeArea.height > 1 else { return }

        let initialBounds = latched?.initialBounds ?? (canvasBoundsOverrideByStageDisplay[resolved.sdKey] ?? config.preset.canvasBounds)
        let baseBounds: PersistedRect
        if let latched, latched.sdKey == resolved.sdKey {
            baseBounds = latched.baseBounds
        } else if initialBounds.width >= 0.98 && initialBounds.height >= 0.98 && hypot(translation.width, translation.height) >= 16 {
            baseBounds = PersistedRect(x: 0.11, y: 0.0, width: 0.78, height: 0.82)
        } else {
            baseBounds = initialBounds
        }

        let dx = Double(translation.width / safeArea.width)
        let dy = Double(translation.height / safeArea.height)
        if latched == nil && abs(dx) <= 0.001 && abs(dy) <= 0.001 && baseBounds == initialBounds {
            return
        }

        let maxX = max(0.0, 1.0 - baseBounds.width)
        let maxY = max(0.0, 1.0 - baseBounds.height)
        var nextBounds = BentoPreset.clampCanvasBounds(
            PersistedRect(
                x: min(max(0.0, baseBounds.x + dx), maxX),
                y: min(max(0.0, baseBounds.y + dy), maxY),
                width: baseBounds.width,
                height: baseBounds.height
            )
        )
        if nextBounds.y <= 0.008 && translation.height <= -28 && baseBounds.width < 0.98 {
            nextBounds = PersistedRect(x: 0, y: 0, width: 1, height: 1)
        }
        if nextBounds != initialBounds {
            canvasBoundsOverrideByStageDisplay[resolved.sdKey] = initialBounds
            pushUndoSnapshot(reason: "containerDrag", for: targetStage)
        }
        zoomedPaneIDByStageDisplay.removeValue(forKey: resolved.sdKey)
        canvasBoundsOverrideByStageDisplay[resolved.sdKey] = nextBounds
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func handlePresetContainerDoubleClick(paneID: UUID) async {
        guard let active = stageManager.activeStage,
              let resolved = resolveOverlayPaneContext(overlayPaneID: paneID, active: active) else {
            return
        }
        let targetStage = resolved.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolved.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolved.monitor.stableKey, effectiveMode: effectiveMode) else {
            return
        }
        let currentBounds = canvasBoundsOverrideByStageDisplay[resolved.sdKey] ?? config.preset.canvasBounds
        let isCurrentlyFull = currentBounds.width >= 0.98 && currentBounds.height >= 0.98
        let nextBounds = isCurrentlyFull
            ? PersistedRect(x: 0.11, y: 0.08, width: 0.78, height: 0.84)
            : PersistedRect(x: 0, y: 0, width: 1, height: 1)
        if nextBounds != currentBounds {
            pushUndoSnapshot(reason: "containerDoubleClick", for: targetStage)
        }
        zoomedPaneIDByStageDisplay.removeValue(forKey: resolved.sdKey)
        canvasBoundsOverrideByStageDisplay[resolved.sdKey] = nextBounds
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    func activateTabbedPaneForWindowIfNeeded(
        windowID: WindowID,
        stageID: StageID?,
        isExplicitSelection: Bool = false
    ) {
        guard !isAnyDisplayOrFocusedWindowInNativeFullscreen(),
              !nativeFullscreenQuarantine.isQuarantined(windowID),
              !(windowTracker.window(for: windowID)?.isFullscreen ?? false),
              !nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: windowID) else {
            return
        }
        let resolvedStageID = stageID
            ?? stageManager.stageContaining(windowID: windowID)?.id
            ?? stageManager.activeStageID
        guard let targetStageID = resolvedStageID else { return }

        var didChangePane = false
        var matchedTabbedWindow = false
        var trippedOscillationBreaker = false
        for (sdKey, var paneMap) in bentoPaneStatesByStageDisplay where sdKey.stageID == targetStageID {
            for (paneID, var paneState) in paneMap {
                guard let tabIndex = paneState.windowIDs.firstIndex(of: windowID) else { continue }
                matchedTabbedWindow = true
                if paneState.activeTabIndex != tabIndex {
                    if isExplicitSelection {
                        resetImplicitTabActivationOscillation(forPaneIDs: [paneID])
                    } else if shouldTripImplicitTabActivationCircuitBreaker(forPaneID: paneID) {
                        trippedOscillationBreaker = true
                        continue
                    }
                    paneState.recordMRUFocus(windowID)
                    paneState.activeTabIndex = tabIndex
                    paneState.syncLauncherState()
                    paneMap[paneID] = paneState
                    bentoPaneStatesByStageDisplay[sdKey] = paneMap
                    didChangePane = true
                } else {
                    let previousMRU = paneState.mruWindowIDs
                    paneState.recordMRUFocus(windowID)
                    if paneState.mruWindowIDs != previousMRU {
                        paneMap[paneID] = paneState
                        bentoPaneStatesByStageDisplay[sdKey] = paneMap
                    }
                }
            }
        }
        if trippedOscillationBreaker && !didChangePane {
            cancelPendingPostAnimationRaise()
            lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime
            let visibility = collectActiveMonitorTabStackVisibilitySets()
            syncTabStackInactiveVisibility(activeWindows: visibility.active, inactiveWindows: visibility.inactive)
            refreshActiveOverlaysFromStoredState()
            return
        }
        if didChangePane {
            cancelPendingPostAnimationRaise()
            lastFinderActiveUptime = 0
            lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime
            tabStackSelectionInFlightCount += 1
            var transferredInFlightToTask = false
            defer {
                if !transferredInFlightToTask {
                    tabStackSelectionInFlightCount = max(0, tabStackSelectionInFlightCount - 1)
                }
            }
            let activationGeneration = beginTabStackActivation()
            guard !isShutDown, !desktopExposureMonitor.isExposureActive else {
                // Review P1-2: never consume the parked/hidden ledger (deferred unhide) when the swap cannot
                // run; let the visibility sync restore the newly active tab from intact tracking state.
                let visibility = collectActiveMonitorTabStackVisibilitySets()
                syncTabStackInactiveVisibility(activeWindows: visibility.active, inactiveWindows: visibility.inactive)
                refreshActiveOverlaysFromStoredState()
                scheduleWorkspaceLayoutSave(reason: .manual)
                return
            }
            let prep = prepareTabStackWindowForActivation(
                windowID,
                activateApplication: false,
                deferAppUnhide: true
            )
            if prep.wasTrackedParked || prep.didUnhideApplication {
                // Bugs 1 & 2: identical show-before-hide swap as explicit selection (zero divergence).
                refreshActiveOverlaysFromStoredState()
                transferredInFlightToTask = true
                Task { @MainActor [weak self] in
                    defer {
                        if let self {
                            self.tabStackSelectionInFlightCount = max(0, self.tabStackSelectionInFlightCount - 1)
                        }
                    }
                    guard let self else { return }
                    await self.performTabStackActivationSwap(
                        activeWindowID: windowID,
                        prep: prep,
                        generation: activationGeneration
                    )
                }
                scheduleWorkspaceLayoutSave(reason: .manual)
                return
            }
            activateTabStackApplication(pid: prep.ownerPID)
            let visibility = collectActiveMonitorTabStackVisibilitySets()
            let visibilitySync = syncTabStackInactiveVisibility(
                activeWindows: visibility.active,
                inactiveWindows: visibility.inactive
            )
            refreshActiveOverlaysFromStoredState()
            if !isShutDown, !desktopExposureMonitor.isExposureActive {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if prep.wasTrackedMinimized, let ownerPID = prep.ownerPID, ownerPID > 0 {
                        await self.completeTabStackUnminimize(windowID, pid: ownerPID, expectedEpoch: prep.epoch)
                    }
                    if let visibilityTask = visibilitySync.task {
                        await visibilityTask.value
                    }
                    guard !self.isShutDown, !self.desktopExposureMonitor.isExposureActive else {
                        return
                    }
                    let currentVisibility = self.collectActiveMonitorTabStackVisibilitySets()
                    guard currentVisibility.active.contains(windowID) else {
                        return
                    }
                    if prep.didUnhideApplication {
                        await self.stageManager.ensureWindowVisible(windowID, wasRecentlyUnhidden: true)
                    }
                    self.syncManagedPaneTargetsAfterTabStackSelection(activeWindowID: windowID)
                    await self.enforceActiveTabContentFrameIfNeeded(for: windowID)
                    let activePID = self.resolvePIDForTabWindow(windowID)
                    let samePIDMinimized = activePID.flatMap { visibilitySync.minimizedByPID[$0] } ?? []
                    let shouldReassertFocus = !samePIDMinimized.isEmpty
                        || prep.wasTrackedMinimized
                        || prep.didUnhideApplication
                    if shouldReassertFocus {
                        if self.runtimeConfiguration.orderPanelsOnScreen,
                           let activePID,
                           activePID > 0 {
                            await self.windowAccessibility.setApplicationFrontmost(pid: activePID)
                        }
                        try? await self.windowAccessibility.raiseWindow(windowID)
                        try? await self.windowAccessibility.focusWindow(windowID)
                        self.presetPaneTabOverlayController.syncPanelZOrder(forWindowID: windowID)
                        if let activePID, !samePIDMinimized.isEmpty {
                            self.schedulePostSamePIDMinimizeFocusSettle(
                                activeWindowID: windowID,
                                pid: activePID,
                                minimizedWindowIDs: samePIDMinimized
                            )
                        }
                    }
                }
            }
        }
        if matchedTabbedWindow {
            presetPaneTabOverlayController.syncPanelZOrder(forWindowID: windowID)
        }
        if matchedTabbedWindow || nativeTabGroupController.group(containing: windowID) != nil {
            acknowledgeNotificationBadgeIfViewed(forWindowID: windowID, ignoreOverlayGuard: false)
        }
    }

    // MARK: - Dual-Target Drop & Safe Quit/Relaunch Helpers (#2, #6, #14)

    static func matchesNativeStackModifier(
        _ key: NativeStackModifierKey,
        modifiers: ShortcutModifiers
    ) -> Bool {
        switch key {
        case .option: return modifiers.contains(.option)
        case .command: return modifiers.contains(.command)
        case .control: return modifiers.contains(.control)
        case .shift: return modifiers.contains(.shift)
        case .none: return true
        }
    }

    private static func overlayHighlight(from kind: TabStackDropHighlightKind) -> PresetPaneDropHighlight {
        switch kind {
        case .joinAsTab: return .mergeTab
        case .swap: return .optionSwap
        case .split: return .splitPane
        case .splitRejectedLocked: return .splitRejectedLocked
        }
    }

    func resolveTabStackDrop(
        atCGPoint cgPoint: CGPoint,
        targetOverlayPaneID: UUID,
        sourceOverlayPaneID: UUID?,
        optionPressed: Bool,
        active: Stage,
        requireIntentionalDockZone: Bool = false,
        draggedWindowCount: Int = 1
    ) -> (resolution: TabStackDropResolution, pane: BentoSolvedPane)? {
        guard let resolvedTarget = resolveOverlayPaneContext(overlayPaneID: targetOverlayPaneID, active: active) else {
            return nil
        }
        let targetStage = resolvedTarget.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolvedTarget.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolvedTarget.monitor.stableKey, effectiveMode: effectiveMode) else {
            return nil
        }
        let paneStates = bentoPaneStatesByStageDisplay[resolvedTarget.sdKey] ?? bentoSolver.initialPaneStates(for: config.preset)
        let (safeArea, gap) = effectiveLayoutSafeArea(for: resolvedTarget.monitor)
        let solved = bentoSolver.solve(
            preset: config.preset,
            in: safeArea,
            gap: gap,
            paneStates: paneStates,
            tabBarConfig: currentTabBarLayoutConfig(
                for: config.preset,
                reserveOverride: config.reserveTabBarSpace,
                heightOverride: config.tabBarHeight
            )
        )
        guard let solvedPane = solved.panes.first(where: { $0.id == resolvedTarget.realPaneID }) else {
            return nil
        }
        let resolvedSource = sourceOverlayPaneID.flatMap { resolveOverlayPaneContext(overlayPaneID: $0, active: active) }
        let sameDisplaySource = (resolvedSource?.sdKey == resolvedTarget.sdKey) ? resolvedSource : nil
        let rawSourceWindowCount = sameDisplaySource.flatMap {
            bentoPaneStatesByStageDisplay[$0.sdKey]?[$0.realPaneID]?.windowIDs.count
        } ?? 0
        let sourceWindowCount = rawSourceWindowCount > 0
            ? max(1, rawSourceWindowCount - max(0, draggedWindowCount - 1))
            : 0
        var effectivePane = solvedPane
        if preferencesStore.bentoAutoHideTabBar {
            let placement = presetPaneTabOverlayController.activeModels[targetOverlayPaneID]?.placement
                ?? currentTabBarLayoutConfig(
                    for: config.preset,
                    reserveOverride: config.reserveTabBarSpace,
                    heightOverride: config.tabBarHeight
                ).placement
            let paneWindowCount = paneStates[resolvedTarget.realPaneID]?.windowIDs.count ?? 0
            let isSuppressedBySingleWindow = preferencesStore.bentoHideSingleWindowTabBar
                && paneWindowCount == 1
                && presetPaneTabOverlayController.activePanels[targetOverlayPaneID] == nil
            let isAlreadyRevealed = presetPaneTabOverlayController.revealedAutoHidePaneID == targetOverlayPaneID
                || presetPaneTabOverlayController.pinnedOpenAutoHidePaneIDs.contains(targetOverlayPaneID)
                || presetPaneTabOverlayController.activePanels[targetOverlayPaneID] != nil
            let handleCG = PresetPaneTabOverlayController.autoHideHandleCGFrame(
                for: solvedPane,
                placement: placement
            )
            let handleHitRect = PresetPaneTabOverlayController.autoHideHandleHitRect(
                for: handleCG,
                placement: placement
            )
            let stripCG = PresetPaneTabOverlayController.resolveStripFrame(
                for: solvedPane,
                placement: placement,
                displayMode: presetPaneTabOverlayController.tabBarDisplayMode,
                visualStyle: presetPaneTabOverlayController.visualStyle
            )
            if isAlreadyRevealed && !stripCG.isEmpty && stripCG.contains(cgPoint) {
                effectivePane = BentoSolvedPane(
                    id: solvedPane.id,
                    frame: solvedPane.frame,
                    tabBarFrame: stripCG,
                    contentFrame: solvedPane.contentFrame,
                    runtime: solvedPane.runtime,
                    activeWindowID: solvedPane.activeWindowID,
                    inactiveWindowIDs: solvedPane.inactiveWindowIDs
                )
            } else if !isSuppressedBySingleWindow && !handleCG.isEmpty && handleHitRect.contains(cgPoint) {
                effectivePane = BentoSolvedPane(
                    id: solvedPane.id,
                    frame: solvedPane.frame,
                    tabBarFrame: handleHitRect,
                    contentFrame: solvedPane.contentFrame,
                    runtime: solvedPane.runtime,
                    activeWindowID: solvedPane.activeWindowID,
                    inactiveWindowIDs: solvedPane.inactiveWindowIDs
                )
            }
        }
        let sourcePaneEmptyAcrossOtherDisplays: Bool
        if let sameDisplaySource {
            sourcePaneEmptyAcrossOtherDisplays = isPaneEmptyAcrossAllDisplays(
                paneID: sameDisplaySource.realPaneID,
                in: sameDisplaySource.stage.id,
                excludingSDKey: sameDisplaySource.sdKey
            )
        } else {
            sourcePaneEmptyAcrossOtherDisplays = false
        }
        if requireIntentionalDockZone {
            let placement = presetPaneTabOverlayController.activeModels[targetOverlayPaneID]?.placement
                ?? currentTabBarLayoutConfig(
                    for: config.preset,
                    reserveOverride: config.reserveTabBarSpace,
                    heightOverride: config.tabBarHeight
                ).placement
            let baseStrip: CGRect
            if !effectivePane.tabBarFrame.isEmpty {
                baseStrip = effectivePane.tabBarFrame
            } else {
                baseStrip = PresetPaneTabOverlayController.resolveStripFrame(
                    for: solvedPane,
                    placement: placement,
                    displayMode: presetPaneTabOverlayController.tabBarDisplayMode,
                    visualStyle: presetPaneTabOverlayController.visualStyle
                )
            }
            let dockTabBarRect: CGRect
            switch placement {
            case .top:
                let h = min(solvedPane.frame.height, max(110.0, (baseStrip.maxY - solvedPane.frame.minY) + 48.0))
                dockTabBarRect = CGRect(x: solvedPane.frame.minX, y: solvedPane.frame.minY, width: solvedPane.frame.width, height: h)
            case .bottom:
                let h = min(solvedPane.frame.height, max(110.0, (solvedPane.frame.maxY - baseStrip.minY) + 48.0))
                dockTabBarRect = CGRect(x: solvedPane.frame.minX, y: solvedPane.frame.maxY - h, width: solvedPane.frame.width, height: h)
            case .left:
                let w = min(solvedPane.frame.width, max(120.0, (baseStrip.maxX - solvedPane.frame.minX) + 48.0))
                dockTabBarRect = CGRect(x: solvedPane.frame.minX, y: solvedPane.frame.minY, width: w, height: solvedPane.frame.height)
            case .right:
                let w = min(solvedPane.frame.width, max(120.0, (solvedPane.frame.maxX - baseStrip.minX) + 48.0))
                dockTabBarRect = CGRect(x: solvedPane.frame.maxX - w, y: solvedPane.frame.minY, width: w, height: solvedPane.frame.height)
            }
            guard let resolution = TabStackDropZoneResolver.resolveFloatingDockZone(
                point: cgPoint,
                in: effectivePane,
                tabBarDockRect: dockTabBarRect,
                isLockedStructure: config.preset.isLockedStructure,
                splitDropZoneFraction: preferencesStore.bentoSplitDropZoneFraction,
                optionPressed: optionPressed
            ) else {
                return nil
            }
            return (resolution, effectivePane)
        }
        let resolution = TabStackDropZoneResolver.resolve(
            point: cgPoint,
            in: effectivePane,
            isLockedStructure: config.preset.isLockedStructure,
            sourcePaneID: sameDisplaySource?.realPaneID,
            sourcePaneWindowCount: sourceWindowCount,
            keepEmptyPaneOnLastClose: preferencesStore.bentoKeepEmptyPaneOnLastClose || !sourcePaneEmptyAcrossOtherDisplays,
            splitDropZoneFraction: preferencesStore.bentoSplitDropZoneFraction,
            swapDropZoneEnabled: preferencesStore.bentoSwapDropZoneEnabled,
            optionPressed: optionPressed
        )
        return (resolution, effectivePane)
    }

    func handleTabDualDragChanged(
        sourcePaneID: UUID,
        windowID: WindowID,
        globalAppKitPoint: CGPoint,
        optionPressed: Bool
    ) {
        handleTabDualDragChanged(
            sourcePaneID: sourcePaneID,
            windowIDs: [windowID],
            leadWindowID: windowID,
            globalAppKitPoint: globalAppKitPoint,
            optionPressed: optionPressed,
            ignoreSelfPaneDrop: false
        )
    }

    func handleTabDualDragChanged(
        sourcePaneID: UUID,
        windowIDs: [WindowID],
        leadWindowID _: WindowID,
        globalAppKitPoint: CGPoint,
        optionPressed: Bool,
        ignoreSelfPaneDrop: Bool = false
    ) {
        guard let active = stageManager.activeStage else { return }
        // Hot-edge reveal & drop target highlighting for StagesBar so unfocused or multi-selected
        // tabs (and entire pane tab boxes) can be dragged directly to another Stage.
        stagesBarController.handleCursorMoved(toAppKitPoint: globalAppKitPoint)
        if stagesBarController.visibilityState.isVisible,
           let panelFrame = stagesBarController.activePanel?.frame,
           panelFrame.contains(globalAppKitPoint) {
            let hoveredStageID = Self.stagesBarCardID(
                atAppKitPoint: globalAppKitPoint,
                panelFrame: panelFrame,
                cards: stagesBarController.cards,
                edge: stagesBarController.configuration.edge
            )
            stagesBarController.setExternalDropTarget(stageID: hoveredStageID, optionShare: optionPressed)
            presetPaneTabOverlayController.clearAllDropHighlights()
            tabStackDropOverlayController.dismiss()
            return
        }
        stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)

        let monitors = activeNonMirroredMonitors()
        let cgPt = presetPaneTabOverlayController.cgPoint(fromAppKitPoint: globalAppKitPoint)
        guard let targetOverlayPaneID = presetPaneTabOverlayController.paneID(containingCGPoint: cgPt) else {
            presetPaneTabOverlayController.clearAllDropHighlights()
            tabStackDropOverlayController.dismiss()
            return
        }
        if targetOverlayPaneID == sourcePaneID {
            let resolvedSource = resolveOverlayPaneContext(overlayPaneID: sourcePaneID, active: active)
            let sourceConfig = resolvedSource.flatMap { src in
                let effMode = windowBehaviorRules.resolvedDisplayMode(for: src.monitor.stableKey, stageMode: src.stage.mode)
                return resolvedPresetAndTabConfig(for: src.stage, displayKey: src.monitor.stableKey, effectiveMode: effMode)
            }
            let sourceWindowCount = resolvedSource.flatMap {
                bentoPaneStatesByStageDisplay[$0.sdKey]?[$0.realPaneID]?.windowIDs.count
            } ?? 0
            // Never flash a self-pane drop or "Structure Locked" frosted wall when dragging out of a
            // locked preset or when no sibling tabs remain in the source pane to split against.
            if ignoreSelfPaneDrop
                || sourceConfig?.preset.isLockedStructure == true
                || sourceWindowCount <= max(1, windowIDs.count) {
                presetPaneTabOverlayController.clearAllDropHighlights()
                tabStackDropOverlayController.dismiss()
                return
            }
        }
        guard let resolved = resolveTabStackDrop(
                  atCGPoint: cgPt,
                  targetOverlayPaneID: targetOverlayPaneID,
                  sourceOverlayPaneID: sourcePaneID,
                  optionPressed: optionPressed,
                  active: active,
                  draggedWindowCount: max(1, windowIDs.count)
              ) else {
            presetPaneTabOverlayController.clearAllDropHighlights()
            tabStackDropOverlayController.dismiss()
            return
        }
        if targetOverlayPaneID != sourcePaneID {
            presetPaneTabOverlayController.clearDropHighlights(except: targetOverlayPaneID)
            presetPaneTabOverlayController.setDropHighlight(
                Self.overlayHighlight(from: resolved.resolution.highlight),
                forPane: targetOverlayPaneID
            )
        } else {
            presetPaneTabOverlayController.clearAllDropHighlights()
        }
        tabStackDropOverlayController.showDropPreview(
            for: resolved.resolution,
            pane: resolved.pane,
            primaryDisplayHeight: LayoutGeometry.primaryDisplayHeight(from: monitors),
            language: preferencesStore.languageOverride
        )
    }

    func handleTabDualDragEnded(
        sourcePaneID: UUID,
        windowID: WindowID,
        sourceIndex: Int,
        translation: CGSize,
        globalAppKitPoint: CGPoint,
        optionPressed: Bool
    ) async {
        await handleTabDualDragEnded(
            sourcePaneID: sourcePaneID,
            windowIDs: [windowID],
            leadWindowID: windowID,
            sourceIndex: sourceIndex,
            translation: translation,
            globalAppKitPoint: globalAppKitPoint,
            optionPressed: optionPressed,
            isWholePaneDrag: false
        )
    }

    func handleTabDualDragEnded(
        sourcePaneID: UUID,
        windowIDs: [WindowID],
        leadWindowID: WindowID,
        sourceIndex _: Int,
        translation _: CGSize,
        globalAppKitPoint: CGPoint,
        optionPressed: Bool,
        isWholePaneDrag: Bool = false
    ) async {
        var uniqueIDs: [WindowID] = []
        var seen = Set<WindowID>()
        for wid in windowIDs where seen.insert(wid).inserted {
            uniqueIDs.append(wid)
        }
        if uniqueIDs.isEmpty {
            uniqueIDs = [leadWindowID]
            seen.insert(leadWindowID)
        }
        let effectiveLead = seen.contains(leadWindowID) ? leadWindowID : uniqueIDs[0]

        // Cross-stage drop onto StagesBar card (move or Option-share entire batch without waking inactive tabs).
        if stagesBarController.visibilityState.isVisible,
           let panelFrame = stagesBarController.activePanel?.frame,
           panelFrame.contains(globalAppKitPoint) {
            let hoveredStageID = Self.stagesBarCardID(
                atAppKitPoint: globalAppKitPoint,
                panelFrame: panelFrame,
                cards: stagesBarController.cards,
                edge: stagesBarController.configuration.edge
            )
            stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)
            presetPaneTabOverlayController.clearAllDropHighlights()
            tabStackDropOverlayController.dismiss()
            if let targetStageID = hoveredStageID {
                await handleTabDragDropOntoStage(
                    windowIDs: uniqueIDs,
                    leadWindowID: effectiveLead,
                    sourcePaneID: sourcePaneID,
                    targetStageID: targetStageID,
                    optionShare: optionPressed
                )
            }
            return
        }
        stagesBarController.setExternalDropTarget(stageID: nil, optionShare: false)

        let cgPt = presetPaneTabOverlayController.cgPoint(fromAppKitPoint: globalAppKitPoint)
        defer {
            presetPaneTabOverlayController.dismissTabDragGhost()
            presetPaneTabOverlayController.clearAllDropHighlights()
            tabStackDropOverlayController.dismiss()
        }
        guard let active = stageManager.activeStage,
              let targetOverlayPaneID = presetPaneTabOverlayController.paneID(containingCGPoint: cgPt) else {
            presetPaneTabOverlayController.clearAllDropHighlights()
            tabStackDropOverlayController.dismiss()
            await handlePresetTearOffTabs(paneID: sourcePaneID, windowIDs: uniqueIDs)
            return
        }
        let resolvedSource = resolveOverlayPaneContext(overlayPaneID: sourcePaneID, active: active)
        let sourcePaneAllCount = resolvedSource.flatMap {
            bentoPaneStatesByStageDisplay[$0.sdKey]?[$0.realPaneID]?.windowIDs.count
        } ?? 0
        let sourcePresetLocked: Bool = resolvedSource.flatMap { src -> Bool? in
            let effMode = windowBehaviorRules.resolvedDisplayMode(for: src.monitor.stableKey, stageMode: src.stage.mode)
            return resolvedPresetAndTabConfig(for: src.stage, displayKey: src.monitor.stableKey, effectiveMode: effMode)?.preset.isLockedStructure
        } ?? false
        if targetOverlayPaneID == sourcePaneID
            && (isWholePaneDrag || sourcePresetLocked || sourcePaneAllCount <= uniqueIDs.count) {
            return
        }
        let isDraggingAllSourceTabs = isWholePaneDrag || (sourcePaneAllCount > 0 && uniqueIDs.count >= sourcePaneAllCount)
        let resolved = resolveTabStackDrop(
            atCGPoint: cgPt,
            targetOverlayPaneID: targetOverlayPaneID,
            sourceOverlayPaneID: sourcePaneID,
            optionPressed: optionPressed,
            active: active,
            draggedWindowCount: uniqueIDs.count
        )
        presetPaneTabOverlayController.clearAllDropHighlights()
        tabStackDropOverlayController.dismiss()
        guard let resolved else {
            return
        }
        await executeTabStackDropResolution(
            resolved.resolution,
            draggedWindowIDs: uniqueIDs,
            leadWindowID: effectiveLead,
            sourceOverlayPaneID: sourcePaneID,
            targetOverlayPaneID: targetOverlayPaneID,
            swapAllTabs: isDraggingAllSourceTabs
        )
    }

    private func handleTabDragDropOntoStage(
        windowIDs: [WindowID],
        leadWindowID: WindowID,
        sourcePaneID: UUID,
        targetStageID: StageID,
        optionShare: Bool
    ) async {
        let active = stageManager.activeStage
        let resolvedSource = active.flatMap { resolveOverlayPaneContext(overlayPaneID: sourcePaneID, active: $0) }
        let sourceDisplayKey = resolvedSource?.monitor.stableKey ?? activeMonitor(for: leadWindowID)?.stableKey
        let isMovingAway = !optionShare && (resolvedSource?.stage.id != targetStageID)
        if isMovingAway,
           let resolvedSource,
           var sourceStates = bentoPaneStatesByStageDisplay[resolvedSource.sdKey],
           var sourcePane = sourceStates[resolvedSource.realPaneID] {
            pushUndoSnapshot(reason: "moveTabsToStage", for: resolvedSource.stage)
            let previousActive = sourcePane.activeWindowID
            sourcePane.removeWindowsWithMRUFallback(Set(windowIDs))
            let promotedActive = sourcePane.activeWindowID
            sourceStates[resolvedSource.realPaneID] = sourcePane
            bentoPaneStatesByStageDisplay[resolvedSource.sdKey] = sourceStates
            if let promotedActive, promotedActive != previousActive {
                let prep = prepareTabStackWindowForActivation(promotedActive)
                if prep.wasTrackedParked,
                   let pid = prep.ownerPID, pid > 0,
                   let orig = prep.restoredParkedFrame
                       ?? unclampedTabContentFrameByWindowID[promotedActive].map(PersistedRect.init)
                       ?? stageManager.stageContaining(windowID: promotedActive)?.windowRecords[promotedActive]?.lastKnownFrame {
                    _ = await completeTabStackUnpark(promotedActive, pid: pid, originalFrame: orig, expectedEpoch: prep.epoch)
                }
                if prep.wasTrackedMinimized, let pid = prep.ownerPID, pid > 0 {
                    await completeTabStackUnminimize(promotedActive, pid: pid, expectedEpoch: prep.epoch)
                }
                await stageManager.ensureWindowVisible(promotedActive, wasRecentlyUnhidden: prep.didUnhideApplication)
            }
        }
        for wid in windowIDs {
            if optionShare {
                try? await stageManager.shareWindow(wid, toStageID: targetStageID, atZIndex: nil)
            } else {
                try? await stageManager.moveWindow(wid, toStageID: targetStageID, atZIndex: nil)
            }
        }
        if isMovingAway {
            let visibility = collectActiveMonitorTabStackVisibilitySets()
            syncTabStackInactiveVisibility(activeWindows: visibility.active, inactiveWindows: visibility.inactive)
            refreshActiveOverlaysFromStoredState()
            lastRetileStructureSignature = currentLayoutSignature()
            scheduleWorkspaceLayoutSave(reason: .manual)
        }
        if !optionShare,
           preferencesStore.stageSwitchOnSend,
           !stageManager.isStageVisibleOnAnyDisplay(targetStageID) {
            let scope = resolvedSendSwitchScope(
                forWindowID: leadWindowID,
                targetStageID: targetStageID,
                sourceDisplayKey: sourceDisplayKey
            )
            _ = try? await stageManager.switchToStage(targetStageID, scope: scope, reason: .userAction)
        }
    }

    private func executeTabStackDropResolution(
        _ resolution: TabStackDropResolution,
        draggedWindowID: WindowID,
        sourceOverlayPaneID: UUID?,
        targetOverlayPaneID: UUID
    ) async {
        await executeTabStackDropResolution(
            resolution,
            draggedWindowIDs: [draggedWindowID],
            leadWindowID: draggedWindowID,
            sourceOverlayPaneID: sourceOverlayPaneID,
            targetOverlayPaneID: targetOverlayPaneID,
            swapAllTabs: false
        )
    }

    private func executeTabStackDropResolution(
        _ resolution: TabStackDropResolution,
        draggedWindowIDs: [WindowID],
        leadWindowID: WindowID,
        sourceOverlayPaneID: UUID?,
        targetOverlayPaneID: UUID,
        swapAllTabs: Bool
    ) async {
        switch resolution.target {
        case .joinAsTab:
            let isSameStageDisplaySource: Bool = {
                guard let sourceOverlayPaneID,
                      let active = stageManager.activeStage,
                      let resolvedSource = resolveOverlayPaneContext(overlayPaneID: sourceOverlayPaneID, active: active),
                      let resolvedTarget = resolveOverlayPaneContext(overlayPaneID: targetOverlayPaneID, active: active, fallbackWindowID: leadWindowID) else {
                    return false
                }
                return resolvedSource.sdKey == resolvedTarget.sdKey
            }()
            let didMerge = await handlePresetMergeDrop(
                windowIDs: draggedWindowIDs,
                leadWindowID: leadWindowID,
                sourcePaneID: sourceOverlayPaneID,
                targetPaneID: targetOverlayPaneID
            )
            if didMerge, resolution.sourcePaneWillClose, isSameStageDisplaySource, let sourceOverlayPaneID {
                await removeEmptySourcePaneIfAllowed(
                    sourceOverlayPaneID: sourceOverlayPaneID,
                    recordUndo: false
                )
            } else if !didMerge {
                await retileActiveStage(forceInNativeMode: false, recordUndo: false)
            }
        case .swap:
            if let sourceOverlayPaneID, sourceOverlayPaneID != targetOverlayPaneID {
                await handlePresetOptionSwap(
                    sourcePaneID: sourceOverlayPaneID,
                    targetPaneID: targetOverlayPaneID,
                    swapAllTabs: swapAllTabs
                )
            }
        case let .split(_, axis, slot, ratio, _):
            await handlePresetSplitDrop(
                windowIDs: draggedWindowIDs,
                leadWindowID: leadWindowID,
                fromPane: sourceOverlayPaneID,
                ontoPane: targetOverlayPaneID,
                axis: axis,
                slot: slot,
                ratio: ratio,
                closeEmptySource: resolution.sourcePaneWillClose
            )
        case .splitRejectedLocked:
            await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        }
    }

    func isolatedEditablePreset(from preset: BentoPreset, forStageID stageID: StageID) -> BentoPreset {
        let shouldFork: Bool
        if preset.isBuiltIn {
            shouldFork = true
        } else {
            let defaultFallbackID = tabbedPresetStore.allPresets().first?.id
            shouldFork = stageManager.stages.contains { otherStage in
                guard otherStage.id != stageID else { return false }
                let otherAssignedID = tabbedPresetStore.assignedPresetID(for: otherStage.id)
                return otherAssignedID == preset.id || (otherAssignedID == nil && defaultFallbackID == preset.id)
            }
        }
        guard shouldFork else {
            return preset
        }
        let localizedBaseName = L10n.localizedPresetName(
            id: preset.id,
            fallbackName: preset.name,
            language: preferencesStore.languageOverride
        )
        let forkedName = String(
            format: L10n.string("settings.bento_box.copy_name_format", language: preferencesStore.languageOverride),
            localizedBaseName
        )
        return BentoPreset(
            id: UUID(),
            name: forkedName,
            isBuiltIn: false,
            isLockedStructure: preset.isLockedStructure,
            rootNode: preset.rootNode,
            canvasBounds: preset.canvasBounds
        )
    }

    private func isPaneEmptyAcrossAllDisplays(
        paneID realPaneID: UUID,
        in stageID: StageID,
        excludingSDKey: StageDisplayKey? = nil,
        currentSDKey: StageDisplayKey? = nil,
        currentPaneStates: [UUID: BentoPaneRuntimeState]? = nil
    ) -> Bool {
        if let currentSDKey,
           let currentPaneStates,
           currentSDKey != excludingSDKey,
           currentPaneStates[realPaneID]?.windowIDs.isEmpty == false {
            return false
        }
        for (sdKey, paneMap) in bentoPaneStatesByStageDisplay where sdKey.stageID == stageID {
            if sdKey == excludingSDKey {
                continue
            }
            if let currentSDKey, sdKey == currentSDKey, currentPaneStates != nil {
                continue
            }
            if paneMap[realPaneID]?.windowIDs.isEmpty == false {
                return false
            }
        }
        return true
    }

    private func removeEmptySourcePaneIfAllowed(sourceOverlayPaneID: UUID, recordUndo: Bool = true) async {
        guard !preferencesStore.bentoKeepEmptyPaneOnLastClose,
              let active = stageManager.activeStage,
              let resolvedSource = resolveOverlayPaneContext(overlayPaneID: sourceOverlayPaneID, active: active) else {
            return
        }
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolvedSource.monitor.stableKey, stageMode: resolvedSource.stage.mode)
        guard let config = resolvedPresetAndTabConfig(for: resolvedSource.stage, displayKey: resolvedSource.monitor.stableKey, effectiveMode: effectiveMode),
              !config.preset.isLockedStructure,
              config.preset.rootNode.paneCount > 1,
              let paneStates = bentoPaneStatesByStageDisplay[resolvedSource.sdKey],
              paneStates[resolvedSource.realPaneID]?.windowIDs.isEmpty == true,
              isPaneEmptyAcrossAllDisplays(paneID: resolvedSource.realPaneID, in: resolvedSource.stage.id) else {
            return
        }
        await handlePresetRemovePane(paneID: sourceOverlayPaneID, recordUndo: recordUndo)
    }

    func handlePresetSplitDrop(
        windowID: WindowID,
        fromPane sourceOverlayPaneID: UUID?,
        ontoPane targetOverlayPaneID: UUID,
        axis: BentoSplitAxisRecord,
        slot: TileChildSlot,
        ratio: Double,
        closeEmptySource: Bool
    ) async {
        await handlePresetSplitDrop(
            windowIDs: [windowID],
            leadWindowID: windowID,
            fromPane: sourceOverlayPaneID,
            ontoPane: targetOverlayPaneID,
            axis: axis,
            slot: slot,
            ratio: ratio,
            closeEmptySource: closeEmptySource
        )
    }

    func handlePresetSplitDrop(
        windowIDs: [WindowID],
        leadWindowID: WindowID? = nil,
        fromPane sourceOverlayPaneID: UUID?,
        ontoPane targetOverlayPaneID: UUID,
        axis: BentoSplitAxisRecord,
        slot: TileChildSlot,
        ratio: Double,
        closeEmptySource: Bool
    ) async {
        var uniqueIDs: [WindowID] = []
        var seen = Set<WindowID>()
        for wid in windowIDs where seen.insert(wid).inserted {
            uniqueIDs.append(wid)
        }
        guard let firstWID = uniqueIDs.first else { return }
        let effectiveLead = leadWindowID.flatMap { seen.contains($0) ? $0 : nil } ?? firstWID
        guard let active = stageManager.activeStage,
              let resolvedTarget = resolveOverlayPaneContext(overlayPaneID: targetOverlayPaneID, active: active, fallbackWindowID: effectiveLead) else {
            return
        }
        let targetStage = resolvedTarget.stage
        let effectiveMode = windowBehaviorRules.resolvedDisplayMode(for: resolvedTarget.monitor.stableKey, stageMode: targetStage.mode)
        guard let config = resolvedPresetAndTabConfig(for: targetStage, displayKey: resolvedTarget.monitor.stableKey, effectiveMode: effectiveMode),
              !config.preset.isLockedStructure else {
            return
        }
        let basePreset = tabbedPresetStore.assignedPreset(for: targetStage.id)
            ?? tabbedPresetStore.allPresets().first
            ?? config.preset
        var updatedPreset = isolatedEditablePreset(from: basePreset, forStageID: targetStage.id)
        var paneStates = bentoPaneStatesByStageDisplay[resolvedTarget.sdKey] ?? bentoSolver.initialPaneStates(for: updatedPreset)

        let existingIDs = Set(updatedPreset.rootNode.allPaneIDs)
        let newPaneTitle = String(
            format: L10n.string("settings.bento_box.default_pane_name", language: preferencesStore.languageOverride),
            updatedPreset.rootNode.paneCount + 1
        )
        guard (try? bentoSolver.splitPane(
            targetPaneID: resolvedTarget.realPaneID,
            axis: axis,
            slot: slot,
            ratio: slot == .first ? ratio : (1.0 - ratio),
            newPaneTitle: newPaneTitle,
            in: &updatedPreset,
            paneStates: &paneStates
        )) != nil else {
            return
        }
        guard let createdPaneID = updatedPreset.rootNode.allPaneIDs.first(where: { !existingIDs.contains($0) }) else {
            return
        }

        pushUndoSnapshot(reason: "splitDrop", for: targetStage)
        zoomedPaneIDByStageDisplay.removeValue(forKey: resolvedTarget.sdKey)
        for wid in uniqueIDs where windowBehaviorRules.runtimeWindowBehaviorOverride(for: wid) == .keepFloating {
            windowBehaviorRules.setWindowFloating(false, windowID: wid)
        }

        // BentoLayoutSolver.insertPane places createdPaneID at .first (for .first) or .second (for .second)
        // while keeping existing target windows in resolvedTarget.realPaneID.
        let destinationPaneID = createdPaneID

        let resolvedSource = sourceOverlayPaneID.flatMap { resolveOverlayPaneContext(overlayPaneID: $0, active: active) }
        var previousSourceActive: WindowID?
        var promotedSourceActive: WindowID?
        if let resolvedSource {
            if resolvedSource.sdKey == resolvedTarget.sdKey {
                if var srcState = paneStates[resolvedSource.realPaneID] {
                    previousSourceActive = srcState.activeWindowID
                    srcState.removeWindowsWithMRUFallback(Set(uniqueIDs))
                    promotedSourceActive = (srcState.activeWindowID != previousSourceActive) ? srcState.activeWindowID : nil
                    paneStates[resolvedSource.realPaneID] = srcState
                }
            } else if var otherStates = bentoPaneStatesByStageDisplay[resolvedSource.sdKey],
                      var srcState = otherStates[resolvedSource.realPaneID] {
                previousSourceActive = srcState.activeWindowID
                srcState.removeWindowsWithMRUFallback(Set(uniqueIDs))
                promotedSourceActive = (srcState.activeWindowID != previousSourceActive) ? srcState.activeWindowID : nil
                otherStates[resolvedSource.realPaneID] = srcState
                bentoPaneStatesByStageDisplay[resolvedSource.sdKey] = otherStates
            }
        }

        for wid in uniqueIDs {
            _ = try? bentoSolver.mergeTab(
                wid,
                fromPane: nil,
                intoPane: destinationPaneID,
                activate: (wid == effectiveLead),
                preset: updatedPreset,
                paneStates: &paneStates
            )
        }
        if var destState = paneStates[destinationPaneID],
           let leadIdx = destState.windowIDs.firstIndex(of: effectiveLead) {
            destState.activeTabIndex = leadIdx
            destState.recordMRUFocus(effectiveLead)
            paneStates[destinationPaneID] = destState
        }

        if closeEmptySource,
           let resolvedSource,
           resolvedSource.sdKey == resolvedTarget.sdKey,
           resolvedSource.realPaneID != destinationPaneID,
           isPaneEmptyAcrossAllDisplays(
               paneID: resolvedSource.realPaneID,
               in: targetStage.id,
               currentSDKey: resolvedTarget.sdKey,
               currentPaneStates: paneStates
           ),
           updatedPreset.rootNode.paneCount > 1 {
            _ = try? bentoSolver.removePane(resolvedSource.realPaneID, from: &updatedPreset, paneStates: &paneStates)
        }

        try? tabbedPresetStore.upsertPreset(updatedPreset, persist: true)
        try? tabbedPresetStore.assignPreset(updatedPreset.id, to: targetStage.id, persist: true)
        syncLastKnownBentoPreset(updatedPreset, primaryStageID: targetStage.id)
        bentoPaneStatesByStageDisplay[resolvedTarget.sdKey] = paneStates
        let (safeArea, gap) = effectiveLayoutSafeArea(for: resolvedTarget.monitor)
        let preSolved = bentoSolver.solve(
            preset: updatedPreset,
            in: safeArea,
            gap: gap,
            paneStates: paneStates,
            tabBarConfig: currentTabBarLayoutConfig(
                for: updatedPreset,
                reserveOverride: config.reserveTabBarSpace,
                heightOverride: config.tabBarHeight
            )
        )
        let fallbackTargetFrame = preSolved.pane(id: destinationPaneID)?.contentFrame ?? safeArea
        let transferProtectedIDs = Set(uniqueIDs)
        stageManager.beginCrossDisplayTransferProtection(for: transferProtectedIDs)
        defer { stageManager.endCrossDisplayTransferProtection(for: transferProtectedIDs) }
        for wid in uniqueIDs {
            let winFrame = preSolved.windowMutations.first(where: { $0.windowID == wid })?.frame ?? fallbackTargetFrame
            await transferDroppedWindowOwnershipIfNeeded(
                wid,
                to: targetStage,
                on: resolvedTarget.monitor,
                targetFrame: winFrame
            )
        }
        // Ensure previously unfocused/hidden lead tab (and promoted source MRU tab) unhide cleanly into their panes.
        let leadPrep = prepareTabStackWindowForActivation(effectiveLead)
        if leadPrep.wasTrackedParked,
           let pid = leadPrep.ownerPID, pid > 0,
           let orig = leadPrep.restoredParkedFrame
               ?? unclampedTabContentFrameByWindowID[effectiveLead].map(PersistedRect.init)
               ?? stageManager.stageContaining(windowID: effectiveLead)?.windowRecords[effectiveLead]?.lastKnownFrame {
            _ = await completeTabStackUnpark(effectiveLead, pid: pid, originalFrame: orig, expectedEpoch: leadPrep.epoch)
        }
        if leadPrep.wasTrackedMinimized, let pid = leadPrep.ownerPID, pid > 0 {
            await completeTabStackUnminimize(effectiveLead, pid: pid, expectedEpoch: leadPrep.epoch)
        }
        var promotedPrep: (ownerPID: pid_t?, wasTrackedMinimized: Bool, didUnhideApplication: Bool, wasTrackedParked: Bool, restoredParkedFrame: PersistedRect?, epoch: UInt64)?
        if let promotedSourceActive {
            promotedPrep = prepareTabStackWindowForActivation(promotedSourceActive)
            if promotedPrep?.wasTrackedParked == true,
               let pid = promotedPrep?.ownerPID, pid > 0,
               let orig = promotedPrep?.restoredParkedFrame
                   ?? unclampedTabContentFrameByWindowID[promotedSourceActive].map(PersistedRect.init)
                   ?? stageManager.stageContaining(windowID: promotedSourceActive)?.windowRecords[promotedSourceActive]?.lastKnownFrame {
                _ = await completeTabStackUnpark(promotedSourceActive, pid: pid, originalFrame: orig, expectedEpoch: promotedPrep?.epoch ?? 0)
            }
            if promotedPrep?.wasTrackedMinimized == true, let pid = promotedPrep?.ownerPID, pid > 0 {
                await completeTabStackUnminimize(promotedSourceActive, pid: pid, expectedEpoch: promotedPrep?.epoch)
            }
        }
        let visibility = collectActiveMonitorTabStackVisibilitySets()
        syncTabStackInactiveVisibility(activeWindows: visibility.active, inactiveWindows: visibility.inactive)
        if let promotedSourceActive, let promotedPrep {
            await stageManager.ensureWindowVisible(promotedSourceActive, wasRecentlyUnhidden: promotedPrep.didUnhideApplication)
        }
        await stageManager.ensureWindowVisible(effectiveLead, wasRecentlyUnhidden: leadPrep.didUnhideApplication)

        let targetFrame = preSolved.windowMutations.first(where: { $0.windowID == effectiveLead })?.frame ?? fallbackTargetFrame
        let monitors = activeNonMirroredMonitors()
        if windowTracker.window(for: effectiveLead).flatMap({ resolvedMonitor(for: $0, in: monitors)?.stableKey }) != resolvedTarget.monitor.stableKey {
            _ = try? await windowAccessibility.applyFrame(targetFrame, to: effectiveLead, animated: false)
            await windowTracker.refreshNow()
        }
        await retileActiveStage(forceInNativeMode: false, recordUndo: false)
        scheduleWorkspaceLayoutSave(reason: .manual)
    }

    /// Safely quits (or Option-relaunches after verified termination) the owning app of `windowID` (#6).
    func handlePresetQuitApp(windowID: WindowID, relaunch: Bool) async {
        guard let tracked = windowTracker.window(for: windowID) else { return }
        let pid = tracked.pid
        let bundleURL = NSRunningApplication(processIdentifier: pid)?.bundleURL
            ?? tracked.bundleIdentifier.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }

        // Restore alpha & unhide first across all windows of this PID so unsaved-document confirmation sheets remain visible and interactive.
        restoreTabStackAlphaAndUnhide(windowID, respectAlphaStash: true)
        for win in windowTracker.windows where win.pid == pid && win.windowID != windowID {
            restoreTabStackAlphaAndUnhide(win.windowID, respectAlphaStash: true)
        }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if app.isHidden {
            _ = app.unhide()
        }
        _ = app.activate(options: [])
        let sentTerminate = app.terminate()
        guard sentTerminate else { return }

        if relaunch, let bundleURL {
            let didTerminate = await waitForApplicationTermination(pid: pid, timeoutSeconds: 8.0)
            guard didTerminate else { return }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
        }
    }

    static func stagesBarCardID(
        atAppKitPoint appKitLocation: CGPoint,
        panelFrame: CGRect,
        cards: [StageCardViewModel],
        edge: StagesBarEdge
    ) -> StageID? {
        guard !cards.isEmpty, panelFrame.contains(appKitLocation) else { return nil }
        let fraction: CGFloat
        if edge.isHorizontal {
            fraction = max(0, min(0.9999, (appKitLocation.x - panelFrame.minX) / max(1, panelFrame.width)))
        } else {
            fraction = max(0, min(0.9999, (panelFrame.maxY - appKitLocation.y) / max(1, panelFrame.height)))
        }
        let cardIndex = min(cards.count - 1, Int(fraction * CGFloat(cards.count)))
        return cards[cardIndex].id
    }

    private func waitForApplicationTermination(pid: pid_t, timeoutSeconds: TimeInterval) async -> Bool {
        if NSRunningApplication(processIdentifier: pid)?.isTerminated != false {
            return true
        }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if NSRunningApplication(processIdentifier: pid)?.isTerminated != false {
                return true
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        return NSRunningApplication(processIdentifier: pid)?.isTerminated != false
    }
}
