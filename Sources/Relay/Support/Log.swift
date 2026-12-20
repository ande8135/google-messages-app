import AppKit
import Foundation
import os

/// App logging: everything goes to the unified log (Console.app, subsystem
/// `app.relay.messages`) and to a plain-text file you can open or attach to a bug
/// report: ~/Library/Logs/Relay/relay.log (Help ▸ Show Log File).
enum Log {
    enum Level: String {
        case debug = "DEBUG"
        case info = "INFO"
        case error = "ERROR"
    }

    static let subsystem = Bundle.main.bundleIdentifier ?? "app.relay.messages"

    static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Relay", isDirectory: true)
        // Only you can read the logs (they name contacts and conversations).
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir.appendingPathComponent("relay.log")
    }()

    private static let logger = Logger(subsystem: subsystem, category: "app")
    private static let queue = DispatchQueue(label: "relay.log.file", qos: .utility)
    private static let verbose = UserDefaults.standard.bool(forKey: "verboseLog")
    private static let maxFileSize: UInt64 = 2 * 1024 * 1024

    /// ISO8601DateFormatter is documented as thread-safe; it just isn't marked Sendable.
    nonisolated(unsafe) private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func debug(_ message: String, category: String = "app") { write(.debug, category, message) }
    static func info(_ message: String, category: String = "app") { write(.info, category, message) }
    static func error(_ message: String, category: String = "app") { write(.error, category, message) }

    private static func write(_ level: Level, _ category: String, _ message: String) {
        switch level {
        case .debug: logger.debug("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .info: logger.info("[\(category, privacy: .public)] \(message, privacy: .public)")
        case .error: logger.error("[\(category, privacy: .public)] \(message, privacy: .public)")
        }
        // Chatty debug lines stay in the unified log; the file only gets them when asked
        // (`defaults write app.relay.messages verboseLog -bool YES`).
        if level == .debug, !verbose { return }
        let line = "\(timestampFormatter.string(from: Date())) \(level.rawValue) [\(category)] \(message)\n"
        queue.async { append(line) }
    }

    private static func append(_ line: String) {
        let url = fileURL
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size > maxFileSize {
            let old = url.deletingPathExtension().appendingPathExtension("1.log")
            try? fm.removeItem(at: old)
            try? fm.moveItem(at: url, to: old)
        }
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    @MainActor
    static func revealInFinder() {
        if !FileManager.default.fileExists(atPath: fileURL.path) { info("Log file created") }
        queue.sync {} // flush pending writes
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    @MainActor
    /// The last `count` lines of the log, for pasting into a bug report.
    static func recentLines(_ count: Int = 80) -> String {
        queue.sync {} // let pending writes land first
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return "No log file yet." }
        return text.split(separator: "\n", omittingEmptySubsequences: true).suffix(count).joined(separator: "\n")
    }

    /// Deletes the log files (Unpair).
    static func clearFiles() {
        queue.async {
            let fm = FileManager.default
            try? fm.removeItem(at: fileURL)
            try? fm.removeItem(at: fileURL.deletingPathExtension().appendingPathExtension("1.log"))
        }
    }

    static func openLogFile() {
        queue.sync {}
        NSWorkspace.shared.open(fileURL)
    }
}
