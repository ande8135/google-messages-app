import SwiftUI

/// Who you're talking to, centered over the top of the thread as in Apple Messages:
/// a large avatar with the name in a glass capsule overlapping its lower edge.
struct ConversationHeader: View {
    let conversation: Conversation

    /// How far the header reaches below the title bar; the thread is inset by this much.
    static let overhang: CGFloat = 26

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
        .padding(.top, 12)
        .padding(.horizontal, 60)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity)
        .background(alignment: .top) { fade }
    }

    /// Fades the thread out as it scrolls up under the title bar, so the header and
    /// toolbar buttons stay readable over messages and photos.
    private var fade: some View {
        let background = Color(nsColor: .textBackgroundColor)
        return LinearGradient(
            stops: [
                .init(color: background, location: 0),
                .init(color: background.opacity(0.85), location: 0.55),
                .init(color: background.opacity(0), location: 1),
            ],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: 104)
        .accessibilityHidden(true)
    }
}
