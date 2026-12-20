import Foundation

/// On-disk copy of the conversation list and recently viewed threads, so Relay
/// can show them instantly at launch and when a conversation is opened, while
/// Google Messages fetches the live copy from the phone.
///
/// Stored at ~/Library/Application Support/Relay/cache.json (readable only by
/// you, protected by FileVault like other app data). Settings ▸ "Keep a local
/// copy of recent messages" turns it off and deletes it.
struct MessageCacheFile: Codable, Sendable {
    var version = 1
    var conversations: [Conversation]
    var threads: [String: [Message]]
    /// Where you left off, restored at launch (optional: older files don't have them).
    var selectedID: String? = nil
    var drafts: [String: String]? = nil
}

enum MessageCache {
    static let maxThreads = 40
    static let maxMessagesPerThread = 200

    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Relay", isDirectory: true).appendingPathComponent("cache.json")
    }

    static func load() -> MessageCacheFile? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        do {
            let file = try JSONDecoder().decode(MessageCacheFile.self, from: data)
            return file.version == 1 ? file : nil
        } catch {
            Log.error("Ignoring unreadable message cache: \(error)", category: "cache")
            return nil
        }
    }

    static func save(_ file: MessageCacheFile) {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let data = try JSONEncoder().encode(file)
            // Atomic writes go through a temp file; tighten the umask so it is never group/world readable.
            let previous = umask(0o077)
            defer { umask(previous) }
            try data.write(to: fileURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            Log.error("Could not save message cache: \(error.localizedDescription)", category: "cache")
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
