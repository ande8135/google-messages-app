import SwiftUI

struct ComposerView: View {
    let conversationID: String
    let canSend: Bool
    @Environment(MessagesStore.self) private var store
    @FocusState private var isFocused: Bool

    var body: some View {
        let draft = Binding(
            get: { store.drafts[conversationID, default: ""] },
            set: { store.drafts[conversationID] = $0 }
        )
        let attachments = store.pendingAttachments[conversationID] ?? []
        let hasContent = !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty

        GlassGroup {
            VStack(alignment: .leading, spacing: 8) {
                if !attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(attachments.enumerated()), id: \.offset) { index, name in
                                AttachmentChip(name: name) {
                                    Task { await store.removeAttachment(at: index, in: conversationID) }
                                }
                            }
                        }
                    }
                    .padding(.leading, 40)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    ComposerButton(title: "Attach photos or files", systemImage: "plus") {
                        store.presentAttachPanel()
                    }
                    .disabled(!canSend)

                    MessageField(placeholder: canSend ? "Text Message" : "Connecting…", text: draft,
                                 isFocused: $isFocused, onSubmit: send) {
                        if store.attachingTo[conversationID] != nil {
                            ProgressView()
                                .controlSize(.small)
                                .padding(.trailing, 6)
                                .padding(.bottom, 8)
                                .accessibilityLabel("Attaching")
                        } else if hasContent {
                            SendButton(action: send)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .animation(.spring(duration: 0.2), value: hasContent)

                    EmojiButton(isFocused: $isFocused)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .onAppear { isFocused = true }
        .background {
            PasteCatcher {
                isFocused && canSend && store.imageViewer == nil && store.pasteAttachments(to: conversationID)
            }
        }
    }

    private func send() {
        guard canSend else { return }
        Task { await store.sendDraft() }
    }
}
