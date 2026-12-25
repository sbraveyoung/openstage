import AppKit
import SwiftUI

// MARK: - Environment Propagation

private struct ForceVisualEffectFallbackKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    /// Propagates headless/compatibility `NSVisualEffectView` fallback across nested SwiftUI & AppKit-bridged controls.
    var openStageForceVisualEffectFallback: Bool {
        get { self[ForceVisualEffectFallbackKey.self] }
        set { self[ForceVisualEffectFallbackKey.self] = newValue }
    }
}

// MARK: - Inner Liquid Glass Card, Banner & Status Badge (No Double-Glass Nesting)

/// Semantic tone for `GlassBanner` and `GlassStatusBadge`.
public enum GlassSurfaceTone: Sendable, Equatable {
    case neutral
    case info
    case success
    case warning
    case error

    public var tintColor: Color {
        switch self {
        case .neutral: return ObsidianTheme.secondaryText(for: .dark)
        case .info, .success: return ObsidianTheme.primaryAccent(for: .dark)
        case .warning: return ObsidianTheme.warning(for: .dark)
        case .error: return ObsidianTheme.destructive(for: .dark)
        }
    }

    public func resolvedTint(for colorScheme: ColorScheme) -> Color {
        switch self {
        case .neutral: return ObsidianTheme.secondaryText(for: colorScheme)
        case .info, .success: return ObsidianTheme.primaryAccent(for: colorScheme)
        case .warning: return ObsidianTheme.warning(for: colorScheme)
        case .error: return ObsidianTheme.destructive(for: colorScheme)
        }
    }

    public var defaultSymbolName: String {
        switch self {
        case .neutral: return "circle.fill"
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }
}

/// Reusable inner card surface that sits cleanly over a root `SystemGlassBackground` / `LiquidGlassPanel`
/// without stacking a second `NSGlassEffectView`.
public struct GlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    public var cornerRadius: CGFloat
    public var padding: CGFloat
    public var tint: Color?
    public var isSelected: Bool
    public var isInteractive: Bool

    public init(
        cornerRadius: CGFloat = ObsidianTheme.cardCornerRadius,
        padding: CGFloat = 16,
        tint: Color? = nil,
        isSelected: Bool = false,
        isInteractive: Bool = false
    ) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.tint = tint
        self.isSelected = isSelected
        self.isInteractive = isInteractive
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let activeTint = tint ?? ObsidianTheme.primaryAccent(for: colorScheme)
        let baseFill = (isInteractive && isHovered && !isSelected)
            ? ObsidianTheme.elevatedBackground(for: colorScheme)
            : ObsidianTheme.cardBackground(for: colorScheme)
        let borderColor: Color = {
            if isSelected {
                return activeTint.opacity(0.85)
            }
            if isInteractive && isHovered {
                return ObsidianTheme.strongBorder(for: colorScheme)
            }
            return ObsidianTheme.border(for: colorScheme)
        }()
        let borderWidth: CGFloat = isSelected ? 1.25 : ObsidianTheme.borderWidth
        let transition = ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)

        content
            .padding(padding)
            .background(
                ZStack {
                    shape.fill(baseFill)
                    if isSelected {
                        shape.fill(activeTint.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    } else if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.08 : 0.06))
                    }
                    shape
                        .strokeBorder(ObsidianTheme.specularTop(for: colorScheme), lineWidth: 0.5)
                        .padding(0.5)
                    shape.strokeBorder(borderColor, lineWidth: borderWidth)
                }
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.06),
                radius: isInteractive && isHovered ? 4 : 2,
                x: 0,
                y: 1
            )
            .contentShape(shape)
            .animation(transition, value: isHovered)
            .animation(transition, value: isSelected)
            .onHover { hovering in
                guard isInteractive else { return }
                isHovered = hovering
            }
    }
}

public extension View {
    func glassCard(
        cornerRadius: CGFloat = ObsidianTheme.cardCornerRadius,
        padding: CGFloat = 16,
        tint: Color? = nil,
        isSelected: Bool = false,
        isInteractive: Bool = false
    ) -> some View {
        modifier(
            GlassCardModifier(
                cornerRadius: cornerRadius,
                padding: padding,
                tint: tint,
                isSelected: isSelected,
                isInteractive: isInteractive
            )
        )
    }
}

/// Container card view wrapping content with `GlassCardModifier`.
public struct GlassCard<Content: View>: View {
    public var cornerRadius: CGFloat
    public var padding: CGFloat
    public var tint: Color?
    public var isSelected: Bool
    public var isInteractive: Bool
    private let content: () -> Content

    public init(
        cornerRadius: CGFloat = ObsidianTheme.cardCornerRadius,
        padding: CGFloat = 16,
        tint: Color? = nil,
        isSelected: Bool = false,
        isInteractive: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.tint = tint
        self.isSelected = isSelected
        self.isInteractive = isInteractive
        self.content = content
    }

    public var body: some View {
        content()
            .glassCard(
                cornerRadius: cornerRadius,
                padding: padding,
                tint: tint,
                isSelected: isSelected,
                isInteractive: isInteractive
            )
    }
}

/// Subtle translucent feedback/status banner for Onboarding, Settings, and overlays.
public struct GlassBanner<TrailingContent: View>: View {
    @Environment(\.colorScheme) private var colorScheme

    public var tone: GlassSurfaceTone
    public var iconName: String?
    public var message: String
    public var cornerRadius: CGFloat
    private let trailing: () -> TrailingContent

    public init(
        tone: GlassSurfaceTone = .info,
        iconName: String? = nil,
        message: String,
        cornerRadius: CGFloat = ObsidianTheme.cardCornerRadius,
        @ViewBuilder trailing: @escaping () -> TrailingContent
    ) {
        self.tone = tone
        self.iconName = iconName
        self.message = message
        self.cornerRadius = cornerRadius
        self.trailing = trailing
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let toneColor = tone.resolvedTint(for: colorScheme)
        let iconColor = (tone == .info || tone == .success)
            ? ObsidianTheme.accentText(for: colorScheme)
            : toneColor

        HStack(spacing: 10) {
            Image(systemName: iconName ?? tone.defaultSymbolName)
                .foregroundStyle(iconColor)
                .imageScale(.medium)
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .background(
            ZStack {
                shape.fill(ObsidianTheme.cardBackground(for: colorScheme))
                shape.fill(toneColor.opacity(colorScheme == .dark ? 0.14 : 0.09))
                shape.strokeBorder(toneColor.opacity(0.45), lineWidth: ObsidianTheme.borderWidth)
            }
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(toneColor)
                .frame(width: 3)
        }
        .clipShape(shape)
    }
}

public extension GlassBanner where TrailingContent == EmptyView {
    init(
        tone: GlassSurfaceTone = .info,
        iconName: String? = nil,
        message: String,
        cornerRadius: CGFloat = ObsidianTheme.cardCornerRadius
    ) {
        self.init(
            tone: tone,
            iconName: iconName,
            message: message,
            cornerRadius: cornerRadius,
            trailing: { EmptyView() }
        )
    }
}

/// Crisp machined badge with `4pt` corners and monospace digits for status/tag pills.
public struct GlassStatusBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    public var text: String
    public var tone: GlassSurfaceTone
    public var compact: Bool

    public init(
        _ text: String,
        tone: GlassSurfaceTone = .neutral,
        compact: Bool = false
    ) {
        self.text = text
        self.tone = tone
        self.compact = compact
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
        let toneColor = tone.resolvedTint(for: colorScheme)
        let textColor: Color = {
            switch tone {
            case .neutral:
                return ObsidianTheme.secondaryText(for: colorScheme)
            case .info, .success:
                return ObsidianTheme.accentText(for: colorScheme)
            case .warning:
                return ObsidianTheme.warningBadgeText(for: colorScheme)
            case .error:
                return toneColor
            }
        }()
        let fillColor: Color = tone == .neutral
            ? ObsidianTheme.wellBackground(for: colorScheme)
            : toneColor.opacity(colorScheme == .dark ? 0.18 : 0.12)
        let strokeColor: Color = tone == .neutral
            ? ObsidianTheme.border(for: colorScheme)
            : toneColor.opacity(0.55)

        Text(text)
            .font((compact ? Font.caption2 : Font.caption).weight(.semibold).monospaced())
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, compact ? 2.5 : 3.5)
            .foregroundStyle(textColor)
            .background(
                shape
                    .fill(fillColor)
                    .overlay(
                        shape.strokeBorder(strokeColor, lineWidth: ObsidianTheme.borderWidth)
                    )
            )
    }
}

// MARK: - App Icon Loader & Squircle View

/// Resolves `AppIcon.icns` from explicit search directories, active `.app` bundle resources,
/// `NSApp?.applicationIconImage`, or source-tree `Resources/AppIcon.icns`.
public enum AppIconLoader: Sendable {
    public static func loadAppIcon(
        bundle: Bundle = .main,
        searchDirectories: [URL] = [],
        allowSourceTreeFallback: Bool = true,
        filePath: StaticString = #filePath
    ) -> NSImage? {
        let fm = FileManager.default

        for dir in searchDirectories {
            let direct = dir.appendingPathComponent("AppIcon.icns", isDirectory: false)
            if fm.fileExists(atPath: direct.path), let image = NSImage(contentsOf: direct) {
                return image
            }
            let nested = dir.appendingPathComponent("Resources/AppIcon.icns", isDirectory: false)
            if fm.fileExists(atPath: nested.path), let image = NSImage(contentsOf: nested) {
                return image
            }
        }

        if let bundledURL = bundle.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: bundledURL) {
            return image
        }

        if bundle.bundleURL.pathExtension == "app" {
            let appImage = MainActor.assumeIsolatedIfPossible {
                SendableNSImageBox(image: NSApp?.applicationIconImage)
            }.image
            if let appImage, appImage.isValid {
                return appImage
            }
        }

        if allowSourceTreeFallback {
            var cursor = URL(fileURLWithPath: "\(filePath)").deletingLastPathComponent()
            for _ in 0..<8 {
                let candidate = cursor.appendingPathComponent("Resources/AppIcon.icns", isDirectory: false)
                if fm.fileExists(atPath: candidate.path), let image = NSImage(contentsOf: candidate) {
                    return image
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
        }

        return nil
    }
}

private struct SendableNSImageBox: @unchecked Sendable {
    let image: NSImage?
}

private extension MainActor {
    static func assumeIsolatedIfPossible<T: Sendable>(_ operation: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(operation)
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated(operation)
        }
    }
}

/// Renders the OpenStage app icon (`AppIcon.icns`) with a crisp squircle SF Symbol fallback in headless/test hosts.
public struct OpenStageAppIconView: View {
    @Environment(\.colorScheme) private var colorScheme
    public var size: CGFloat
    public var searchDirectories: [URL]
    public var allowSourceTreeFallback: Bool

    public init(
        size: CGFloat = 40,
        searchDirectories: [URL] = [],
        allowSourceTreeFallback: Bool = true
    ) {
        self.size = size
        self.searchDirectories = searchDirectories
        self.allowSourceTreeFallback = allowSourceTreeFallback
    }

    public var body: some View {
        let cornerRadius = max(6, size * 0.225)
        if let icon = AppIconLoader.loadAppIcon(
            searchDirectories: searchDirectories,
            allowSourceTreeFallback: allowSourceTreeFallback
        ) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .shadow(color: .black.opacity(0.16), radius: size * 0.1, x: 0, y: size * 0.04)
        } else {
            let accent = ObsidianTheme.primaryAccent(for: colorScheme)
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.92), accent.opacity(0.68)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75)
                    )
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.16), radius: size * 0.1, x: 0, y: size * 0.04)
        }
    }
}
