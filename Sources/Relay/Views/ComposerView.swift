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

        VStack(alignment: .leading, spacing: 8) {
            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(attachments.enumerated()), id: \.offset) { index, name in
                            HStack(spacing: 4) {
                                Label(name, systemImage: "paperclip")
                                    .lineLimit(1)
                                Button {
                                    Task { await store.removeAttachment(at: index, in: conversationID) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Remove \(name)")
                                .accessibilityLabel("Remove \(name)")
                            }
                            .font(.system(size: 11))
                            .padding(.leading, 8)
                            .padding(.trailing, 5)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(.quaternary))
                        }
                    }
                }
                .padding(.leading, 40)
            }

            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    store.presentAttachPanel()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(.quaternary))
                }
                .buttonStyle(.plain)
                .help("Attach photos or files")
                .disabled(!canSend)

                HStack(alignment: .bottom, spacing: 4) {
                    TextField(canSend ? "Text Message" : "Connecting…", text: draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Theme.messageFont)
                        .lineLimit(1...8)
                        .focused($isFocused)
                        .onSubmit(send)
                        .padding(.vertical, 6)

                    if hasContent {
                        Button(action: send) {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 22))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Theme.outgoingBubble)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Send")
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 3)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
                .animation(.spring(duration: 0.2), value: hasContent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
        .onAppear { isFocused = true }
    }

    private func send() {
        guard canSend else { return }
        Task { await store.sendDraft() }
    }
}
