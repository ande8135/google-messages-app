import SwiftUI
import UniformTypeIdentifiers

struct ConversationView: View {
    let conversation: Conversation
    @Environment(MessagesStore.self) private var store
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if let messages = store.visibleMessages {
                MessageListView(messages: messages, typing: store.thread.typing, isGroup: conversation.isGroup)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ComposerView(conversationID: conversation.id, canSend: store.visibleMessages != nil && store.thread.canSend)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            loadURLs(from: providers, into: conversation.id)
            return true
        }
        .navigationTitle(conversation.name)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    AvatarView(name: conversation.name, url: conversation.avatarURL, isGroup: conversation.isGroup, size: 24)
                    Text(conversation.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.showWebInterface = true
                } label: {
                    Label("Show in Google Messages", systemImage: "globe")
                }
                .help("Show this conversation in Google Messages Web (reactions, details, calls)")
            }
        }
    }

    /// Files go to the conversation they were dropped on, however long they take to load.
    private func loadURLs(from providers: [NSItemProvider], into conversationID: String) {
        Task {
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.fileURL(from: provider) { urls.append(url) }
            }
            await store.attach(urls, to: conversationID)
        }
    }

    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                continuation.resume(returning: url)
            }
        }
    }
}

struct MessageListView: View {
    let messages: [Message]
    let typing: Bool
    let isGroup: Bool
    @Environment(MessagesStore.self) private var store
    /// Loading older messages is only armed once the thread has settled at the bottom.
    @State private var isSettled = false
    /// The message that was first before loading older ones, to keep the user's place.
    @State private var anchorBeforeOlder: String?
    /// Whether the user is at (or near) the newest message; if so, stay pinned there
    /// whenever Google adds messages, above or below.
    @State private var isNearBottom = true
    /// Positions of the thread's first and last markers. Nil while a marker isn't
    /// built, which in a lazy stack means it is scrolled far out of view.
    /// (Held in a plain box: these change on every scroll frame, and writing view state that
    /// often re-runs the whole thread body, which makes the rows flicker while you scroll.)
    @State private var readings = ScrollReadings()
    @State private var fitsOnScreen = false
    /// The scroll view's own distance reading (macOS 15+), and what it reads when the thread
    /// is scrolled all the way down. That resting value isn't 0 (toolbar insets), so it is
    /// measured once the thread has been scrolled to its end, and the button follows the
    /// difference.
    @State private var restingDistance: CGFloat = 0
    /// Set when you scroll yourself: automatic pinning and calibration then stand down.
    @State private var userScrolled = false
    private var distanceFromBottom: CGFloat { readings.rawDistance - restingDistance }
    /// Asks the thread to scroll to its true end (see `ThreadEndScroller`).
    @State private var endRequest = ScrollRequest()

    var body: some View {
        let lastOutgoing = lastOutgoingIndex
        ScrollViewReader { proxy in
            ScrollView {
                // Lazy: only the rows near the viewport are built, so long threads and
                // "load older" don't rebuild every bubble on each update. The settle loop
                // below re-pins to the end while row heights are still being measured.
                LazyVStack(spacing: 0) {
                    Color.clear
                        .frame(height: 1)
                        .background(GeometryReader { geo in
                            Color.clear.preference(key: ThreadTopKey.self, value: geo.frame(in: .named(Self.space)).minY)
                        })

                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        row(message, previous: index > 0 ? messages[index - 1] : nil,
                            next: index + 1 < messages.count ? messages[index + 1] : nil,
                            isLastOutgoing: index == lastOutgoing)
                    }

                    if typing {
                        TypingIndicator()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                            .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottomLeading)))
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                        .background(GeometryReader { geo in
                            Color.clear.preference(key: ThreadBottomKey.self, value: geo.frame(in: .named(Self.space)).maxY)
                        })
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .animation(.easeOut(duration: 0.2), value: typing)
            }
            .overlay(alignment: .bottomTrailing) {
                if isSettled, !isNearBottom, !messagesFitOnScreen {
                    Button {
                        jumpToBottom(proxy)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .background(.regularMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor)))
                            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help("Jump to the latest message")
                    .accessibilityLabel("Jump to the latest message")
                    .padding(14)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.15), value: isNearBottom)
            .coordinateSpace(name: Self.space)
            .background(GeometryReader { geo in
                Color.clear.preference(key: ThreadViewportKey.self, value: geo.size.height)
            })
            .defaultScrollAnchor(.bottom)
            .onPreferenceChange(ThreadViewportKey.self) { height in
                readings.viewportHeight = height
                updateFits()
            }
            .onPreferenceChange(ThreadBottomKey.self) { maxY in
                readings.bottomOffset = maxY
                updateFits()
                // macOS 15+ reads the real scroll position below; this estimate is only for macOS 14.
                if !Self.hasScrollGeometry, isSettled { isNearBottom = maxY.map { $0 - readings.viewportHeight < 120 } ?? false }
            }
            .modifier(ThreadEndScroller(request: endRequest))
            .modifier(ScrollPositionTracker(onChange: { distance in
                readings.rawDistance = distance
                if isSettled { isNearBottom = distance - restingDistance < 24 }
            }, onUserScroll: {
                userScrolled = true
            }))

            .onPreferenceChange(ThreadTopKey.self) { minY in
                readings.topOffset = minY
                updateFits()
                // Top of the thread scrolled into view: ask Google for older messages.
                guard isSettled, anchorBeforeOlder == nil, let minY, minY > -40, !isNearBottom || messagesFitOnScreen else { return }
                anchorBeforeOlder = messages.first?.id
                store.loadOlderMessages()
            }
            .onChange(of: messages.map(\.id)) { old, new in
                if let anchor = anchorBeforeOlder, new.first != old.first {
                    // Older messages arrived above: keep what the user was reading in place.
                    proxy.scrollTo(anchor, anchor: .top)
                    anchorBeforeOlder = nil
                } else if !isSettled || isNearBottom || new.last != old.last && messages.last?.outgoing == true {
                    scrollToEnd(proxy, animated: isSettled)
                }
            }
            .onChange(of: typing) { _, isTyping in
                if isTyping, isNearBottom { scrollToEnd(proxy, animated: true) }
            }
            .task {
                // Pin to the end while the thread first renders, then arm "load older".
                for delay in [0, 30, 100, 250] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    scrollToEnd(proxy, animated: false)
                }
                if Self.hasScrollGeometry {
                    // Scrolled to the very end: what the scroll view reads here is "0". Wait
                    // until row heights have stopped changing before taking the reading.
                    await calibrateAtEnd(proxy)
                }
                isNearBottom = userScrolled ? distanceFromBottom < 24 : true
                isSettled = true
            }
            .task(id: messages.count) {
                // Fetch the thread's photos (newest first) so each is in memory, with its size
                // known, before its row is built while scrolling up.
                await store.prefetchImages(Array(messages.flatMap(\.images).reversed()))
            }
            .task(id: anchorBeforeOlder) {
                // Nothing older arrived (start of the conversation): re-arm later.
                guard anchorBeforeOlder != nil else { return }
                try? await Task.sleep(for: .seconds(3))
                anchorBeforeOlder = nil
            }
        }
    }

    /// Re-pins to the end until the scroll reading holds still, then records it as "at the
    /// bottom". (Lazy rows change height as they are built, so an early reading can be off.)
    private func calibrateAtEnd(_ proxy: ScrollViewProxy) async {
        userScrolled = false
        var last = readings.rawDistance
        var steady = 0
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(80))
            // You took over: don't pull the view back, and don't record this as "the bottom".
            if userScrolled { return }
            if abs(readings.rawDistance - last) < 0.5 {
                steady += 1
                if steady >= 4 { break }
            } else {
                steady = 0
                last = readings.rawDistance
            }
        }
        restingDistance = readings.rawDistance
    }

    /// Scrolls to the very end of the thread (the scrollbar fully down).
    private func scrollToEnd(_ proxy: ScrollViewProxy, animated: Bool) {
        if Self.hasScrollGeometry {
            endRequest = ScrollRequest(id: endRequest.id + 1, animated: animated)
        } else if animated {
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
        } else {
            proxy.scrollTo(Self.bottomID, anchor: .bottom)
        }
    }

    /// In a lazy list the end may be far away and its height only estimated, so
    /// scroll in steps until it has been reached.
    private func jumpToBottom(_ proxy: ScrollViewProxy) {
        isNearBottom = true
        Task {
            // Row heights are estimated until built, so one scroll can stop short. Scroll to
            // the end again until the reading stops changing (about 2 s at most): that
            // reading is, by definition, "at the bottom", so it also recalibrates the button.
            var previous: CGFloat?
            for step in 0..<24 {
                try? await Task.sleep(for: .milliseconds(step == 0 ? 0 : 80))
                if step >= 3, Self.hasScrollGeometry, let previous, abs(readings.rawDistance - previous) < 0.5 {
                    restingDistance = readings.rawDistance
                    break
                }
                previous = readings.rawDistance
                scrollToEnd(proxy, animated: step == 0)
                if step >= 3, !Self.hasScrollGeometry { break }
            }
            isNearBottom = Self.hasScrollGeometry ? distanceFromBottom < 24 : true
        }
    }

    /// Short threads fit without scrolling; then the top is always "visible".
    private var messagesFitOnScreen: Bool {
        fitsOnScreen
    }

    private func updateFits() {
        let fits: Bool
        if let top = readings.topOffset, let bottom = readings.bottomOffset {
            fits = bottom - top <= readings.viewportHeight
        } else {
            fits = false
        }
        if fits != fitsOnScreen { fitsOnScreen = fits }
    }

    private static var hasScrollGeometry: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    private static let space = "relay.thread"
    private static let bottomID = "relay.bottom"

    private var lastOutgoingIndex: Int? {
        messages.lastIndex { $0.kind == .message && $0.outgoing }
    }

    @ViewBuilder
    private func row(_ message: Message, previous: Message?, next: Message?, isLastOutgoing: Bool) -> some View {
        switch message.kind {
        case .separator:
            Text(message.text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        case .message:
            let startsGroup = !Self.sameGroup(message, previous)
            let endsGroup = !Self.sameGroup(message, next)
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 2) {
                if isGroup, !message.outgoing, startsGroup, let sender = message.sender {
                    Text(sender)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                }
                HStack(spacing: 0) {
                    if message.outgoing { Spacer(minLength: 80) }
                    MessageBubble(message: message, showTail: endsGroup)
                    if !message.outgoing { Spacer(minLength: 80) }
                }
                if message.outgoing, isLastOutgoing, let status = message.status, !status.isEmpty {
                    Text(status)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 4)
                }
            }
            .padding(.top, startsGroup ? 8 : 2)
            .id(message.id)
        }
    }

    private static func sameGroup(_ a: Message, _ b: Message?) -> Bool {
        guard let b, b.kind == .message else { return false }
        return a.outgoing == b.outgoing && a.sender == b.sender
    }
}

/// Scroll readings that change every frame; deliberately not observable.
private final class ScrollReadings {
    var topOffset: CGFloat?
    var bottomOffset: CGFloat?
    var viewportHeight: CGFloat = 0
    var rawDistance: CGFloat = 0
}

private struct ThreadTopKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

private struct ThreadBottomKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

private struct ThreadViewportKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Reports how far the bottom of the scrolled content is below the bottom of the visible
/// area, as the scroll view measures it (macOS 15+).
private struct ScrollPositionTracker: ViewModifier {
    let onChange: (CGFloat) -> Void
    var onUserScroll: () -> Void = {}

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                let bottomEdge = geometry.contentSize.height + geometry.contentInsets.bottom
                return bottomEdge - (geometry.contentOffset.y + geometry.containerSize.height)
            } action: { _, distance in
                onChange(distance)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .decelerating { onUserScroll() }
            }
        } else {
            content
        }
    }
}

struct ScrollRequest: Equatable {
    var id = 0
    var animated = false
}

/// Scrolls the thread to its real end (the scrollbar all the way down) on request. This is
/// SwiftUI's own bottom edge, which, unlike scrolling to a marker view, also covers the
/// padding below the last message. (macOS 15+.)
private struct ThreadEndScroller: ViewModifier {
    let request: ScrollRequest

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            Inner(request: request, content: content)
        } else {
            content
        }
    }

    @available(macOS 15.0, *)
    private struct Inner: View {
        let request: ScrollRequest
        let content: Content
        @State private var position = ScrollPosition(edge: .bottom)

        var body: some View {
            content
                .scrollPosition($position)
                .onChange(of: request) { _, new in
                    if new.animated {
                        withAnimation(.easeOut(duration: 0.25)) { position.scrollTo(edge: .bottom) }
                    } else {
                        position.scrollTo(edge: .bottom)
                    }
                }
        }
    }
}
