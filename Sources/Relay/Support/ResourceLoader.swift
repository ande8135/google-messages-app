import Foundation

/// Loads text resources (the JS bridge and CSS theme).
///
/// In the packaged app they live in `Contents/Resources`. When running with
/// `swift run` there is no bundle, so fall back to `Resources/` at the package root.
enum ResourceLoader {
    static func text(named name: String, ext: String) -> String {
        if let url = Bundle.main.url(forResource: name, withExtension: ext),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Support
            .deletingLastPathComponent() // Relay
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // package root
        let devURL = packageRoot.appendingPathComponent("Resources/\(name).\(ext)")
        return (try? String(contentsOf: devURL, encoding: .utf8)) ?? ""
    }
}
