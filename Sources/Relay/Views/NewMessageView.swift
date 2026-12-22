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

            VStack(alignment: .leading, spacing: 8) {
                if !files.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(files.enumerated()), id: \.offset) { index, url in
                                HStack(spacing: 4) {
                                    Label(url.lastPathComponent, systemImage: "paperclip").lineLimit(1)
                                    Button {
                                        store.newMessage?.files.remove(at: index)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove \(url.lastPathComponent)")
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
                    Button(action: addFiles) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(.quaternary))
                    }
                    .buttonStyle(.plain)
                    .help("Attach photos or files")

                    HStack(alignment: .bottom, spacing: 4) {
                        TextField("Text Message", text: text, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(Theme.messageFont)
                            .lineLimit(1...8)
                            .focused($isFocused)
                            .onSubmit(send)
                            .padding(.vertical, 6)

                        if store.isStartingNew {
                            ProgressView().controlSize(.small).padding(.trailing, 6).padding(.bottom, 6)
                        } else if hasContent {
                            Button(action: send) {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 22))
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Theme.outgoingBubble)
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(.return, modifiers: .command)
                            .help("Send")
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 3)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { isFocused = true }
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
