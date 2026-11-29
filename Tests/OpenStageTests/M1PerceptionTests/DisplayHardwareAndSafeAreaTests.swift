@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import IOKit.graphics
import Testing

@Suite("M1 Display Hardware Fingerprinting & Safe Area Geometry")
struct DisplayHardwareAndSafeAreaTests {
    @Test("DisplayHardwareSerialReader parses IODisplayConnect payloads and rejects mismatched vendor/model")
    func ioDisplayDictionaryParsing() {
        let payload: [String: Any] = [
            kDisplayVendorID: 0x10AC,
            kDisplayProductID: 0x436A,
            kDisplaySerialNumber: 876_032_853,
            kDisplaySerialString: "  CN0ABC12345  "
        ]

        let serial = LiveDisplayHardwareSerialReader.extractSerial(
            fromIODisplayInfo: payload,
            targetVendor: 0x10AC,
            targetModel: 0x436A,
            targetNumericSerial: 876_032_853
        )
        #expect(serial == "CN0ABC12345")

        let wrongVendor = LiveDisplayHardwareSerialReader.extractSerial(
            fromIODisplayInfo: payload,
            targetVendor: 0x05AC,
            targetModel: 0x436A,
            targetNumericSerial: nil
        )
        #expect(wrongVendor == nil)

        let numericOnlyPayload: [String: Any] = [
            kDisplayVendorID: 0x05AC,
            kDisplayProductID: 0xA032,
            kDisplaySerialNumber: 99887766
        ]
        let numeric = LiveDisplayHardwareSerialReader.extractSerial(
            fromIODisplayInfo: numericOnlyPayload,
            targetVendor: 0x05AC,
            targetModel: 0xA032,
            targetNumericSerial: 99887766
        )
        #expect(numeric == "99887766")
    }

    @Test("DisplayHardwareSerialReader parses Apple Silicon DisplayAttributes.ProductAttributes")
    func appleSiliconPropertiesParsing() {
        let properties: [String: Any] = [
            "DisplayAttributes": [
                "ProductAttributes": [
                    "LegacyManufacturerID": 0x0610,
                    "ProductID": 0xA050,
                    "AlphanumericSerialNumber": "  FMX12345678  ",
                    "SerialNumber": 424242
                ]
            ]
        ]

        let alpha = LiveDisplayHardwareSerialReader.extractSerial(
            fromAppleSiliconProperties: properties,
            targetVendor: 0x0610,
            targetModel: 0xA050
        )
        #expect(alpha == "FMX12345678")

        let mismatch = LiveDisplayHardwareSerialReader.extractSerial(
            fromAppleSiliconProperties: properties,
            targetVendor: 0x10AC,
            targetModel: 0xA050
        )
        #expect(mismatch == nil)

        let wrongNumericSerial = LiveDisplayHardwareSerialReader.extractSerial(
            fromAppleSiliconProperties: properties,
            targetVendor: 0x0610,
            targetModel: 0xA050,
            targetNumericSerial: 999999
        )
        #expect(wrongNumericSerial == nil)

        let matchedNumericSerial = LiveDisplayHardwareSerialReader.extractSerial(
            fromAppleSiliconProperties: properties,
            targetVendor: 0x0610,
            targetModel: 0xA050,
            targetNumericSerial: 424242
        )
        #expect(matchedNumericSerial == "FMX12345678")
    }

    @Test("SafeAreaCalculator AppKit <-> CG coordinate conversion is an exact involution across multi-display positions")
    func coordinateFlippingInvolution() {
        let primaryHeight: CGFloat = 1440
        let rects: [CGRect] = [
            CGRect(x: 0, y: 0, width: 2560, height: 1440),          // Primary
            CGRect(x: 2560, y: 200, width: 1920, height: 1080),      // Right, offset
            CGRect(x: -1728, y: 0, width: 1728, height: 1117),       // Left, shorter
            CGRect(x: 320, y: 1440, width: 1920, height: 1080),      // Above primary -> negative cgY (-1080)
            CGRect(x: 320, y: -1080, width: 1920, height: 1080)      // Below primary -> cgY = 1440
        ]

        for appKitRect in rects {
            let cgRect = SafeAreaCalculator.toCGCoordinates(appKitRect, primaryDisplayHeight: primaryHeight)
            let roundTripped = SafeAreaCalculator.toAppKitCoordinates(cgRect, primaryDisplayHeight: primaryHeight)
            #expect(roundTripped == appKitRect)
        }

        let aboveCG = SafeAreaCalculator.toCGCoordinates(rects[3], primaryDisplayHeight: primaryHeight)
        #expect(aboveCG == CGRect(x: 320, y: -1080, width: 1920, height: 1080))

        let belowCG = SafeAreaCalculator.toCGCoordinates(rects[4], primaryDisplayHeight: primaryHeight)
        #expect(belowCG == CGRect(x: 320, y: 1440, width: 1920, height: 1080))
    }

    @Test("SafeAreaCalculator computes MenuBar, Dock (bottom/left/right), and outer spacing insets accurately")
    func safeAreaMenuBarDockAndInsets() {
        // Primary 2560x1440 with 30pt menu bar at top and 70pt dock at bottom.
        let safe = SafeAreaCalculator.compute(
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 70, width: 2560, height: 1340),
            primaryDisplayHeight: 1440,
            spacing: DisplaySpacingRule(
                outerInsets: DisplayEdgeInsets(top: 10, left: 12, bottom: 14, right: 16),
                innerGap: 8
            )
        )

        #expect(safe.menuBarHeight == 30)
        #expect(safe.dockInsets == DisplayEdgeInsets(top: 0, left: 0, bottom: 70, right: 0))
        #expect(safe.cgFrame == CGRect(x: 0, y: 0, width: 2560, height: 1440))
        #expect(safe.cgVisibleFrame == CGRect(x: 0, y: 30, width: 2560, height: 1340))
        #expect(safe.cgSafeArea == CGRect(x: 12, y: 40, width: 2532, height: 1316))
        #expect(safe.appKitSafeArea == CGRect(x: 12, y: 84, width: 2532, height: 1316))

        // Excessive insets clamp cleanly to non-negative zero size inside visibleFrame.
        let extreme = SafeAreaCalculator.compute(
            appKitFrame: CGRect(x: 0, y: 0, width: 400, height: 300),
            appKitVisibleFrame: CGRect(x: 50, y: 0, width: 350, height: 270),
            primaryDisplayHeight: 300,
            spacing: DisplaySpacingRule(outerInsets: .uniform(500), innerGap: 0)
        )
        #expect(extreme.dockInsets.left == 50)
        #expect(extreme.menuBarHeight == 30)
        #expect(extreme.cgSafeArea.width == 0)
        #expect(extreme.cgSafeArea.height == 0)
        #expect(extreme.cgSafeArea.minX <= extreme.cgVisibleFrame.maxX)
        #expect(extreme.cgSafeArea.minY <= extreme.cgVisibleFrame.maxY)
    }

    @Test("SafeAreaCalculator falls back to appKitFrame when clamped visible frame is null or empty")
    func safeAreaFallbackForNullAndEmptyVisibleFrame() {
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 900)

        // Edge-touching zero-width visibleFrame: intersection is non-null but empty!
        let emptyIntersection = SafeAreaCalculator.compute(
            appKitFrame: frame,
            appKitVisibleFrame: CGRect(x: 1600, y: 0, width: 200, height: 900),
            primaryDisplayHeight: 900
        )
        #expect(emptyIntersection.appKitVisibleFrame == frame)
        #expect(emptyIntersection.cgVisibleFrame == CGRect(x: 0, y: 0, width: 1600, height: 900))
        #expect(emptyIntersection.cgSafeArea == CGRect(x: 0, y: 0, width: 1600, height: 900))

        // Completely disjoint visibleFrame: intersection is null.
        let disjointIntersection = SafeAreaCalculator.compute(
            appKitFrame: frame,
            appKitVisibleFrame: CGRect(x: 5000, y: 0, width: 1000, height: 900),
            primaryDisplayHeight: 900
        )
        #expect(disjointIntersection.appKitVisibleFrame == frame)
        #expect(disjointIntersection.cgSafeArea == CGRect(x: 0, y: 0, width: 1600, height: 900))
    }
}
