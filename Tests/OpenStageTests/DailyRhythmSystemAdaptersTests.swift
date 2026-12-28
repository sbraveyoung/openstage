import Foundation
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Testing

@Suite("Daily Rhythm System Adapters Tests (DDC/CI, Shortcuts, Remote, Audio)")
struct DailyRhythmSystemAdaptersTests {
    @Test("DDC/CI packet codec encodes VCP 0x10 get/set packets with valid XOR checksum and decodes replies")
    func ddcPacketCodecRoundTripAndClamping() {
        let getPacket = DisplayDDCPacketCodec.buildGetVCPPacket(vcpCode: DisplayDDCPacketCodec.vcpBrightness)
        #expect(getPacket == [0x82, 0x01, 0x10, UInt8(0x6E) ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10])

        let setPacket = DisplayDDCPacketCodec.buildSetVCPPacket(
            vcpCode: DisplayDDCPacketCodec.vcpBrightness,
            value: 15,
            maximum: 100
        )
        #expect(setPacket.count == 6)
        #expect(setPacket[0] == 0x84)
        #expect(setPacket[1] == 0x03)
        #expect(setPacket[2] == 0x10)
        #expect(setPacket[3] == 0x00)
        #expect(setPacket[4] == 15)
        let expectedChecksum = [UInt8(0x6E), 0x51, 0x84, 0x03, 0x10, 0x00, 15].reduce(0, ^)
        #expect(setPacket[5] == expectedChecksum)

        // Clamping above maximum.
        let clamped = DisplayDDCPacketCodec.buildSetVCPPacket(
            vcpCode: DisplayDDCPacketCodec.vcpBrightness,
            value: 250,
            maximum: 100
        )
        #expect(clamped[4] == 100)

        // Valid 11-byte MCCS VCP reply: cur=45 (0x002D), max=100 (0x0064).
        let replyBody: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x2D]
        let replyChecksum = replyBody.reduce(UInt8(0x50), ^)
        let reply = replyBody + [replyChecksum]
        let decoded = DisplayDDCPacketCodec.decodeVCPReply(reply, expectedCode: 0x10)
        #expect(decoded?.current == 45)
        #expect(decoded?.maximum == 100)

        // Exact frame captured live from DELL U2725QE on 2026-12-21.
        let dellFrame: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x64, 0xA4]
        let dellDecoded = DisplayDDCPacketCodec.decodeVCPReply(dellFrame, expectedCode: 0x10)
        #expect(dellDecoded?.current == 100)
        #expect(dellDecoded?.maximum == 100)

        // Corrupted reply returns nil.
        var badReply = reply
        badReply[badReply.count - 1] ^= 0xFF
        #expect(DisplayDDCPacketCodec.decodeVCPReply(badReply, expectedCode: 0x10) == nil)
    }

    @Test("ShortcutNameValidator & ShortcutListParser block injection and parse output cleanly")
    func shortcutValidationAndListParsing() async {
        #expect(ShortcutNameValidator.validate("睡眠") == .success("睡眠"))
        #expect(ShortcutNameValidator.validate("  下班提醒  ") == .success("下班提醒"))
        #expect((try? ShortcutNameValidator.validate("").get()) == nil)
        #expect((try? ShortcutNameValidator.validate("-bad").get()) == nil)
        #expect((try? ShortcutNameValidator.validate("abc\0def").get()) == nil)

        let parsed = ShortcutListParser.parse(" 睡眠 \n\n下班提醒\n睡眠\n吃褪黑素\n")
        #expect(parsed == ["睡眠", "下班提醒", "吃褪黑素"])

        let recorded = Box<[(String, [String])]>(value: [])
        let runner = CommandBackedSystemShortcutRunner { executable, arguments, _ in
            recorded.withLock { $0.append((executable, arguments)) }
            if arguments == ["list"] {
                return (0, "睡眠\n吃褪黑素\n", "", false)
            }
            if arguments == ["run", "睡眠"] {
                return (0, "", "", false)
            }
            if arguments == ["run", "Missing"] {
                return (1, "", "Error: Couldn't find shortcut", false)
            }
            return (1, "", "timeout", true)
        }

        let listed = await runner.listShortcuts()
        #expect((try? listed.get()) == ["睡眠", "吃褪黑素"])

        let ok = await runner.runShortcut(named: "睡眠", timeout: .seconds(5))
        #expect(ok.succeeded == true)

        let missing = await runner.runShortcut(named: "Missing", timeout: .seconds(5))
        #expect(missing.succeeded == false)
        #expect(missing.message.contains("Couldn't find shortcut"))

        let timedOut = await runner.runShortcut(named: "Slow", timeout: .seconds(1))
        #expect(timedOut.succeeded == false)
        #expect(timedOut.message.localizedCaseInsensitiveContains("timed out"))

        // Verify discrete argv without shell invocation.
        let calls = recorded.withLock { $0 }
        #expect(calls.allSatisfy { $0.0 == "/usr/bin/shortcuts" })
    }

    @Test("RemoteEntrypointSafetyDenylist protects OpenStage, devgate, cua-driver, Tailscale, and critical macOS apps")
    func remoteEntrypointSafetyDenylist() {
        #expect(RemoteEntrypointSafetyDenylist.isProtected(kind: .interactiveApp, identifier: "com.openstage.app", selfBundleID: "com.openstage.app"))
        #expect(RemoteEntrypointSafetyDenylist.isProtected(kind: .interactiveApp, identifier: "com.apple.finder"))
        #expect(RemoteEntrypointSafetyDenylist.isProtected(kind: .interactiveApp, identifier: "com.apple.loginwindow"))
        #expect(RemoteEntrypointSafetyDenylist.isProtected(kind: .interactiveApp, identifier: "com.apple.WindowServer"))
        #expect(RemoteEntrypointSafetyDenylist.isProtected(kind: .interactiveApp, identifier: "com.apple.dock"))
        #expect(RemoteEntrypointSafetyDenylist.isProtected(kind: .interactiveApp, identifier: "io.tailscale.ipn.macos"))
        #expect(RemoteEntrypointSafetyDenylist.isProtected(kind: .userService, identifier: "com.local.devgate"))
        #expect(RemoteEntrypointSafetyDenylist.isProtected(kind: .userService, identifier: "com.cua-driver.daemon"))
        #expect(!RemoteEntrypointSafetyDenylist.isProtected(kind: .interactiveApp, identifier: "com.example.remote-client"))
    }

    @Test("Breathing cadence patterns and local audio file validation work offline")
    func breathingCadenceAndLocalAudioValidation() {
        let sigh = BreathingPattern.physiologicalSigh.steps
        #expect(sigh.count == 3)
        #expect(sigh[0].kind == .inhale)
        #expect(sigh[1].kind == .topUpInhale)
        #expect(sigh[2].kind == .exhale)
        #expect(sigh[2].durationSeconds > sigh[0].durationSeconds)

        let resonant = BreathingPattern.resonant46.steps
        #expect(resonant.count == 2)
        #expect(resonant[0].durationSeconds == 4.0)
        #expect(resonant[1].durationSeconds == 6.0)

        let noOp = NoOpSleepAudioGuide()
        noOp.startPacer(pattern: .physiologicalSigh, volume: 0.4)
        #expect(noOp.isPacerPlaying == true)
        noOp.stopPacer()
        #expect(noOp.isPacerPlaying == false)

        #expect(LocalSleepAudioValidator.isSupportedExtension(URL(fileURLWithPath: "/tmp/nsdr.mp3")))
        #expect(LocalSleepAudioValidator.isSupportedExtension(URL(fileURLWithPath: "/tmp/pink.m4a")))
        #expect(LocalSleepAudioValidator.isSupportedExtension(URL(fileURLWithPath: "/tmp/rain.wav")))
        #expect(!LocalSleepAudioValidator.isSupportedExtension(URL(fileURLWithPath: "/tmp/script.sh")))
    }
}

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
