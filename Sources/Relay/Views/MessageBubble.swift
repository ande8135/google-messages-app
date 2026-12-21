import AppKit
import SwiftUI

struct MessageBubble: View {
    let message: Message
    let showTail: Bool

    @Environment(MessagesStore.self) private var store
    @State private var isHovering = false
    @State private var showsReactionPicker = false

    private var reactions: [Reaction] { message.reactions ?? [] }
    private var canReact: Bool { !message.isPending && message.kind == .message }

    var body: some View {
        HStack(spacing: 4) {
            if message.outgoing { reactButton }
            bubble
            if !message.outgoing { reactButton }
        }
        .onHover { isHovering = $0 }
    }

    /// Smiley that appears beside the message on hover.
    @ViewBuilder
    private var reactButton: some View {
        if canReact {
            Button {
                showsReactionPicker.toggle()
            } label: {
                Image(systemName: "face.smiling")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(.quaternary))
            }
            .buttonStyle(.plain)
            .opacity(isHovering || showsReactionPicker ? 1 : 0)
            .help("React")
            .accessibilityLabel("React to message")
            .popover(isPresented: $showsReactionPicker, arrowEdge: .top) {
                HStack(spacing: 2) {
                    ForEach(MessagesStore.reactionChoices, id: \.self) { emoji in
                        Button(emoji) { choose(emoji) }
                            .buttonStyle(.plain)
                            .font(.system(size: 22))
                            .padding(4)
                    }
                }
                .padding(6)
            }
        }
    }

    private func choose(_ emoji: String) {
        showsReactionPicker = false
        Task { await store.react(emoji, to: message) }
    }

    private var bubble: some View {
        content
            // Badge hangs off the bottom corner opposite the tail.
            .overlay(alignment: message.outgoing ? .bottomLeading : .bottomTrailing) {
                if !reactions.isEmpty {
                    ReactionBadge(reactions: reactions, outgoing: message.outgoing)
                        .offset(x: message.outgoing ? -14 : 14, y: 14)
                }
            }
            .padding(.bottom, reactions.isEmpty ? 0 : 14)
    }

    private var content: some View {
        VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 4) {
            ForEach(Array(message.images.enumerated()), id: \.element) { index, source in
                // The time sits on the last photo when there's no text bubble to hold it.
                MessageImageView(source: source, time: message.text.isEmpty && index == message.images.count - 1 ? timeLabel : nil)
            }
            if !message.text.isEmpty {
                if message.isEmojiOnly {
                    VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 0) {
                        Text(message.text)
                            .font(.system(size: 44))
                            .textSelection(.enabled)
                        if let timeLabel {
                            MessageTime(text: timeLabel, tooltip: timeTooltip).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    HStack(alignment: .lastTextBaseline, spacing: 6) {
                        messageText
                        if let timeLabel {
                            MessageTime(text: timeLabel, tooltip: timeTooltip)
                                .opacity(0.6)
                        }
                    }
                    .foregroundStyle(message.outgoing ? Color.white : Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(bubbleBackground)
                    .opacity(message.isPending ? 0.7 : 1)
                }
            }
        }
        // Links only ever open web, mail and phone addresses in other apps.
        .environment(\.openURL, OpenURLAction { url in
            NavigationPolicy.isSafeExternalScheme(url) ? .systemAction : .discarded
        })
        .contextMenu {
            if canReact {
                Menu("React") {
                    ForEach(MessagesStore.reactionChoices, id: \.self) { emoji in
                        Button(emoji) { choose(emoji) }
                    }
                }
                Divider()
            }
            if !message.text.isEmpty {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                }
            }
        }
    }

    /// Plain text, or (with links in it) a native text view so links get the pointing-hand cursor.
    @ViewBuilder
    private var messageText: some View {
        if MessageLinks.hasLinks(in: message.text) {
            LinkedText(
                text: message.text,
                font: Theme.messageNSFont,
                textColor: message.outgoing ? .white : .labelColor,
                linkColor: message.outgoing ? .white : .linkColor
            )
            // Sit on the last line's baseline like Text does, so the time lines up.
            .alignmentGuide(.lastTextBaseline) { $0[.bottom] + Theme.messageNSFont.descender }
        } else {
            Text(Self.linkified(message.text))
                .font(Theme.messageFont)
                .tint(message.outgoing ? .white : .accentColor)
                .textSelection(.enabled)
        }
    }

    /// "7:13 PM", or "Sending…" for a message still on its way.
    private var timeLabel: String? {
        if message.isPending { return "Sending…" }
        return message.time
    }

    private var timeTooltip: String? {
        guard let time = message.time else { return nil }
        return [message.day, time].compactMap { $0 }.joined(separator: " at ")
    }

    @ViewBuilder
    private var bubbleBackground: some View {
        let fill = message.outgoing ? Theme.outgoingBubble : Theme.incomingBubble
        ZStack {
            if showTail {
                BubbleTail(outgoing: message.outgoing).fill(fill)
            }
            RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous).fill(fill)
        }
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Makes URLs, emails and phone numbers clickable.
    static func linkified(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        guard let detector else { return attributed }
        let nsText = text as NSString
        for match in detector.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            guard let url = match.url,
                  let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed)
            else { continue }
            // Subscript by attribute type: the `.link` key-path form trips Swift 6 concurrency checks.
            attributed[lower..<upper][AttributeScopes.FoundationAttributes.LinkAttribute.self] = url
        }
        return attributed
    }
}

/// The little hook at the bottom corner of the last bubble in a group.
struct BubbleTail: Shape {
    let outgoing: Bool

    func path(in rect: CGRect) -> Path {
        // Coordinates are written for an outgoing (right-side) tail and mirrored for incoming.
        func point(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
            CGPoint(x: outgoing ? rect.maxX + dx : rect.minX - dx, y: rect.maxY + dy)
        }
        var path = Path()
        path.move(to: point(-8, -20))
        path.addLine(to: point(0, -18))
        path.addCurve(to: point(6, 0), control1: point(0, -6), control2: point(2, -2))
        path.addCurve(to: point(-14, -3), control1: point(-2, 1), control2: point(-9, 0))
        path.closeSubpath()
        return path
    }
}

/// A message's send time, small, inside or under its bubble.
struct MessageTime: View {
    let text: String
    var tooltip: String?

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .help(tooltip ?? text)
    }
}

/// Inline photo from the conversation, loaded through the page (blob: URLs).
struct MessageImageView: View {
    let source: String
    var time: String? = nil
    @Environment(MessagesStore.self) private var store
    @State private var image: NSImage?
    @State private var failed = false

    private static let maxSize = CGSize(width: 280, height: 320)

    /// The photo's size scaled to fit the bounds, so its frame hugs it exactly.
    private static func displaySize(for image: NSImage) -> CGSize { displaySize(for: image.size) }

    private static func displaySize(for size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: 200, height: 150) }
        let scale = min(maxSize.width / size.width, maxSize.height / size.height, 1)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    var body: some View {
        // Straight from memory when there (rows are rebuilt as you scroll), so nothing flashes.
        let shown = image ?? store.cachedImage(for: source)
        let hidden = failed || store.hasFailedImage(source)
        Group {
            if let shown {
                let size = Self.displaySize(for: shown)
                Image(nsImage: shown)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .overlay(alignment: .bottomTrailing) {
                        if let time {
                            MessageTime(text: time)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(.black.opacity(0.45)))
                                .padding(6)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onTapGesture { store.showImage(source) }
                    .help("Click to view larger")
                    .contextMenu {
                        Button("View Larger") { store.showImage(source) }
                        Button("Open in Preview") { Task { await store.openImage(source) } }
                        Divider()
                        Button("Copy Photo") { Task { await store.copyImage(source) } }
                        Button("Save Photo…") { Task { await store.saveImage(source) } }
                    }
            } else if !hidden {
                // The photo's real size when known, so the row doesn't change height once it loads.
                let placeholder = store.knownImageSize(for: source).map(Self.displaySize(for:)) ?? CGSize(width: 200, height: 150)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.quaternary)
                    .frame(width: placeholder.width, height: placeholder.height)
                    .overlay { ProgressView().controlSize(.small) }
            }
            // A photo that can't be loaded (e.g. Google's own upload preview) is left out.
        }
        .task(id: source) {
            image = await store.image(for: source)
            failed = image == nil
            if failed { Log.debug("Couldn’t load a photo (\(source.prefix(16))…); hiding it", category: "store") }
        }
    }
}

struct TypingIndicator: View {
    @State private var phase = 0

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .frame(width: 7, height: 7)
                    .opacity(phase == index ? 0.9 : 0.35)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Capsule().fill(Theme.incomingBubble))
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.easeInOut(duration: 0.25)) { phase = (phase + 1) % 3 }
            }
        }
        .accessibilityLabel("Typing")
    }
}

extension Message {
    /// Short messages made only of emoji are shown large without a bubble, like iMessage.
    var isEmojiOnly: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 3, images.isEmpty else { return false }
        return trimmed.allSatisfy { character in
            character.unicodeScalars.contains { $0.properties.isEmojiPresentation }
                || (character.unicodeScalars.count > 1 && character.unicodeScalars.first?.properties.isEmoji == true)
        }
    }
}

/// Reaction bubble on a message's bottom corner. Hover for who
/// reacted; click for the full list.
struct ReactionBadge: View {
    let reactions: [Reaction]
    let outgoing: Bool
    @State private var showsDetails = false

    var body: some View {
        HStack(spacing: 3) {
            ForEach(reactions, id: \.emoji) { reaction in
                HStack(spacing: 1) {
                    Text(reaction.emoji).font(.system(size: 14))
                    if reaction.count > 1 {
                        Text("\(reaction.count)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Capsule().fill(Theme.incomingBubble))
        .overlay(Capsule().strokeBorder(Color(nsColor: .textBackgroundColor), lineWidth: 2))
        .contentShape(Capsule())
        .onTapGesture { showsDetails.toggle() }
        .help(summary)
        .popover(isPresented: $showsDetails, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(reactions, id: \.emoji) { reaction in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(reaction.emoji).font(.system(size: 18))
                        Text(names(for: reaction))
                            .font(.system(size: 12))
                            .foregroundStyle(reaction.from?.isEmpty == false ? .primary : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12)
            .frame(minWidth: 180, maxWidth: 300, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reactions: " + summary)
        .accessibilityAddTraits(.isButton)
    }

    private func names(for reaction: Reaction) -> String {
        if let from = reaction.from, !from.isEmpty { return from.joined(separator: ", ") }
        return reaction.count == 1 ? "1 person" : "\(reaction.count) people"
    }

    private var summary: String {
        reactions.map { "\($0.emoji) \(names(for: $0))" }.joined(separator: " · ")
    }
}
