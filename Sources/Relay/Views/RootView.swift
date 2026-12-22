import AppKit
import SwiftUI

struct RootView: View {
    @Environment(MessagesStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var store = store

        ZStack {
            // Always in the hierarchy so the page keeps running; only visible
            // (and clickable) while pairing or when the user asks for it.
            WebViewContainer(webView: store.bridge.webView)
                .opacity(store.showsWeb ? 1 : 0)
                .allowsHitTesting(store.showsWeb)
                .accessibilityHidden(!store.showsWeb)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if store.showsWeb { WebModeHeader() }
                }

            if !store.showsWeb {
                MainSplitView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.showsWeb)
        .sheet(isPresented: $store.isComposingNew, onDismiss: { store.pendingShare = nil }) {
            NewConversationSheet()
        }
        .onOpenURL { store.handle(url: $0) }
        .alert(
            "Couldn’t complete that",
            isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } }),
            presenting: store.errorMessage
        ) { _ in
            Button("OK", role: .cancel) {}
            Button("Show Google Messages Web") { store.showWebInterface = true }
        } message: { message in
            Text(message)
        }
        .onAppear {
            store.openMainWindow = { [openWindow] in openWindow(id: "main") }
            store.windowDidOpen()
        }
        .onDisappear { store.windowDidClose() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.appDidBecomeActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            store.appDidResignActive()
        }
    }
}

struct MainSplitView: View {
    @Environment(MessagesStore.self) private var store

    var body: some View {
        @Bindable var store = store

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 440)
        } detail: {
            ZStack(alignment: .top) {
                if store.newMessage != nil {
                    NewMessageView()
                } else if let conversation = store.selectedConversation {
                    ConversationView(conversation: conversation)
                        .id(conversation.id)
                } else {
                    ContentUnavailableView(
                        "No Conversation Selected",
                        systemImage: "message",
                        description: Text("Choose a conversation, or press ⌘N to start a new one.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
                }

                if store.phase == .offline || !store.banner.isEmpty {
                    StatusBanner(text: store.banner.isEmpty ? "Waiting for network…" : store.banner)
                        // Clear of the conversation header when there is one.
                        .padding(.top, showsHeader ? ConversationHeader.overhang + 14 : 8)
                }
            }
            // No separate shade (and line) behind the detail's title bar: it would start a few
            // points left of where the sidebar's edge is drawn below it, and the two never line up.
            .toolbarBackground(.hidden, for: .windowToolbar)
            .background(Color(nsColor: .textBackgroundColor).ignoresSafeArea())
            // Leading edge of the detail column, where Apple Messages has it.
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Button {
                        store.isComposingNew = true
                    } label: {
                        Label("New Message", systemImage: "square.and.pencil")
                    }
                    .help("New Message (⌘N)")
                }
            }
        }
        .searchable(text: $store.searchText, placement: .sidebar, prompt: "Search")
        .overlay {
            if let viewer = store.imageViewer {
                ImageViewerOverlay(viewer: viewer)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: store.imageViewer)
    }

    private var showsHeader: Bool {
        store.newMessage == nil && store.selectedConversation != nil
    }
}

struct StatusBanner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 12, weight: .medium))
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .glassSurface(in: Capsule())
    }
}

/// Shown above Google's own UI: pairing instructions, or a way back to Relay.
struct WebModeHeader: View {
    @Environment(MessagesStore.self) private var store

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: store.showWebInterface ? "globe" : "qrcode.viewfinder")
                .font(.system(size: 22))
                .foregroundStyle(Theme.outgoingBubble)
            VStack(alignment: .leading, spacing: 2) {
                if store.showWebInterface {
                    Text("Google Messages Web").font(.headline)
                    Text("You’re viewing Google’s interface directly. Changes sync with Relay.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Connect your phone").font(.headline)
                    Text("On your Android phone open Google Messages, tap your profile picture ▸ Device pairing ▸ QR code scanner, then scan the code below. You can also sign in with your Google account if your phone uses Google account pairing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if store.showWebInterface {
                Button("Back to Relay") { store.showWebInterface = false }
                    .keyboardShortcut(.escape, modifiers: [])
            } else {
                Button("Reload") { store.bridge.reload() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
