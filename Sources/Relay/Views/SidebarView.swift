import AppKit
import SwiftUI

struct SidebarView: View {
    @Environment(MessagesStore.self) private var store
    @State private var conversationToDelete: Conversation?

    private func row(_ conversation: Conversation) -> some View {
        let isSelected = store.selectedID == conversation.id
        return Button {
            store.select(conversation.id)
        } label: {
            ConversationRow(conversation: conversation, unread: store.isUnread(conversation),
                            isSelected: isSelected)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            Button("Open in Google Messages Web") {
                store.select(conversation.id)
                store.showWebInterface = true
            }
            Button("Copy Name") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(conversation.name, forType: .string)
            }
            Divider()
            Button("Delete Conversation…", role: .destructive) {
                conversationToDelete = conversation
            }
        }
    }

    var body: some View {
        @Bindable var store = store

        // No `List(selection:)`: the system highlight is only blue while the list has keyboard
        // focus, which the message field takes as soon as a conversation opens.
        ScrollViewReader { proxy in
            List {
                ForEach(store.filteredConversations) { conversation in
                    row(conversation)
                }
            }
            // Keeps the row in view when switching with ⌃Tab or from a notification.
            .onChange(of: store.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .confirmationDialog(
            "Delete this conversation?",
            isPresented: Binding(get: { conversationToDelete != nil }, set: { if !$0 { conversationToDelete = nil } }),
            presenting: conversationToDelete
        ) { conversation in
            Button("Delete “\(conversation.name)”", role: .destructive) {
                Task { await store.deleteConversation(conversation.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Google Messages moves it to its trash and takes it out of your conversation list.")
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarSearchField(text: $store.searchText)
        }
        // A legacy (always-shown) scroller widens the list past the sidebar's toolbar
        // area so their colors don't line up; trackpad and wheel scrolling still work.
        .scrollIndicators(.never)
        .overlay {
            if store.conversations.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(store.phase == .offline ? "Waiting for network…" : "Connecting to Google Messages…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if store.filteredConversations.isEmpty {
                if store.showsUnreadOnly, store.searchText.isEmpty {
                    ContentUnavailableView("No Unread Messages", systemImage: "checkmark.message")
                } else {
                    ContentUnavailableView.search(text: store.searchText)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Show", selection: $store.showsUnreadOnly) {
                        Text("All Messages").tag(false)
                        Text("Unread Messages").tag(true)
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Filter", systemImage: store.showsUnreadOnly
                        ? "line.3.horizontal.decrease.circle.fill"
                        : "line.3.horizontal.decrease")
                }
                .menuIndicator(.hidden)
                .help("Filter conversations")
            }
        }
    }
}

struct ConversationRow: View {
    let conversation: Conversation
    let unread: Bool
    let isSelected: Bool

    private var primary: Color { isSelected ? .white : .primary }
    private var secondary: Color { isSelected ? .white.opacity(0.8) : .secondary }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Circle()
                .fill(unread ? (isSelected ? .white : Color.accentColor) : .clear)
                .frame(width: 8, height: 8)

            AvatarView(name: conversation.name, url: conversation.avatarURL, isGroup: conversation.isGroup, size: 40)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(conversation.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(primary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(conversation.timestamp)
                        .font(.system(size: 11))
                        .foregroundStyle(secondary)
                        .lineLimit(1)
                }
                Text(conversation.snippet)
                    .font(.system(size: 12, weight: unread ? .medium : .regular))
                    .foregroundStyle(unread ? primary : secondary)
                    .lineLimit(2, reservesSpace: true)
            }
        }
        .padding(.vertical, 5)
        // The highlight reaches a little past the content without moving it.
        .padding(.horizontal, 6)
        .background {
            if isSelected {
                // The system's blue for a selection (it follows your accent color).
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .selectedContentBackgroundColor))
            }
        }
        .padding(.horizontal, -6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(conversation.name), \(unread ? "unread, " : "")\(conversation.snippet), \(conversation.timestamp)")
    }
}
