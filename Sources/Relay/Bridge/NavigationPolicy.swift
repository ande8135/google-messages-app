import Foundation

/// Which pages the signed-in web view may show, and which links may be handed to macOS.
/// Kept separate (and free of UI types) so it can be unit tested.
enum NavigationPolicy {
    /// Pages that may be shown in the signed-in web view: Google Messages and Google sign-in.
    static let appHosts: Set<String> = [
        "messages.google.com", "accounts.google.com", "accounts.youtube.com", "myaccount.google.com",
    ]

    static func isAppPage(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return appHosts.contains(host)
    }

    /// Other Google sign-in/consent pages reached by redirects while signing in.
    /// (`googleusercontent.com`, which serves user content, is deliberately not included.)
    static func isGoogleSignInHost(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "google.com" || host.hasSuffix(".google.com")
    }

    /// Schemes that are safe to hand to the system (`file:`, app URL schemes and the like are not).
    static func isSafeExternalScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto", "tel", "sms"].contains(scheme)
    }
}

/// Which conversation changes deserve an alert.
enum AlertRules {
    /// A new message from someone else: the preview changed, or the conversation turned unread.
    static func isNewIncoming(_ conversation: Conversation, previous: Conversation?) -> Bool {
        guard !conversation.fromMe else { return false }
        if let previous {
            return previous.snippet != conversation.snippet || (!previous.unread && conversation.unread)
        }
        return conversation.unread
    }
}

/// Splits outgoing files into pieces small enough to pass to the page one at a time.
enum AttachmentChunks {
    /// A multiple of 3 bytes, so every piece encodes to base64 without padding.
    static let chunkSize = 1_536 * 1024

    static func base64Chunks(of data: Data, chunkSize: Int = AttachmentChunks.chunkSize) -> [String] {
        precondition(chunkSize > 0)
        guard !data.isEmpty else { return [""] }
        return stride(from: 0, to: data.count, by: chunkSize).map { start in
            data.subdata(in: start..<min(start + chunkSize, data.count)).base64EncodedString()
        }
    }
}

/// `sms:` and `smsto:` links ("sms:+15551234567?body=Hi", "sms://+15551234567", "smsto:+15551234567:Hi").
/// Only phone-number recipients are accepted, so a link can't steer Relay at an arbitrary
/// name or search. A body only ever becomes a draft; it is never sent for you.
enum SMSLink {
    struct Parsed: Equatable {
        var recipient: String?
        var body: String?
    }

    static func parse(_ url: URL) -> Parsed? {
        guard let scheme = url.scheme?.lowercased(), scheme == "sms" || scheme == "smsto" else { return nil }
        var rest = String(url.absoluteString.dropFirst(scheme.count + 1))
        if rest.hasPrefix("//") { rest.removeFirst(2) }

        var body: String?
        if let question = rest.firstIndex(of: "?") {
            let query = String(rest[rest.index(after: question)...])
            rest = String(rest[..<question])
            body = URLComponents(string: "x://x?\(query)")?.queryItems?.first { $0.name.lowercased() == "body" }?.value
        }
        if scheme == "smsto", let colon = rest.firstIndex(of: ":") {
            if body == nil { body = String(rest[rest.index(after: colon)...]).removingPercentEncoding }
            rest = String(rest[..<colon])
        }
        if rest.hasSuffix("/") { rest.removeLast() }

        let first = rest.split(whereSeparator: { ",;".contains($0) }).first.map(String.init)
        var recipient: String?
        if let first {
            guard let decoded = first.removingPercentEncoding?.trimmingCharacters(in: .whitespaces), !decoded.isEmpty,
                  decoded.unicodeScalars.allSatisfy({ "+0123456789-(). ".unicodeScalars.contains($0) })
            else { return nil }
            recipient = decoded
        }
        let cleanBody = body?.isEmpty == true ? nil : body
        guard recipient != nil || cleanBody != nil else { return nil }
        return Parsed(recipient: recipient, body: cleanBody)
    }
}

/// Whether a typed or linked recipient is an existing conversation.
enum RecipientMatch {
    private static let phoneCharacters = CharacterSet(charactersIn: "+0123456789-(). ")

    static func isPhoneLike(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { phoneCharacters.contains($0) }
    }

    private static func digits(_ text: String) -> String { text.filter(\.isNumber) }

    /// The same phone number: identical digits, or one is the other with a 1–3 digit
    /// country code in front ("+1 (251) 299-9320" is "251-299-9320", but "+44 20 …" never
    /// matches a different national number that merely ends the same way).
    static func samePhoneNumber(_ a: String, _ b: String) -> Bool {
        let x = digits(a), y = digits(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y { return true }
        let (short, long) = x.count < y.count ? (x, y) : (y, x)
        return short.count >= 10 && long.count - short.count <= 3 && long.hasSuffix(short)
    }

    /// Phone numbers match as the same number (see `samePhoneNumber`); names match
    /// exactly, ignoring case.
    static func matches(_ recipient: String, conversationName: String) -> Bool {
        let recipient = recipient.trimmingCharacters(in: .whitespaces)
        if isPhoneLike(recipient), isPhoneLike(conversationName) {
            return samePhoneNumber(recipient, conversationName)
        }
        return recipient.caseInsensitiveCompare(conversationName.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }

    enum Result: Equatable {
        case none
        case one(String)
        /// Several different conversations match: never guess which one is meant.
        case several
    }

    /// The single conversation `recipient` names, if exactly one does.
    static func match(_ recipient: String, among conversations: [(id: String, name: String)]) -> Result {
        let ids = Set(conversations.filter { matches(recipient, conversationName: $0.name) }.map(\.id))
        switch ids.count {
        case 0: return .none
        case 1: return .one(ids.first!)
        default: return .several
        }
    }
}
