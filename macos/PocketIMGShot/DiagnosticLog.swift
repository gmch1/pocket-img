import Foundation
import os

enum DiagnosticLog {
    private static let logger = Logger(
        subsystem: "com.gmch.pocketimg.shot",
        category: "lifecycle"
    )
    private static let lock = NSLock()
    private static let formatter = ISO8601DateFormatter()
    private static let maxLogBytes: UInt64 = 2 * 1024 * 1024
    private static var ensuredDirectory = false

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        return base
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("PocketIMGShot.log", isDirectory: false)
    }

    static func record(_ message: String) {
        logger.info("\(message, privacy: .public)")
        lock.lock()
        defer { lock.unlock() }

        let line = "\(formatter.string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        do {
            let url = fileURL
            let fileManager = FileManager.default
            if !ensuredDirectory {
                try fileManager.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                ensuredDirectory = true
            }
            if fileManager.fileExists(atPath: url.path) {
                if let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value,
                   size > maxLogBytes {
                    let backup = url.appendingPathExtension("1")
                    try? fileManager.removeItem(at: backup)
                    try? fileManager.moveItem(at: url, to: backup)
                    try data.write(to: url, options: [.atomic])
                    try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    return
                }
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
                try handle.close()
            } else {
                try data.write(to: url, options: [.atomic])
                try fileManager.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: url.path
                )
            }
        } catch {
            ensuredDirectory = false
            logger.error("Unable to write diagnostic log: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func record(_ error: Error, phase: String) {
        let value = error as NSError
        record("\(phase) failed domain=\(value.domain) code=\(value.code)")
    }
}
