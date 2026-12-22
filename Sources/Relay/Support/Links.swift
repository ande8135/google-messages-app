import Foundation

enum MessageLinks {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Whether a message contains anything clickable: web addresses, emails, phone numbers.
    static func hasLinks(in text: String) -> Bool {
        guard let detector else { return false }
        return detector.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}
