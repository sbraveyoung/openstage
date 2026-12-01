import Darwin
import Foundation
import os

public enum OpenStageLogPrivacy: Sendable {
    case `public`
    case `private`
    case sensitive
    case auto
}

public struct OpenStageLogMessage: ExpressibleByStringInterpolation, ExpressibleByStringLiteral, Sendable {
    public struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var buffer = ""

        public init(literalCapacity: Int, interpolationCount: Int) {
            buffer.reserveCapacity(literalCapacity + interpolationCount * 8)
        }

        public mutating func appendLiteral(_ literal: String) {
            buffer.append(literal)
        }

        public mutating func appendInterpolation<T>(_ value: T, privacy: OpenStageLogPrivacy = .auto) {
            switch privacy {
            case .sensitive:
                buffer.append("[REDACTED]")
            case .public, .private, .auto:
                buffer.append(String(describing: value))
            }
        }
    }

    public let rawText: String

    public init(stringLiteral value: String) {
        self.rawText = value
    }

    public init(stringInterpolation: StringInterpolation) {
        self.rawText = stringInterpolation.buffer
    }

    public init(plain text: String) {
        self.rawText = text
    }
}

/// Thread-safe redactor stripping excluded-app window titles, API keys, and Bearer/auth tokens
/// before diagnostic lines are written to disk or forwarded to OSLog.
public final class DiagnosticLogRedactor: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[String]>(initialState: [])

    private static let bearerRegex = try? NSRegularExpression(
        pattern: #"(?i)\bBearer\s+[A-Za-z0-9._~+/-]+=*"#
    )
    private static let secretKeyTokenRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_-])(?:sk-(?:ant-)?[A-Za-z0-9_-]{8,}|AIza[A-Za-z0-9_-]{20,}|gsk_[A-Za-z0-9]{16,}|hf_[A-Za-z0-9]{16,}|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"#
    )
    private static let sensitiveHeaderOrFieldRegex = try? NSRegularExpression(
        pattern: #"(?i)\b(x-api-key|api[_-]?key|authorization|password|secret|access[_-]?token|refresh[_-]?token)\b(\s*[:=]\s*["']?)([^\s"',;}\]]+)(["']?)"#
    )

    public init() {}

    public func updateExcludedWindowTitles(_ titles: Set<String>) {
        let normalized = Array(
            Set(
                titles
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { title in
                        if title.count >= 3 { return true }
                        return title.count >= 2 && title.unicodeScalars.contains(where: { !$0.isASCII })
                    }
            )
        ).sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs < rhs
        }
        lock.withLock { $0 = normalized }
    }

    public func currentExcludedWindowTitles() -> [String] {
        lock.withLock { $0 }
    }

    public func redact(_ input: String) -> String {
        var text = input
        let titles = lock.withLock { $0 }
        for title in titles where text.contains(title) {
            text = text.replacingOccurrences(of: title, with: "[REDACTED_TITLE]")
        }
        if let bearerRegex = Self.bearerRegex {
            let range = NSRange(text.startIndex..., in: text)
            text = bearerRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "Bearer [REDACTED]")
        }
        if let secretKeyTokenRegex = Self.secretKeyTokenRegex {
            let range = NSRange(text.startIndex..., in: text)
            text = secretKeyTokenRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "[REDACTED_KEY]")
        }
        if let sensitiveRegex = Self.sensitiveHeaderOrFieldRegex {
            let range = NSRange(text.startIndex..., in: text)
            text = sensitiveRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1$2[REDACTED]$4")
        }
        return text
    }
}

/// 10 MB rolling diagnostic file logger (`OpenStage.log` + `.1` rotated archive) with redaction.
public final class RollingDiagnosticFileLogger: @unchecked Sendable {
    public static let defaultMaxTotalBytes: UInt64 = 10 * 1024 * 1024

    public let directoryURL: URL
    public let fileName: String
    public let maxTotalBytes: UInt64
    public let redactor: DiagnosticLogRedactor

    private let writeQueue: DispatchQueue
    private let lock = OSAllocatedUnfairLock<Void>(initialState: ())
    private let isoFormatter: ISO8601DateFormatter
    private var cachedHandle: FileHandle?
    private var cachedFileInode: UInt64?

    public var activeFileURL: URL {
        directoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    public var rotatedFileURL: URL {
        directoryURL.appendingPathComponent("\(fileName).1", isDirectory: false)
    }

    public static func defaultDirectoryURL() -> URL {
        if let libraryURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first {
            return libraryURL.appendingPathComponent("Logs/OpenStage", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/OpenStage", isDirectory: true)
    }

    public init(
        directoryURL: URL = RollingDiagnosticFileLogger.defaultDirectoryURL(),
        fileName: String = "OpenStage.log",
        maxTotalBytes: UInt64 = RollingDiagnosticFileLogger.defaultMaxTotalBytes,
        redactor: DiagnosticLogRedactor = DiagnosticLogRedactor()
    ) {
        self.directoryURL = directoryURL
        self.fileName = fileName
        self.maxTotalBytes = max(1024, maxTotalBytes)
        self.redactor = redactor
        self.writeQueue = DispatchQueue(label: "com.openstage.logging.rolling", qos: .utility)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.isoFormatter = formatter
    }

    deinit {
        try? cachedHandle?.close()
        cachedHandle = nil
        cachedFileInode = nil
    }

    public func append(level: String, category: String, message: String) {
        let redacted = redactor.redact(message)
        appendPreRedacted(level: level, category: category, sanitizedMessage: redacted)
    }

    internal func appendPreRedacted(level: String, category: String, sanitizedMessage: String) {
        let sanitized = sanitizedMessage
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        let timestamp = lock.withLock { _ in isoFormatter.string(from: Date()) }
        let line = "\(timestamp) [\(level)] [\(category)] \(sanitized)\n"
        guard let data = line.data(using: .utf8) else { return }

        writeQueue.async { [weak self] in
            self?.writeDataSync(data)
        }
    }

    public func ensureLogFileExists() {
        writeQueue.sync {
            ensureDirectoryAndActiveFile()
        }
    }

    public func flush() {
        writeQueue.sync {
            ensureDirectoryAndActiveFile()
            try? cachedHandle?.synchronize()
        }
    }

    private func closeCachedHandle() {
        try? cachedHandle?.close()
        cachedHandle = nil
        cachedFileInode = nil
    }

    private func ensureDirectoryAndActiveFile() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try? fm.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        if !fm.fileExists(atPath: activeFileURL.path) {
            closeCachedHandle()
            fm.createFile(
                atPath: activeFileURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        } else {
            _ = Darwin.chmod(activeFileURL.path, 0o600)
        }
    }

    private func writeDataSync(_ data: Data) {
        let fm = FileManager.default
        ensureDirectoryAndActiveFile()

        let maxActiveBytes = max(512, maxTotalBytes / 2)
        let incomingSize = UInt64(data.count)
        let meta = Self.fileMetadata(at: activeFileURL, fileManager: fm)

        if meta.size > 0 && meta.size + incomingSize > maxActiveBytes {
            closeCachedHandle()
            if fm.fileExists(atPath: rotatedFileURL.path) {
                try? fm.removeItem(at: rotatedFileURL)
            }
            try? fm.moveItem(at: activeFileURL, to: rotatedFileURL)
            fm.createFile(
                atPath: activeFileURL.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        }

        if incomingSize > maxActiveBytes {
            closeCachedHandle()
            let suffix = data.suffix(Int(maxActiveBytes))
            try? suffix.write(to: activeFileURL, options: .atomic)
            _ = Darwin.chmod(activeFileURL.path, 0o600)
            return
        }

        let currentInode = Self.fileMetadata(at: activeFileURL, fileManager: fm).inode
        if cachedHandle == nil || currentInode == nil || cachedFileInode != currentInode {
            closeCachedHandle()
            if let opened = try? FileHandle(forWritingTo: activeFileURL) {
                _ = try? opened.seekToEnd()
                cachedHandle = opened
                cachedFileInode = currentInode
            }
        }

        if let handle = cachedHandle {
            do {
                try handle.write(contentsOf: data)
            } catch {
                closeCachedHandle()
                if let reopened = try? FileHandle(forWritingTo: activeFileURL) {
                    _ = try? reopened.seekToEnd()
                    cachedHandle = reopened
                    cachedFileInode = Self.fileMetadata(at: activeFileURL, fileManager: fm).inode
                    try? reopened.write(contentsOf: data)
                }
            }
        }
    }

    private static func fileMetadata(at url: URL, fileManager: FileManager) -> (size: UInt64, inode: UInt64?) {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path) else {
            return (0, nil)
        }
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        return (size, inode)
    }
}

/// Structured logger writing simultaneously to Apple `os.Logger` and `RollingDiagnosticFileLogger`.
public struct OpenStageLogger: Sendable {
    public let category: String
    private let osLogger: os.Logger
    private let fileLogger: RollingDiagnosticFileLogger

    public init(subsystem: String, category: String, fileLogger: RollingDiagnosticFileLogger) {
        self.category = category
        self.osLogger = os.Logger(subsystem: subsystem, category: category)
        self.fileLogger = fileLogger
    }

    public func debug(_ message: OpenStageLogMessage) {
        let redacted = fileLogger.redactor.redact(message.rawText)
        osLogger.debug("\(redacted, privacy: .public)")
        #if DEBUG
        fileLogger.appendPreRedacted(level: "DEBUG", category: category, sanitizedMessage: redacted)
        #else
        if ProcessInfo.processInfo.environment["OPENSTAGE_DEBUG_LOG"] == "1" {
            fileLogger.appendPreRedacted(level: "DEBUG", category: category, sanitizedMessage: redacted)
        }
        #endif
    }

    public func info(_ message: OpenStageLogMessage) {
        let redacted = fileLogger.redactor.redact(message.rawText)
        osLogger.info("\(redacted, privacy: .public)")
        fileLogger.appendPreRedacted(level: "INFO", category: category, sanitizedMessage: redacted)
    }

    public func notice(_ message: OpenStageLogMessage) {
        let redacted = fileLogger.redactor.redact(message.rawText)
        osLogger.notice("\(redacted, privacy: .public)")
        fileLogger.appendPreRedacted(level: "NOTICE", category: category, sanitizedMessage: redacted)
    }

    public func warning(_ message: OpenStageLogMessage) {
        let redacted = fileLogger.redactor.redact(message.rawText)
        osLogger.warning("\(redacted, privacy: .public)")
        fileLogger.appendPreRedacted(level: "WARN", category: category, sanitizedMessage: redacted)
    }

    public func error(_ message: OpenStageLogMessage) {
        let redacted = fileLogger.redactor.redact(message.rawText)
        osLogger.error("\(redacted, privacy: .public)")
        fileLogger.appendPreRedacted(level: "ERROR", category: category, sanitizedMessage: redacted)
    }

    public func fault(_ message: OpenStageLogMessage) {
        let redacted = fileLogger.redactor.redact(message.rawText)
        osLogger.fault("\(redacted, privacy: .public)")
        fileLogger.appendPreRedacted(level: "FAULT", category: category, sanitizedMessage: redacted)
    }
}

/// Centralized structured `os.Logger` + 10 MB rolling diagnostic log categories for OpenStage.
public enum OpenStageLog {
    public static let subsystem = "com.openstage.macos"
    public static let redactor = DiagnosticLogRedactor()
    public static let fileLogger = RollingDiagnosticFileLogger(redactor: redactor)

    public static let app = OpenStageLogger(subsystem: subsystem, category: "app", fileLogger: fileLogger)
    public static let permissions = OpenStageLogger(subsystem: subsystem, category: "permissions", fileLogger: fileLogger)
    public static let accessibility = OpenStageLogger(subsystem: subsystem, category: "accessibility", fileLogger: fileLogger)
    public static let skylight = OpenStageLogger(subsystem: subsystem, category: "skylight", fileLogger: fileLogger)
    public static let display = OpenStageLogger(subsystem: subsystem, category: "display", fileLogger: fileLogger)
    public static let input = OpenStageLogger(subsystem: subsystem, category: "input", fileLogger: fileLogger)
    public static let capture = OpenStageLogger(subsystem: subsystem, category: "capture", fileLogger: fileLogger)
    public static let stage = OpenStageLogger(subsystem: subsystem, category: "stage", fileLogger: fileLogger)
    public static let layout = OpenStageLogger(subsystem: subsystem, category: "layout", fileLogger: fileLogger)
    public static let persistence = OpenStageLogger(subsystem: subsystem, category: "persistence", fileLogger: fileLogger)
    public static let continuity = OpenStageLogger(subsystem: subsystem, category: "continuity", fileLogger: fileLogger)
    public static let actions = OpenStageLogger(subsystem: subsystem, category: "actions", fileLogger: fileLogger)
    public static let ai = OpenStageLogger(subsystem: subsystem, category: "ai", fileLogger: fileLogger)
    public static let ui = OpenStageLogger(subsystem: subsystem, category: "ui", fileLogger: fileLogger)

    public static var diagnosticLogFileURL: URL {
        fileLogger.activeFileURL
    }

    public static func logger(for category: String) -> OpenStageLogger {
        OpenStageLogger(subsystem: subsystem, category: category, fileLogger: fileLogger)
    }

    public static func updateExcludedWindowTitles(_ titles: Set<String>) {
        redactor.updateExcludedWindowTitles(titles)
    }

    public static func flushDiagnosticLog() {
        fileLogger.flush()
    }
}
