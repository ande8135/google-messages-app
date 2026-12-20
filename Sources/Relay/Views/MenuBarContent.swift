import AppKit
import SwiftUI

/// Menu bar extra: unread conversations at a glance.
struct MenuBarContent: View {
    @Environment(MessagesStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let unread = store.conversations.filter(store.isUnread)
        if unread.isEmpty {
            Text("No unread messages")
        } else {
            ForEach(unread.prefix(8)) { conversation in
                Button("\(conversation.name) — \(conversation.snippet.prefix(40))") {
                    openWindow(id: "main")
                    store.reveal(conversationID: conversation.id)
                }
            }
        }
        Divider()
        Button("New Message") {
            openWindow(id: "main")
            NSApp.activate()
            store.isComposingNew = true
        }
        Button("Open Relay") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Divider()
        Button("Quit Relay") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
