import AppKit
import Foundation

/// Loads custom SVG symbols from bundle/search directories with template rendering,
/// falling back to system SF Symbols when custom assets are unavailable.
public struct CustomSymbolLoader: Sendable {
    public let searchDirectories: [URL]

    public init(bundle: Bundle = .main, searchDirectories: [URL] = []) {
        var resolved = searchDirectories
        if let resourceURL = bundle.resourceURL {
            resolved.append(resourceURL.appendingPathComponent("CustomSymbols", isDirectory: true))
            resolved.append(resourceURL)
        }
        self.searchDirectories = resolved
    }

    public func resolveSVGURL(named name: String, fileManager: FileManager = .default) -> URL? {
        let filename = name.hasSuffix(".svg") ? name : "\(name).svg"
        for directory in searchDirectories {
            let candidate = directory.appendingPathComponent(filename, isDirectory: false)
            if fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    public func loadSymbol(
        named name: String,
        fallbackSystemSymbol: String? = nil,
        accessibilityDescription: String? = nil,
        pointSize: CGFloat? = nil
    ) -> NSImage? {
        if let svgURL = resolveSVGURL(named: name),
           let image = NSImage(contentsOf: svgURL) {
            image.isTemplate = true
            image.accessibilityDescription = accessibilityDescription ?? name
            if let pointSize {
                image.size = NSSize(width: pointSize, height: pointSize)
            }
            return image
        }

        let sfName = fallbackSystemSymbol ?? name
        guard var sfImage = NSImage(systemSymbolName: sfName, accessibilityDescription: accessibilityDescription) else {
            return nil
        }

        if let pointSize {
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
            if let configured = sfImage.withSymbolConfiguration(config) {
                sfImage = configured
            }
        }
        sfImage.isTemplate = true
        return sfImage
    }
}
