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
