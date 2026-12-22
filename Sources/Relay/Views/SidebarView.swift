import AppKit
import SwiftUI

struct SidebarView: View {
    @Environment(MessagesStore.self) private var store
    @State private var conversationToDelete: Conversation?

    var body: some View {
        @Bindable var store = store

        List(selection: Binding(get: { store.selectedID }, set: { store.select($0) })) {
            ForEach(store.filteredConversations) { conversation in
                ConversationRow(conversation: conversation, unread: store.isUnread(conversation))
                    .tag(conversation.id)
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

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Circle()
                .fill(unread ? Color.accentColor : .clear)
                .frame(width: 8, height: 8)

            AvatarView(name: conversation.name, url: conversation.avatarURL, isGroup: conversation.isGroup, size: 40)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(conversation.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(conversation.timestamp)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(conversation.snippet)
                    .font(.system(size: 12, weight: unread ? .medium : .regular))
                    .foregroundStyle(unread ? .primary : .secondary)
                    .lineLimit(2, reservesSpace: true)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(conversation.name), \(unread ? "unread, " : "")\(conversation.snippet), \(conversation.timestamp)")
    }
}
