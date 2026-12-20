@preconcurrency import AppKit
@preconcurrency import LinkPresentation
import UniformTypeIdentifiers

/// Finding links in messages, and deciding which are safe to fetch a preview for.
enum MessageLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// The web links (http/https) in a message, in order, without repeats.
    static func urls(in text: String) -> [URL] {
        guard let detector else { return [] }
        var seen = Set<URL>()
        var result: [URL] = []
        for match in detector.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), seen.insert(url).inserted else { continue }
            result.append(url)
        }
        return result
    }

    /// "example.com" for display, without "www.".
    static func displayHost(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// A preview means contacting the site from this Mac, so only public https sites:
    /// never a link that points at this machine or something on your network.
    static func isPreviewable(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty else { return false }
        if host == "localhost" || host.contains(":") { return false } // names and IPv6 literals
        let labels = host.split(separator: ".")
        guard labels.count >= 2 else { return false } // single-label names are local
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return false } // IPv4 literal
        for suffix in [".local", ".localhost", ".internal", ".lan", ".home", ".corp", ".intranet"] where host.hasSuffix(suffix) {
            return false
        }
        return true
    }
}

struct LinkPreview {
    var title: String?
    var image: NSImage?
}

/// Fetches a link's title and picture with the system's LinkPresentation, once per link.
@MainActor
final class LinkPreviewLoader {
    static let shared = LinkPreviewLoader()

    private var cache: [URL: LinkPreview?] = [:]
    private var inFlight: [URL: Task<LinkPreview?, Never>] = [:]

    func preview(for url: URL) async -> LinkPreview? {
        guard MessageLinks.isPreviewable(url) else { return nil }
        if let hit = cache[url] { return hit }
        if let task = inFlight[url] { return await task.value }
        let task = Task<LinkPreview?, Never> { await Self.fetch(url) }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        if cache.count > 150 { cache.removeAll() }
        cache[url] = .some(result)
        return result
    }

    private static func fetch(_ url: URL) async -> LinkPreview? {
        let provider = LPMetadataProvider()
        provider.timeout = 8
        guard let metadata = try? await provider.startFetchingMetadata(for: url) else { return nil }
        var image: NSImage?
        if let item = metadata.imageProvider, let type = item.registeredTypeIdentifiers.first {
            let data: Data? = await withCheckedContinuation { continuation in
                item.loadDataRepresentation(forTypeIdentifier: type) { data, _ in continuation.resume(returning: data) }
            }
            if let data { image = NSImage(data: data) }
        }
        let title = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title?.isEmpty == false || image != nil else { return nil }
        return LinkPreview(title: title, image: image)
    }
}
