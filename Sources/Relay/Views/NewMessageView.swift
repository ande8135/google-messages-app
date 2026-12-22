import AppKit
import SwiftUI

/// A message to someone you have no conversation with yet. Nothing is created in
/// Google Messages until you press Send (Google makes a conversation as soon as
/// one is started, even if nothing is ever sent).
struct NewMessageView: View {
    @Environment(MessagesStore.self) private var store
    @FocusState private var isFocused: Bool

    private var recipient: String { store.newMessage?.recipient ?? "" }
    private var files: [URL] { store.newMessage?.files ?? [] }

    var body: some View {
        let text = Binding(
            get: { store.newMessage?.text ?? "" },
            set: { store.newMessage?.text = $0 }
        )
        let hasContent = !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("To:").foregroundStyle(.secondary)
                Text(recipient).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Discard") { store.discardNewMessage() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .disabled(store.isStartingNew)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }

            ContentUnavailableView(
                "New Message",
                systemImage: "square.and.pencil",
                description: Text("The conversation with \(recipient) is created when you send.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            GlassGroup {
                VStack(alignment: .leading, spacing: 8) {
                    if !files.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Array(files.enumerated()), id: \.offset) { index, url in
                                    AttachmentChip(name: url.lastPathComponent) {
                                        store.newMessage?.files.remove(at: index)
                                    }
                                }
                            }
                        }
                        .padding(.leading, 40)
                    }

                    HStack(alignment: .bottom, spacing: 8) {
                        ComposerButton(title: "Attach photos or files", systemImage: "plus", action: addFiles)

                        MessageField(placeholder: "Text Message", text: text, isFocused: $isFocused, onSubmit: send) {
                            if store.isStartingNew {
                                ProgressView().controlSize(.small).padding(.trailing, 6).padding(.bottom, 8)
                            } else if hasContent {
                                SendButton(action: send)
                            }
                        }

                        EmojiButton(isFocused: $isFocused)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { isFocused = true }
        .background {
            PasteCatcher { isFocused && store.pasteIntoNewMessage() }
        }
    }

    private func send() {
        Task { await store.sendNewMessage() }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        store.newMessage?.files.append(contentsOf: panel.urls)
    }
}
