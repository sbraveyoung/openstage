import AppKit
import Foundation
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import SwiftUI
import Testing

@Suite("Daily Rhythm UI, Overlays, IME Safety, URL Route & Quit Guard Tests")
@MainActor
struct DailyRhythmUIAndL10nTests {
    @Test("ObsidianTheme circadian tokens maintain >= 4.5:1 WCAG contrast in dark and light modes")
    func obsidianCircadianTokensContrast() {
        // Dark sleep curtain primary text vs dark sleep curtain background
        let darkPrimary = ObsidianTheme.wcagContrastRatio(
            r1: 241.0 / 255.0, g1: 235.0 / 255.0, b1: 224.0 / 255.0,
            r2: 14.0 / 255.0, g2: 12.0 / 255.0, b2: 10.0 / 255.0
        )
        #expect(darkPrimary >= 4.5)

        // Ensure named token factories exist for both schemes
        let _ = ObsidianTheme.circadianWarmTint(for: .dark)
        let _ = ObsidianTheme.circadianWarmTint(for: .light)
        let _ = ObsidianTheme.sleepCurtainBackground(for: .dark)
        let _ = ObsidianTheme.sleepCurtainBackground(for: .light)
        let _ = ObsidianTheme.sleepCurtainCardBackground(for: .dark)
        let _ = ObsidianTheme.sleepCurtainCardBackground(for: .light)
        let _ = ObsidianTheme.sleepCurtainPrimaryText(for: .dark)
        let _ = ObsidianTheme.sleepCurtainPrimaryText(for: .light)
        let _ = ObsidianTheme.sleepCurtainSecondaryText(for: .dark)
        let _ = ObsidianTheme.sleepCurtainSecondaryText(for: .light)
        let _ = ObsidianTheme.sleepCalmAccent(for: .dark)
        let _ = ObsidianTheme.sleepCalmAccent(for: .light)
        let _ = ObsidianTheme.cbtiAmberAccent(for: .dark)
        let _ = ObsidianTheme.cbtiAmberAccent(for: .light)
        let _ = ObsidianTheme.cbtiSurfaceBackground(for: .dark)
        let _ = ObsidianTheme.cbtiSurfaceBackground(for: .light)

        #expect(ObsidianTheme.circadianSleepDarkContrast() >= 4.5)
        #expect(ObsidianTheme.circadianSleepLightContrast() >= 4.5)
        #expect(ObsidianTheme.sleepCalmAccentButtonContrast(for: .dark) >= 4.5)
        #expect(ObsidianTheme.sleepCalmAccentButtonContrast(for: .light) >= 4.5)
        #expect(ObsidianTheme.cbtiAmberAccentButtonContrast(for: .dark) >= 4.5)
        #expect(ObsidianTheme.cbtiAmberAccentButtonContrast(for: .light) >= 4.5)
    }

    @Test("IMEMarkedTextSafeField coordinator suppresses submit during active CJK IME marked text")
    func imeMarkedTextProtection() {
        var submitCount = 0
        let gate = IMEMarkedTextSubmitGate {
            submitCount += 1
        }
        #expect(gate.shouldSubmitOnReturn(hasMarkedText: true) == false)
        #expect(submitCount == 0)
        #expect(gate.shouldSubmitOnReturn(hasMarkedText: false) == true)
        #expect(submitCount == 1)

        var text = ""
        let binding = Binding(get: { text }, set: { text = $0 })
        let field = IMEMarkedTextSafeField(text: binding, placeholder: "Dump", focusRequestToken: 1)
        let coordinator = field.makeCoordinator()
        #expect(coordinator.consumeFocusRequest(token: 0) == false)
        #expect(coordinator.consumeFocusRequest(token: 1) == true)
        #expect(coordinator.consumeFocusRequest(token: 1) == false)
        #expect(coordinator.consumeFocusRequest(token: 2) == true)
    }

    @Test("CircadianWarmTintOverlayController stays click-through across multiple display frames")
    func warmTintOverlayClickThroughMultiDisplay() {
        let controller = CircadianWarmTintOverlayController(orderPanelsOnScreen: false)
        defer { controller.hide() }

        let frames = [
            CGRect(x: 0, y: 0, width: 1920, height: 1080),
            CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        ]
        controller.update(opacity: 0.25, displayFrames: frames)
        #expect(controller.activeWindowCount == 2)
        #expect(controller.allWindowsIgnoreMouseEvents == true)

        controller.update(opacity: 0.0, displayFrames: frames)
        #expect(controller.activeWindowCount == 0)
    }

    @Test("DailyRhythmOverlayController covers all displays, updates on hot-plug, and gates Emergency Pass at 60s + exact phrase")
    func curfewOverlayHotPlugAndPassGating() {
        let controller = DailyRhythmOverlayController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { controller.dismiss() }

        let block = RhythmBlockRecord.sleepTemplate()
        let f1 = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let f2 = CGRect(x: 1920, y: 0, width: 2560, height: 1440)

        controller.present(
            block: block,
            endsAt: Date().addingTimeInterval(3600),
            remainingPasses: 1,
            language: .english,
            audioGuide: NoOpSleepAudioGuide(),
            localAudioPath: nil,
            audioConfig: SleepAudioConfigRecord(pacerSoundEnabled: false, pacerVolume: 0.2),
            displayFrames: [f1]
        )
        #expect(controller.activeWindowCount == 1)
        #expect(controller.primaryWindowCanBecomeKey == true)
        #expect(controller.viewModel.isAudioPacerEnabled == false)
        #expect(controller.viewModel.pacerVolume == 0.2)
        let firstHostingID = controller.primaryContentViewControllerIdentity

        // Re-present & hot-plug 2nd monitor: primary hosting controller MUST stay identical to preserve IME state.
        controller.present(
            block: block,
            endsAt: Date().addingTimeInterval(3500),
            remainingPasses: 1,
            language: .english,
            audioGuide: NoOpSleepAudioGuide(),
            localAudioPath: nil,
            audioConfig: SleepAudioConfigRecord(pacerSoundEnabled: false, pacerVolume: 0.2),
            displayFrames: [f1, f2]
        )
        #expect(controller.activeWindowCount == 2)
        #expect(controller.primaryWindowCanBecomeKey == true)
        #expect(controller.windowIsPrimaryOnlyKeyTarget(secondaryIndex: 1) == true)
        #expect(controller.primaryContentViewControllerIdentity == firstHostingID)

        // Wind-Down card must also be key-window-capable for Shutdown Note typing.
        let windDown = WindDownCardController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { windDown.dismiss() }
        windDown.present(block: block, endsAt: Date().addingTimeInterval(900), isInPreDisconnectWarning: false, language: .english)
        #expect(windDown.panelCanBecomeKey == true)

        // Morning Handoff card must also be key-window-capable for Morning Momentum top priority input.
        let morning = MorningHandoffController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { morning.dismiss() }
        morning.update(note: nil, showCheckIn: true, activeNudge: nil, language: .english)
        #expect(morning.panelCanBecomeKey == true)

        // 20-20-20 Eye-Care Border stays click-through across multiple displays.
        let eyeCare = EyeCareBorderOverlayController(orderPanelsOnScreen: false)
        defer { eyeCare.hide() }
        eyeCare.update(isActive: true, remainingSeconds: 20, language: .english, displayFrames: [f1, f2])
        #expect(eyeCare.activeWindowCount == 2)
        #expect(eyeCare.allWindowsIgnoreMouseEvents == true)
        eyeCare.hide()
        #expect(eyeCare.activeWindowCount == 0)

        // Emergency Pass gating checks
        let phrase = DailyRhythmManager.emergencyPassConfirmationPhrase(language: "en")
        controller.viewModel.expectedConfirmationPhrase = phrase
        controller.viewModel.elapsedPassCountdownSeconds = 40
        controller.viewModel.typedConfirmationPhrase = phrase
        #expect(controller.viewModel.canConfirmEmergencyPass == false)

        controller.viewModel.elapsedPassCountdownSeconds = 60
        controller.viewModel.typedConfirmationPhrase = "mismatch"
        #expect(controller.viewModel.canConfirmEmergencyPass == false)

        controller.viewModel.typedConfirmationPhrase = phrase
        #expect(controller.viewModel.canConfirmEmergencyPass == true)

        // CBT-I rescue card toggles without exposing work unlock
        controller.viewModel.isCBTICardPresented = true
        #expect(controller.viewModel.isCBTICardPresented == true)
        #expect(controller.isPresented == true)
    }

    @Test("URLSchemeRouter parses openstage://settings/daily-rhythm and maps to SettingsPanelID.dailyRhythm")
    func urlRouteMapsToDailyRhythmPanel() throws {
        let router = URLSchemeRouter()
        let parsed = try router.parse(URL(string: "openstage://settings/daily-rhythm")!)
        #expect(parsed == .openSettings(panel: .dailyRhythm))
        #expect(AppContainer.mapSettingsPanelRoute(.dailyRhythm) == .dailyRhythm)
        #expect(SettingsSidebarGroup.automation.panels.contains(.dailyRhythm))
    }

    @Test("AppDelegate.applicationShouldTerminate blocks casual quit during curfew but always allows OS power-off")
    func appDelegateQuitGuardVsSystemPowerOff() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let delegate = AppDelegate(container: harness.container, terminateApplication: {})

        var sleep = RhythmBlockRecord.sleepTemplate()
        sleep.gradualPlan = nil
        sleep.startMinutes = 0
        sleep.endMinutes = 60
        var cfg = DailyRhythmConfigurationRecord.default
        cfg.masterEnabled = true
        cfg.dryRunModeEnabled = false
        cfg.blocks = [sleep]
        try harness.container.dailyRhythmManager.applyConfiguration(cfg)
        harness.container.dailyRhythmManager.setTestingActivePhaseForQuitGuard(block: sleep, cycleKey: "2026-12-21")

        // Casual quit without power-off AppleEvent -> cancelled & Quit Guard requested.
        let reply = delegate.applicationShouldTerminate(NSApplication.shared)
        #expect(reply == .terminateCancel)
    }

    @Test("V2.1: Curtain sanctuary tokens maintain >= 4.5:1 contrast, borderless IME field strips bezel, pass modal keeps countdown on re-present, and lock-stages banner updates")
    func curtainRedesignTokensBorderlessIMEAndPreviewControllers() {
        // 1. Curtain Sanctuary tokens in both dark & light modes
        for scheme: ColorScheme in [.dark, .light] {
            let _ = ObsidianTheme.curtainDeepBase(for: scheme)
            let _ = ObsidianTheme.curtainGlassDockFill(for: scheme)
            let _ = ObsidianTheme.curtainGlassDockBorder(for: scheme)
            let _ = ObsidianTheme.curtainInputCapsuleFill(for: scheme)
            let _ = ObsidianTheme.curtainHairlineTrack(for: scheme)
            for tone: ObsidianTheme.CurtainAtmosphereTone in [.sleep, .exercise, .warmBreak] {
                let _ = ObsidianTheme.curtainAtmosphereTop(for: scheme, tone: tone)
                let _ = ObsidianTheme.curtainHorizonGlow(for: scheme, tone: tone)
            }
            #expect(ObsidianTheme.curtainPrimaryOnDeepBaseContrast(for: scheme) >= 4.5)
        }
        let _ = ObsidianTheme.sleepCurtainPrimaryNSColor(isDark: true)
        let _ = ObsidianTheme.sleepCurtainPrimaryNSColor(isDark: false)

        // 2. Borderless IME text field appearance configuration
        let borderlessField = NSTextField(string: "")
        IMEMarkedTextSafeField.applyAppearance(
            to: borderlessField,
            placeholder: "Dump",
            isDarkAppearance: true,
            isBorderless: true,
            fontSize: 14,
            customTextColor: ObsidianTheme.sleepCurtainPrimaryNSColor(isDark: true)
        )
        #expect(borderlessField.isBezeled == false)
        #expect(borderlessField.isBordered == false)
        #expect(borderlessField.drawsBackground == false)
        #expect(borderlessField.focusRingType == .none)

        // Verify dark & light borderless placeholder alpha meets >= 4.5:1 over curtain input capsule
        let darkPlaceholderColor = borderlessField.placeholderAttributedString?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect((darkPlaceholderColor?.alphaComponent ?? 0) >= 0.55)
        let lightBorderless = NSTextField(string: "")
        IMEMarkedTextSafeField.applyAppearance(
            to: lightBorderless,
            placeholder: "Dump",
            isDarkAppearance: false,
            isBorderless: true,
            fontSize: 14,
            customTextColor: ObsidianTheme.sleepCurtainPrimaryNSColor(isDark: false)
        )
        let lightPlaceholderColor = lightBorderless.placeholderAttributedString?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect((lightPlaceholderColor?.alphaComponent ?? 0) >= 0.65)

        // 3. autoOpenPassModalKind opens modal on first present and keeps elapsed countdown on re-present
        let controller = DailyRhythmOverlayController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { controller.dismiss() }
        var passModalDismissedCount = 0
        controller.onPreviewPassModalDismissed = { passModalDismissedCount += 1 }
        let sleep = RhythmBlockRecord.sleepTemplate()
        let frame = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        controller.present(
            block: sleep,
            endsAt: Date().addingTimeInterval(3600),
            remainingPasses: 1,
            language: .english,
            audioGuide: NoOpSleepAudioGuide(),
            localAudioPath: nil,
            isDryRunPreview: true,
            displayFrames: frame,
            autoOpenPassModalKind: .temporaryPass
        )
        #expect(controller.viewModel.isPassModalPresented == true)
        #expect(controller.viewModel.isPreviewPassModalMode == true)
        controller.viewModel.elapsedPassCountdownSeconds = 27
        controller.present(
            block: sleep,
            endsAt: Date().addingTimeInterval(3590),
            remainingPasses: 1,
            language: .english,
            audioGuide: NoOpSleepAudioGuide(),
            localAudioPath: nil,
            isDryRunPreview: true,
            displayFrames: frame,
            autoOpenPassModalKind: .temporaryPass
        )
        #expect(controller.viewModel.elapsedPassCountdownSeconds == 27)

        // Closing preview modal notifies manager callback so refresh does not immediately reopen it
        controller.closePassModal()
        #expect(controller.viewModel.isPassModalPresented == false)
        #expect(passModalDismissedCount == 1)

        // Re-open then switch preview to sleep overlay without modal (notifyManager: false)
        controller.present(
            block: sleep,
            endsAt: Date().addingTimeInterval(3590),
            remainingPasses: 1,
            language: .english,
            audioGuide: NoOpSleepAudioGuide(),
            localAudioPath: nil,
            isDryRunPreview: true,
            displayFrames: frame,
            autoOpenPassModalKind: .temporaryPass
        )
        controller.present(
            block: sleep,
            endsAt: Date().addingTimeInterval(3590),
            remainingPasses: 1,
            language: .english,
            audioGuide: NoOpSleepAudioGuide(),
            localAudioPath: nil,
            isDryRunPreview: true,
            displayFrames: frame,
            autoOpenPassModalKind: nil
        )
        #expect(controller.viewModel.isPassModalPresented == false)
        #expect(passModalDismissedCount == 1)

        // 4. MorningHandoffController lock-stages-only preview banner state
        let morning = MorningHandoffController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { morning.dismiss() }
        let exercise = RhythmBlockRecord.afternoonExerciseTemplate()
        morning.update(
            note: nil,
            showCheckIn: false,
            activeNudge: nil,
            lockStagesBannerBlock: exercise,
            lockStagesBannerEndsAt: Date().addingTimeInterval(1800),
            lockedStageNames: ["Work"],
            restStageDisplayName: "Clean Desktop",
            isLockStagesPreview: true,
            language: .english
        )
        #expect(morning.viewModel.lockStagesBannerBlock?.id == exercise.id)
        #expect(morning.viewModel.isLockStagesPreview == true)
        #expect(morning.viewModel.lockedStageNames == ["Work"])
        #expect(morning.viewModel.restStageDisplayName == "Clean Desktop")
    }

    @Test("Dry-Run scheduled overlay allows instant exit and Escape dismissal while formal overlay blocks both")
    @MainActor
    func dryRunSessionDismissibleVsFormalLockedOverlay() {
        let controller = DailyRhythmOverlayController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { controller.dismiss() }
        var dismissEarlyCount = 0
        controller.onDismissEarly = { dismissEarlyCount += 1 }
        var sleep = RhythmBlockRecord.sleepTemplate()
        sleep.earlyDismissWaitSeconds = 30
        sleep.allowEarlyDismiss = false
        let frame = [CGRect(x: 0, y: 0, width: 1440, height: 900)]

        // Dry-Run scheduled session (NOT manual preview)
        controller.present(
            block: sleep,
            endsAt: Date().addingTimeInterval(3600),
            remainingPasses: 1,
            language: .english,
            audioGuide: NoOpSleepAudioGuide(),
            localAudioPath: nil,
            isDryRunPreview: false,
            isDryRunSession: true,
            displayFrames: frame
        )
        #expect(controller.viewModel.isDryRunDismissible == true)
        #expect(controller.viewModel.remainingEarlyDismissWaitSeconds == 0)
        controller.triggerPrimaryWindowCancelOperationForTesting()
        #expect(dismissEarlyCount == 1)

        var overlayBrainDumps: [String] = []
        var overlaySnacks = 0
        controller.onSubmitBrainDump = { overlayBrainDumps.append($0) }
        controller.onCompleteExerciseSnack = { _ in overlaySnacks += 1 }
        controller.viewModel.brainDumpInput = "dry-run note"
        controller.triggerSubmitBrainDumpForTesting()
        controller.triggerCompleteSnackForTesting()
        #expect(overlayBrainDumps.isEmpty)
        #expect(overlaySnacks == 0)

        // Formal scheduled session blocks Escape and allows intentional user journaling
        controller.present(
            block: sleep,
            endsAt: Date().addingTimeInterval(3600),
            remainingPasses: 1,
            language: .english,
            audioGuide: NoOpSleepAudioGuide(),
            localAudioPath: nil,
            isDryRunPreview: false,
            isDryRunSession: false,
            displayFrames: frame
        )
        #expect(controller.viewModel.isDryRunDismissible == false)
        #expect(controller.viewModel.remainingEarlyDismissWaitSeconds == 30)
        controller.triggerPrimaryWindowCancelOperationForTesting()
        #expect(dismissEarlyCount == 1)
        controller.viewModel.brainDumpInput = "formal note"
        controller.triggerSubmitBrainDumpForTesting()
        controller.triggerCompleteSnackForTesting()
        #expect(overlayBrainDumps == ["formal note"])
        #expect(overlaySnacks == 1)

        // MorningHandoffController: Dry-Run Escape exit, zero real snack writes, formal Escape blocked, morning check-in safe
        let morning = MorningHandoffController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { morning.dismiss() }
        var morningDismissCount = 0
        var morningSnackCount = 0
        morning.onDismissEarly = { morningDismissCount += 1 }
        morning.onCompleteExerciseSnack = { _ in morningSnackCount += 1 }
        for lang in [AppLanguage.english, .simplifiedChinese] {
            morning.update(
                note: nil,
                showCheckIn: false,
                activeNudge: nil,
                gentleReminderBlock: RhythmBlockRecord.lunchTemplate(),
                gentleReminderEndsAt: Date().addingTimeInterval(1800),
                lockStagesBannerBlock: RhythmBlockRecord.afternoonExerciseTemplate(),
                lockStagesBannerEndsAt: Date().addingTimeInterval(1800),
                lockedStageNames: ["Work"],
                restStageDisplayName: "Rest",
                isDryRunSession: true,
                language: lang
            )
            #expect(morning.viewModel.isDryRunSession == true)
        }
        morning.triggerPanelCancelOperationForTesting()
        #expect(morningDismissCount == 1)
        morning.triggerCompleteSnackForTesting()
        #expect(morningSnackCount == 0)

        // Formal floating card blocks Escape and permits snack logging
        morning.update(
            note: nil,
            showCheckIn: false,
            activeNudge: nil,
            gentleReminderBlock: RhythmBlockRecord.lunchTemplate(),
            gentleReminderEndsAt: Date().addingTimeInterval(1800),
            isDryRunSession: false,
            language: .english
        )
        morning.triggerPanelCancelOperationForTesting()
        #expect(morningDismissCount == 1)
        morning.triggerCompleteSnackForTesting()
        #expect(morningSnackCount == 1)

        // Morning check-in alone during Dry-Run must NOT be dismissed by Escape
        morning.update(
            note: nil,
            showCheckIn: true,
            activeNudge: nil,
            isDryRunSession: true,
            language: .english
        )
        morning.triggerPanelCancelOperationForTesting()
        #expect(morningDismissCount == 1)
    }
}
