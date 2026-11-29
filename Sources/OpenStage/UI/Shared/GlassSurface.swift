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
        case .neutral: return .secondary
        case .info: return .accentColor
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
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
    @State private var isHovered = false

    public var cornerRadius: CGFloat
    public var padding: CGFloat
    public var tint: Color?
    public var isSelected: Bool
    public var isInteractive: Bool

    public init(
        cornerRadius: CGFloat = 14,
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
        let activeTint = tint ?? .accentColor
        let fillColor: Color = {
            if isSelected {
                return activeTint.opacity(colorScheme == .dark ? 0.22 : 0.14)
            }
            if isInteractive && isHovered {
                return Color.primary.opacity(colorScheme == .dark ? 0.085 : 0.065)
            }
            return Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.04)
        }()
        let borderColor: Color = {
            if isSelected {
                return activeTint.opacity(0.65)
            }
            if isInteractive && isHovered {
                return Color.primary.opacity(colorScheme == .dark ? 0.20 : 0.16)
            }
            return Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09)
        }()
        let innerHighlight = Color.white.opacity(colorScheme == .dark ? 0.08 : 0.45)

        content
            .padding(padding)
            .background(
                ZStack {
                    shape.fill(fillColor)
                    if let tint, !isSelected {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.08 : 0.06))
                    }
                    shape
                        .strokeBorder(innerHighlight, lineWidth: 0.75)
                        .padding(0.75)
                    shape.strokeBorder(borderColor, lineWidth: 0.75)
                }
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06),
                radius: isInteractive && isHovered ? 8 : 4,
                x: 0,
                y: isInteractive && isHovered ? 3 : 1
            )
            .contentShape(shape)
            .animation(.easeOut(duration: 0.16), value: isHovered)
            .animation(.easeOut(duration: 0.16), value: isSelected)
            .onHover { hovering in
                guard isInteractive else { return }
                isHovered = hovering
            }
    }
}

public extension View {
    func glassCard(
        cornerRadius: CGFloat = 14,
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
        cornerRadius: CGFloat = 14,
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
    public var tone: GlassSurfaceTone
    public var iconName: String?
    public var message: String
    public var cornerRadius: CGFloat
    private let trailing: () -> TrailingContent

    public init(
        tone: GlassSurfaceTone = .info,
        iconName: String? = nil,
        message: String,
        cornerRadius: CGFloat = 11,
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
        HStack(spacing: 10) {
            Image(systemName: iconName ?? tone.defaultSymbolName)
                .foregroundStyle(tone.tintColor)
                .imageScale(.medium)
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            ZStack {
                shape.fill(tone.tintColor.opacity(0.12))
                shape.strokeBorder(tone.tintColor.opacity(0.30), lineWidth: 0.75)
            }
        )
    }
}

public extension GlassBanner where TrailingContent == EmptyView {
    init(
        tone: GlassSurfaceTone = .info,
        iconName: String? = nil,
        message: String,
        cornerRadius: CGFloat = 11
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

/// Crisp capsule badge with subtle hairline stroke for status/tag pills.
public struct GlassStatusBadge: View {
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
        Text(text)
            .font((compact ? Font.caption2 : Font.caption).weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, compact ? 7 : 10)
            .padding(.vertical, compact ? 2.5 : 4)
            .foregroundStyle(tone == .neutral ? Color.secondary : tone.tintColor)
            .background(
                Capsule(style: .continuous)
                    .fill(tone.tintColor.opacity(0.15))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(tone.tintColor.opacity(0.30), lineWidth: 0.75)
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
            let appImage = MainActor.assumeIsolatedIfPossible { NSApp?.applicationIconImage }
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
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.92), Color.accentColor.opacity(0.68)],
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
