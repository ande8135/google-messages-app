import SwiftUI

struct NewConversationSheet: View {
    @Environment(MessagesStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var recipient = ""
    @State private var isWorking = false
    @FocusState private var isFocused: Bool

    private var matches: [Conversation] {
        let query = recipient.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return Array(store.conversations.filter { $0.name.localizedCaseInsensitiveContains(query) }.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Message")
                .font(.title3.weight(.semibold))

            if let share = store.pendingShare {
                Label(Self.describe(share), systemImage: "square.and.arrow.down")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Text("To:").foregroundStyle(.secondary)
                TextField("Name or phone number", text: $recipient)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onSubmit(start)
                    .disabled(isWorking)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.quaternary.opacity(0.6)))

            if !matches.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(matches) { conversation in
                        Button {
                            store.select(conversation.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                AvatarView(name: conversation.name, url: conversation.avatarURL,
                                           isGroup: conversation.isGroup, size: 28)
                                Text(conversation.name)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                if isWorking {
                    ProgressView().controlSize(.small)
                    Text("Starting conversation…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(recipient.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { isFocused = true }
    }

    private static func describe(_ share: MessagesStore.IncomingShare) -> String {
        var parts: [String] = []
        if !share.text.isEmpty { parts.append("“\(share.text.prefix(60))\(share.text.count > 60 ? "…" : "")”") }
        if !share.files.isEmpty { parts.append(share.files.count == 1 ? share.files[0].lastPathComponent : "\(share.files.count) files") }
        return "Sending " + parts.joined(separator: " and ")
    }

    private func start() {
        let value = recipient.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, !isWorking else { return }
        if let exact = matches.first(where: { $0.name.caseInsensitiveCompare(value) == .orderedSame }) {
            store.select(exact.id)
            dismiss()
            return
        }
        isWorking = true
        Task {
            let ok = await store.startConversation(with: value)
            isWorking = false
            if ok { dismiss() }
        }
    }
}
