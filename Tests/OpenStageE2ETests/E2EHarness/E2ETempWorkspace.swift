@testable import OpenStage
@testable import OpenStagePersistence
import Darwin
import Foundation
import os

/// Self-contained per-test filesystem and `UserDefaults` workspace.
///
/// Guarantees isolated `AppSupportPaths(rootURL:)`, isolated `UserDefaults(suiteName:)`,
/// short `sun_path`-safe socket cleanup, and recursive permission restoration before removal.
final class E2ETempWorkspace: @unchecked Sendable {
    let rootURL: URL
    let paths: AppSupportPaths
    let userDefaultsSuiteName: String
    let userDefaults: UserDefaults
    let durableFile: DurableFile

    private let cleanupLock = OSAllocatedUnfairLock<[URL]>(initialState: [])

    init(
        prefix: String = "os-e2e",
        createDirectories: Bool = true,
        useFullFsync: Bool = false,
        prettyPrinted: Bool = true
    ) {
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let baseTemp = FileManager.default.temporaryDirectory
        let root = baseTemp.appendingPathComponent("\(prefix)-\(shortID)", isDirectory: true)
        self.rootURL = root
        self.paths = AppSupportPaths(rootURL: root)
        self.userDefaultsSuiteName = "com.openstage.e2e.\(shortID)"
        self.userDefaults = UserDefaults(suiteName: userDefaultsSuiteName) ?? .standard
        self.durableFile = DurableFile(useFullFsync: useFullFsync, prettyPrinted: prettyPrinted)

        if createDirectories {
            try? paths.ensureDirectoriesExist()
        }
    }

    /// Resolves a `sun_path`-compliant socket URL and registers it for cleanup.
    func resolvedSingleInstanceSocketURL(preferred: URL? = nil) -> URL {
        let resolved = UnixSocketSingleInstanceTransport.resolvedSocketURL(
            preferred: preferred ?? paths.singleInstanceSocketURL
        )
        registerSocketForCleanup(resolved)
        return resolved
    }

    func registerSocketForCleanup(_ socketURL: URL) {
        cleanupLock.withLock { urls in
            if !urls.contains(socketURL) {
                urls.append(socketURL)
            }
        }
    }

    func readRawData(at url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    func writeRawData(_ data: Data, to url: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    func corruptFiles(in directory: URL? = nil, matchingFileNamePrefix prefix: String? = nil) throws -> [URL] {
        let targetDir = directory ?? rootURL
        let contents = try FileManager.default.contentsOfDirectory(
            at: targetDir,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        )
        return contents.filter { url in
            let name = url.lastPathComponent
            guard name.hasSuffix(".corrupt") else { return false }
            if let prefix {
                return name.hasPrefix(prefix)
            }
            return true
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func tempFiles(in directory: URL? = nil) throws -> [URL] {
        let targetDir = directory ?? rootURL
        let contents = try FileManager.default.contentsOfDirectory(
            at: targetDir,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        )
        return contents.filter { $0.lastPathComponent.contains(".tmp.") }
    }

    func makeDirectoryReadOnly(_ directoryURL: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o555)], ofItemAtPath: directoryURL.path)
    }

    func restoreWritablePermissions(under directoryURL: URL) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directoryURL.path) else { return }
        _ = Darwin.chmod(directoryURL.path, 0o755)

        if let enumerator = fileManager.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) {
            for case let itemURL as URL in enumerator {
                let isDir = (try? itemURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                _ = Darwin.chmod(itemURL.path, isDir ? 0o755 : 0o644)
            }
        }
    }

    func cleanup() {
        let sockets = cleanupLock.withLock { urls -> [URL] in
            let copy = urls
            urls.removeAll()
            return copy
        }
        for sockURL in sockets {
            _ = Darwin.unlink(sockURL.path)
        }
        _ = Darwin.unlink(paths.singleInstanceSocketURL.path)

        restoreWritablePermissions(under: rootURL)
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }
}
