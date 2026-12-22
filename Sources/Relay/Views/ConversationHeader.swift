import SwiftUI

/// Who you're talking to, centered over the top of the thread as in Apple Messages:
/// a large avatar with the name in a glass capsule overlapping its lower edge.
struct ConversationHeader: View {
    let conversation: Conversation

    /// How far the header reaches below the title bar; the thread is inset by this much.
    static let overhang: CGFloat = 18

    var body: some View {
        VStack(spacing: -5) {
            AvatarView(name: conversation.name, url: conversation.avatarURL,
                       isGroup: conversation.isGroup, size: 44)
            Text(conversation.name)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .glassSurface(in: Capsule())
                .zIndex(1)
        }
        .padding(.top, 4)
        .padding(.horizontal, 60)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
