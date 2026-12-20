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
            loadURLs(from: providers)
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

    private func loadURLs(from providers: [NSItemProvider]) {
        Task {
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.fileURL(from: provider) { urls.append(url) }
            }
            await store.attach(urls)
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
    /// Loading older messages is only armed once the thread has settled at the bottom;
    /// otherwise the top sentinel fires on open and the view lands mid-thread.
    @State private var isSettled = false
    /// The message that was first before loading older ones, to keep the user's place.
    @State private var anchorBeforeOlder: String?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            guard isSettled, anchorBeforeOlder == nil else { return }
                            anchorBeforeOlder = messages.first?.id
                            store.loadOlderMessages()
                        }

                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        row(message, previous: index > 0 ? messages[index - 1] : nil,
                            next: index + 1 < messages.count ? messages[index + 1] : nil,
                            isLastOutgoing: index == lastOutgoingIndex)
                    }

                    if typing {
                        TypingIndicator()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                            .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottomLeading)))
                    }

                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .animation(.easeOut(duration: 0.2), value: typing)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: messages.last?.id) { _, _ in
                if isSettled {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
                } else {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
            .onChange(of: messages.first?.id) { _, _ in
                // Older messages were prepended: stay on what the user was reading.
                guard let anchor = anchorBeforeOlder else { return }
                proxy.scrollTo(anchor, anchor: .top)
                anchorBeforeOlder = nil
            }
            .task {
                // Lazy stacks size rows as they appear, so one scroll on appear can stop
                // short. Pin to the bottom a few times while the thread renders.
                for delay in [0, 50, 150, 350] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
                isSettled = true
            }
            .task(id: anchorBeforeOlder) {
                // Nothing older arrived (start of the conversation): re-arm.
                guard anchorBeforeOlder != nil else { return }
                try? await Task.sleep(for: .seconds(3))
                anchorBeforeOlder = nil
            }
        }
    }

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
