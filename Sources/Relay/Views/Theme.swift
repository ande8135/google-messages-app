import AppKit
import SwiftUI

/// Colors and metrics shared by the message UI.
enum Theme {
    static let outgoingBubble = Color(red: 0.04, green: 0.48, blue: 1.0)
    static let outgoingBubbleTop = Color(red: 0.16, green: 0.58, blue: 1.0)

    static let incomingBubble = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.23, green: 0.23, blue: 0.24, alpha: 1)
            : NSColor(red: 0.91, green: 0.91, blue: 0.92, alpha: 1)
    })

    static let avatarGradient = [
        Color(red: 0.65, green: 0.67, blue: 0.72),
        Color(red: 0.52, green: 0.54, blue: 0.58),
    ]

    static let bubbleRadius: CGFloat = 17
    static let messageFont = Font.system(size: 14)
    /// A computed property: NSFont isn't Sendable, so it can't be a shared static constant.
    static var messageNSFont: NSFont { NSFont.systemFont(ofSize: 14) }
}
