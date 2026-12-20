import AppKit
import SwiftUI

/// Message text that contains links. SwiftUI's `Text` can open links but can't show the
/// pointing-hand cursor over them, so messages with links use a native, read-only text view
/// (which does). Plain messages still use `Text`.
struct LinkedText: NSViewRepresentable {
    let text: String
    let font: NSFont
    let textColor: NSColor
    let linkColor: NSColor

    func makeNSView(context: Context) -> LinkTextView {
        let view = LinkTextView()
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.delegate = context.coordinator
        view.setContentHuggingPriority(.required, for: .vertical)
        return view
    }

    func updateNSView(_ view: LinkTextView, context: Context) {
        view.textStorage?.setAttributedString(attributed())
        view.linkTextAttributes = [
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
    }

    /// Wraps to the width SwiftUI offers and reports the size the text needs.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: LinkTextView, context: Context) -> CGSize? {
        guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
        let width = min(proposal.width ?? 600, 10_000)
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: min(ceil(used.width), width), height: ceil(used.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func attributed() -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) {
                if let url = match.url { result.addAttribute(.link, value: url, range: match.range) }
            }
        }
        return result
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            // Only web, mail and phone addresses ever leave the app.
            if let url, NavigationPolicy.isSafeExternalScheme(url) { NSWorkspace.shared.open(url) }
            return true
        }
    }
}

/// Lets right-clicks reach the bubble's own menu (React, Copy) instead of the text view's.
final class LinkTextView: NSTextView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func rightMouseDown(with event: NSEvent) { nextResponder?.rightMouseDown(with: event) }
}
