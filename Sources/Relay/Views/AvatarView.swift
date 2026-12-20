import AppKit
import SwiftUI

/// Contact photo when Google provides one, otherwise Apple-style gray initials.
struct AvatarView: View {
    let name: String
    let url: String?
    var isGroup = false
    var size: CGFloat = 40

    @State private var loaded: NSImage?

    var body: some View {
        ZStack {
            if let image = loaded ?? AvatarLoader.shared.cached(url) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: url) {
            loaded = AvatarLoader.shared.cached(url)
            guard let url else { return }
            loaded = await AvatarLoader.shared.image(for: url)
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: Theme.avatarGradient, startPoint: .top, endPoint: .bottom)
            if let initials, !isGroup {
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
            } else {
                Image(systemName: isGroup ? "person.2.fill" : "person.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(.white.opacity(0.95))
            }
        }
    }

    private var initials: String? {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" })
            .filter { $0.first?.isLetter == true }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? nil : letters.joined()
    }
}
