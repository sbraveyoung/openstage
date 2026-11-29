import Darwin
import Foundation

public enum DurableFileError: Error, Sendable, Equatable, LocalizedError {
    case openFailed(path: String, errno: Int32)
    case writeFailed(path: String, errno: Int32)
    case syncFailed(path: String, errno: Int32)
    case renameFailed(from: String, to: String, errno: Int32)
    case quarantineFailed(from: String, to: String, underlying: String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(path, code):
            return "Failed to open \(path) (errno \(code): \(String(cString: strerror(code))))."
        case let .writeFailed(path, code):
            return "Failed to write \(path) (errno \(code): \(String(cString: strerror(code))))."
        case let .syncFailed(path, code):
            return "Failed to fsync \(path) (errno \(code): \(String(cString: strerror(code))))."
        case let .renameFailed(from, to, code):
            return "Failed to atomically rename \(from) -> \(to) (errno \(code): \(String(cString: strerror(code))))."
        case let .quarantineFailed(from, to, underlying):
            return "Failed to quarantine corrupt file \(from) -> \(to): \(underlying)."
        }
    }
}

public enum DurableReadOutcome<T: Sendable>: Sendable {
    case loaded(T)
    case missing
    case quarantined(quarantineURL: URL, reason: String)
}

/// Crash-safe atomic file persistence using same-directory temp file, POSIX `fsync`/`F_FULLFSYNC`,
/// atomic `rename(2)`, directory `fsync`, and timestamped `.corrupt` quarantine on decode failure.
public struct DurableFile: Sendable {
    public let useFullFsync: Bool
    public let prettyPrinted: Bool

    public init(useFullFsync: Bool = true, prettyPrinted: Bool = true) {
        self.useFullFsync = useFullFsync
        self.prettyPrinted = prettyPrinted
    }

    public func writeAtomically<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = Self.makeEncoder(prettyPrinted: prettyPrinted)
        let data = try encoder.encode(value)
        try writeDataAtomically(data, to: url)
    }

    public func writeDataAtomically(_ data: Data, to url: URL) throws {
        let fileManager = FileManager.default
        let parentDir = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempURL = parentDir.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)", isDirectory: false)
        let tempPath = tempURL.path

        let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        if fd < 0 {
            throw DurableFileError.openFailed(path: tempPath, errno: Darwin.errno)
        }

        var cleanupTemp = true
        defer {
            if cleanupTemp {
                _ = Darwin.unlink(tempPath)
            }
        }

        do {
            try writeAllBytes(data, to: fd, path: tempPath)
            try syncFileDescriptor(fd, path: tempPath)
        } catch {
            _ = Darwin.close(fd)
            throw error
        }

        if Darwin.close(fd) != 0 {
            throw DurableFileError.syncFailed(path: tempPath, errno: Darwin.errno)
        }

        if Darwin.rename(tempPath, url.path) != 0 {
            throw DurableFileError.renameFailed(from: tempPath, to: url.path, errno: Darwin.errno)
        }

        cleanupTemp = false
        syncDirectoryBestEffort(parentDir)
    }

    public func readOrQuarantineCorrupt<T: Decodable & Sendable>(_ type: T.Type, from url: URL) throws -> T? {
        switch try readOrQuarantineCorruptWithOutcome(type, from: url) {
        case let .loaded(value):
            return value
        case .missing, .quarantined:
            return nil
        }
    }

    public func readOrQuarantineCorruptWithOutcome<T: Decodable & Sendable>(
        _ type: T.Type,
        from url: URL
    ) throws -> DurableReadOutcome<T> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missing
        }

        let data = try Data(contentsOf: url)
        let decoder = Self.makeDecoder()
        do {
            let decoded = try decoder.decode(T.self, from: data)
            return .loaded(decoded)
        } catch let decodingError as DecodingError {
            let quarantineURL = try quarantineCorruptFile(at: url)
            return .quarantined(quarantineURL: quarantineURL, reason: decodingError.localizedDescription)
        } catch {
            throw error
        }
    }

    public func readVersionedOrQuarantine<T: SchemaVersioned>(
        _ type: T.Type,
        from url: URL,
        migrate: ((Int, Data) throws -> T)? = nil
    ) throws -> T? {
        switch try readVersionedOrQuarantineWithOutcome(type, from: url, migrate: migrate) {
        case let .loaded(value):
            return value
        case .missing, .quarantined:
            return nil
        }
    }

    public func readVersionedOrQuarantineWithOutcome<T: SchemaVersioned>(
        _ type: T.Type,
        from url: URL,
        migrate: ((Int, Data) throws -> T)? = nil
    ) throws -> DurableReadOutcome<T> {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missing
        }

        let data = try Data(contentsOf: url)
        let decoder = Self.makeDecoder()

        let envelope: SchemaEnvelope
        do {
            envelope = try decoder.decode(SchemaEnvelope.self, from: data)
        } catch let decodingError as DecodingError {
            let quarantineURL = try quarantineCorruptFile(at: url)
            return .quarantined(quarantineURL: quarantineURL, reason: decodingError.localizedDescription)
        }

        let foundVersion = envelope.schemaVersion
        let currentVersion = T.currentSchemaVersion

        if foundVersion > currentVersion {
            throw SchemaError.unsupportedFutureVersion(found: foundVersion, maxSupported: currentVersion)
        }

        if foundVersion < currentVersion {
            guard let migrate else {
                throw SchemaError.legacyVersionRequiresMigration(found: foundVersion, current: currentVersion)
            }
            do {
                let migrated = try migrate(foundVersion, data)
                return .loaded(migrated)
            } catch let decodingError as DecodingError {
                let quarantineURL = try quarantineCorruptFile(at: url)
                return .quarantined(quarantineURL: quarantineURL, reason: decodingError.localizedDescription)
            }
        }

        do {
            let decoded = try decoder.decode(T.self, from: data)
            return .loaded(decoded)
        } catch let decodingError as DecodingError {
            let quarantineURL = try quarantineCorruptFile(at: url)
            return .quarantined(quarantineURL: quarantineURL, reason: decodingError.localizedDescription)
        }
    }

    private func writeAllBytes(_ data: Data, to fd: Int32, path: String) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let remaining = rawBuffer.count - totalWritten
                let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), remaining)
                if written < 0 {
                    if Darwin.errno == EINTR {
                        continue
                    }
                    throw DurableFileError.writeFailed(path: path, errno: Darwin.errno)
                }
                totalWritten += written
            }
        }
    }

    private func syncFileDescriptor(_ fd: Int32, path: String) throws {
        if Darwin.fsync(fd) != 0 {
            throw DurableFileError.syncFailed(path: path, errno: Darwin.errno)
        }
        if useFullFsync {
            if Darwin.fcntl(fd, F_FULLFSYNC) == -1 {
                let code = Darwin.errno
                if code != ENOTSUP && code != EINVAL {
                    throw DurableFileError.syncFailed(path: path, errno: code)
                }
            }
        }
    }

    private func syncDirectoryBestEffort(_ directoryURL: URL) {
        let dirFD = Darwin.open(directoryURL.path, O_RDONLY)
        guard dirFD >= 0 else { return }
        _ = Darwin.fsync(dirFD)
        _ = Darwin.close(dirFD)
    }

    private func quarantineCorruptFile(at url: URL) throws -> URL {
        let timestamp = Self.filenameTimestamp(Date())
        let shortID = String(UUID().uuidString.prefix(8))
        let quarantineURL = url.deletingLastPathComponent().appendingPathComponent(
            "\(url.lastPathComponent).\(timestamp)-\(shortID).corrupt",
            isDirectory: false
        )
        do {
            try FileManager.default.moveItem(at: url, to: quarantineURL)
            syncDirectoryBestEffort(url.deletingLastPathComponent())
            return quarantineURL
        } catch {
            throw DurableFileError.quarantineFailed(
                from: url.path,
                to: quarantineURL.path,
                underlying: error.localizedDescription
            )
        }
    }

    private static func makeEncoder(prettyPrinted: Bool) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        } else {
            encoder.outputFormatting = [.sortedKeys]
        }
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func filenameTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }
}
