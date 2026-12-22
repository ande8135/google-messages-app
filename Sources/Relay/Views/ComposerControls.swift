import AppKit
import SwiftUI

// The pieces shared by the composers of an existing conversation and of a new message.

private let composerControlSize: CGFloat = 32

/// A round glass button beside the message field.
struct ComposerButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: composerControlSize, height: composerControlSize)
                .contentShape(Circle())
                .glassSurface(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The capsule-shaped message field, with the send button inside its trailing edge.
struct MessageField<Accessory: View>: View {
    let placeholder: String
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.messageFont)
                .lineLimit(1...8)
                .focused(isFocused)
                .onSubmit(onSubmit)
                .padding(.vertical, 7)

            accessory
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: composerControlSize)
        // Half the one-line height: a capsule until the text wraps.
        .glassSurface(in: RoundedRectangle(cornerRadius: composerControlSize / 2, style: .continuous))
    }
}

struct SendButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 24))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Theme.outgoingBubble)
                .frame(height: composerControlSize)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.return, modifiers: .command)
        .help("Send")
        .accessibilityLabel("Send")
    }
}

/// Opens the system's Emoji & Symbols palette, which types into the focused field.
struct EmojiButton: View {
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        ComposerButton(title: "Emoji & Symbols", systemImage: "face.smiling") {
            isFocused.wrappedValue = true
            // Next turn of the run loop, so the field has focus when the palette opens.
            Task { @MainActor in NSApp.orderFrontCharacterPalette(nil) }
        }
    }
}

/// A file waiting to be sent.
struct AttachmentChip: View {
    let name: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Label(name, systemImage: "paperclip")
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove \(name)")
            .accessibilityLabel("Remove \(name)")
        }
        .font(.system(size: 11))
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .glassSurface(in: Capsule())
    }
}
