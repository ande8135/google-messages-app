import Foundation

/// A row in the conversation list, as scraped from Google Messages.
struct Conversation: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var snippet: String
    var timestamp: String
    var unread: Bool
    var fromMe: Bool
    var isGroup: Bool
    var avatarURL: String?
}

/// A message bubble or a date/system separator in the open thread.
struct Message: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case message
        case separator
    }

    let id: String
    var kind: Kind
    var text: String
    var outgoing: Bool
    var sender: String?
    var status: String?
    var timestamp: String?
    var images: [String]
    /// When it was sent, e.g. "7:13 PM", and the day when Google gives one.
    var time: String? = nil
    var day: String? = nil
    /// Emoji reactions shown on the message (optional: older payloads may omit it).
    var reactions: [Reaction]? = nil
    /// Local-only: an optimistic bubble shown until Google Messages echoes it back.
    var isPending: Bool = false

    private enum CodingKeys: String, CodingKey {
        case id, kind, text, outgoing, sender, status, timestamp, images, time, day, reactions
    }
}

struct Reaction: Codable, Hashable, Sendable {
    var emoji: String
    var count: Int
    /// Who reacted, when Google's labels say (may be empty).
    var from: [String]?
}

/// The conversation currently open in the hidden web view.
struct ThreadSnapshot: Codable, Equatable, Sendable {
    var conversationId: String?
    var title: String?
    var messages: [Message]
    var canSend: Bool
    var typing: Bool

    static let empty = ThreadSnapshot(conversationId: nil, title: nil, messages: [], canSend: false, typing: false)
}

enum ConnectionPhase: String, Codable, Sendable {
    /// Page is loading or the web app is still starting.
    case loading
    /// Needs to be paired with the phone (QR code / Google account).
    case pairing
    /// On a Google sign-in page.
    case auth
    /// Conversation list is available.
    case ready
    /// Network failure loading the page.
    case offline
}

struct PhaseSnapshot: Codable, Equatable, Sendable {
    var phase: ConnectionPhase
    var banner: String
}

/// Envelope posted by bridge.js: `{ "type": "...", "payload": ... }`.
struct BridgeEnvelope<Payload: Decodable>: Decodable {
    let type: String
    let payload: Payload
}

/// A log line from bridge.js (`{ level, message }`).
struct BridgeLogEntry: Decodable {
    let level: String
    let message: String
}

struct BridgeEventType: Decodable {
    let type: String
}

/// A file staged for sending through the web composer.
struct OutgoingFile: Sendable {
    let name: String
    let mimeType: String
    let data: Data
}
