import AppKit

/// Loads and caches contact photos. Rows in the sidebar are rebuilt constantly
/// while scrolling and as snapshots arrive; this keeps each photo to one download
/// (and a disk cache between launches) instead of one per redraw.
@MainActor
final class AvatarLoader {
    static let shared = AvatarLoader()

    private let memory = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private let session: URLSession

    private init() {
        memory.countLimit = 300
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 40 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpCookieStorage = nil // photos are public URLs: no cookies
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
    }

    /// A photo that is already in memory, for drawing without a flash.
    func cached(_ urlString: String?) -> NSImage? {
        guard let urlString else { return nil }
        return memory.object(forKey: urlString as NSString)
    }

    func image(for urlString: String) async -> NSImage? {
        if let hit = memory.object(forKey: urlString as NSString) { return hit }
        if let task = inFlight[urlString] { return await task.value }
        guard let url = URL(string: urlString), Self.isAllowed(url) else { return nil }
        let session = session
        let task = Task<NSImage?, Never> {
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200
            else { return nil }
            return NSImage(data: data)
        }
        inFlight[urlString] = task
        let image = await task.value
        inFlight[urlString] = nil
        if let image { memory.setObject(image, forKey: urlString as NSString) }
        return image
    }

    /// Avatars come from page content, so only fetch from Google's image hosts over https.
    private static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".googleusercontent.com") || host.hasSuffix(".gstatic.com") || host.hasSuffix(".google.com")
    }
}
