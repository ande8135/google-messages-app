import SwiftUI

/// Every single-character emoji the system knows, grouped and searchable by name,
/// built from Unicode data so there's no list to maintain.
enum EmojiCatalog {
    struct Entry: Identifiable, Hashable {
        let character: String
        let name: String
        var id: String { character }
    }

    struct Category: Identifiable {
        let title: String
        let symbol: String
        let entries: [Entry]
        var id: String { title }
    }

    private static let groups: [(title: String, symbol: String, ranges: [ClosedRange<UInt32>])] = [
        ("Smileys", "face.smiling", [0x1F600...0x1F64A, 0x1F910...0x1F92F, 0x1F970...0x1F97A, 0x1F9D0...0x1F9D0, 0x1F641...0x1F644, 0x1F4A9...0x1F4A9, 0x1F47B...0x1F47F, 0x1F480...0x1F480, 0x1F916...0x1F916]),
        ("People", "hand.raised", [0x1F446...0x1F450, 0x1F466...0x1F478, 0x1F481...0x1F487, 0x1F64B...0x1F64F, 0x1F440...0x1F445, 0x1F4AA...0x1F4AA, 0x1F590...0x1F596, 0x1F90C...0x1F91F, 0x1F930...0x1F93F, 0x1F9B0...0x1F9BF, 0x1F9D1...0x1F9DF, 0x1F57A...0x1F57A, 0x1F6B6...0x1F6B6, 0x1F3C3...0x1F3C4, 0x1F3CA...0x1F3CC]),
        ("Animals & Nature", "leaf", [0x1F400...0x1F43F, 0x1F980...0x1F9AF, 0x1F330...0x1F344, 0x1F490...0x1F492, 0x1F300...0x1F32C, 0x1F31D...0x1F320, 0x1F54A...0x1F54A, 0x1F577...0x1F578]),
        ("Food & Drink", "fork.knife", [0x1F345...0x1F37F, 0x1F950...0x1F96F, 0x1F9C0...0x1F9CB, 0x1F9C3...0x1F9CB]),
        ("Activities", "sportscourt", [0x1F380...0x1F3D3, 0x1F93A...0x1F94F, 0x1F3F8...0x1F3FA, 0x1F9E8...0x1F9FF, 0x1F52E...0x1F52E, 0x1F3AE...0x1F3B0]),
        ("Travel & Places", "car", [0x1F680...0x1F6FF, 0x1F3E0...0x1F3F7, 0x1F3D4...0x1F3DF, 0x1F5FA...0x1F5FF, 0x1F9ED...0x1F9ED]),
        ("Objects", "lightbulb", [0x1F4A1...0x1F4FF, 0x1F507...0x1F53D, 0x1F5A4...0x1F5FF, 0x1F9E0...0x1F9E7, 0x1FA70...0x1FAFF, 0x231A...0x23FF, 0x2692...0x26AF]),
        ("Symbols", "heart", [0x1F493...0x1F49F, 0x1F500...0x1F506, 0x1F7E0...0x1F7EB, 0x2600...0x27BF, 0x2B00...0x2BFF, 0x1F170...0x1F251, 0x1F004...0x1F004, 0x1F0CF...0x1F0CF]),
    ]

    /// Emoji that default to text style; shown with the emoji variation selector.
    private static let textStyleExtras: [UInt32] = [
        0x2764, 0x263A, 0x2639, 0x270C, 0x261D, 0x270D, 0x2763, 0x2620, 0x2618, 0x2603, 0x2600, 0x2601, 0x2602,
        0x2604, 0x260E, 0x2611, 0x2614, 0x2615, 0x2622, 0x2623, 0x2626, 0x262A, 0x262E, 0x262F, 0x2638, 0x2640,
        0x2642, 0x2660, 0x2663, 0x2665, 0x2666, 0x2668, 0x267B, 0x267F, 0x2692, 0x2694, 0x2696, 0x2697, 0x2699,
        0x269B, 0x269C, 0x26A0, 0x26A7, 0x26B0, 0x26B1, 0x26C8, 0x26CF, 0x26D1, 0x26D3, 0x26E9, 0x26F0, 0x26F1,
        0x26F4, 0x26F7, 0x26F8, 0x26F9, 0x2702, 0x2708, 0x2709, 0x270F, 0x2712, 0x2714, 0x2716, 0x271D, 0x2721,
        0x2733, 0x2734, 0x2744, 0x2747, 0x2753, 0x2757, 0x27A1, 0x2B05, 0x2B06, 0x2B07, 0x1F321, 0x1F324,
        0x1F325, 0x1F326, 0x1F327, 0x1F328, 0x1F329, 0x1F32A, 0x1F32B, 0x1F32C, 0x1F336, 0x1F37D, 0x1F396,
        0x1F397, 0x1F399, 0x1F39A, 0x1F39B, 0x1F3CB, 0x1F3CC, 0x1F3CD, 0x1F3CE, 0x1F441, 0x1F4FD, 0x1F549,
        0x1F54A, 0x1F56F, 0x1F570, 0x1F573, 0x1F574, 0x1F575, 0x1F576, 0x1F587, 0x1F58A, 0x1F58B, 0x1F58C,
        0x1F58D, 0x1F590, 0x1F5A5, 0x1F5A8, 0x1F5B1, 0x1F5B2, 0x1F5BC, 0x1F5C2, 0x1F5C3, 0x1F5C4, 0x1F5D1,
        0x1F5D2, 0x1F5D3, 0x1F5DC, 0x1F5DD, 0x1F5DE, 0x1F5E1, 0x1F5E3, 0x1F5E8, 0x1F5EF, 0x1F5F3, 0x1F5FA,
        0x1F6CB, 0x1F6CD, 0x1F6CE, 0x1F6CF, 0x1F6E0, 0x1F6E1, 0x1F6E2, 0x1F6E3, 0x1F6E4, 0x1F6E5, 0x1F6E9,
    ]

    /// A few everyday words the Unicode names don't contain.
    private static let aliases: [String: String] = [
        "😂": "lol laugh funny haha", "🤣": "lol rofl laugh", "👍": "like yes ok thumbs up", "👎": "dislike no thumbs down",
        "❤️": "love heart", "😍": "love heart eyes", "😢": "sad cry", "😭": "sob cry", "😡": "angry mad", "🙏": "please thanks pray",
        "🔥": "fire hot lit", "🎉": "party celebrate congrats", "👏": "clap applause", "💯": "hundred perfect", "😮": "wow surprised",
        "🙃": "upside down silly", "✅": "check done yes", "❌": "cross no wrong", "🤔": "think hmm",
    ]

    static let categories: [Category] = {
        var buckets = Array(repeating: [Entry](), count: groups.count + 1)
        var seen = Set<UInt32>()
        let scalars: [UInt32] = Array(0x203C...0x3299) + Array(0x1F000...0x1FAFF)
        for value in scalars + textStyleExtras {
            guard seen.insert(value).inserted, let scalar = Unicode.Scalar(value) else { continue }
            let props = scalar.properties
            let isExtra = textStyleExtras.contains(value)
            guard props.isEmojiPresentation || (isExtra && props.isEmoji) else { continue }
            let character = isExtra && !props.isEmojiPresentation ? "\(scalar)\u{FE0F}" : String(scalar)
            let words = (props.name ?? "").lowercased() + " " + (aliases[character] ?? "")
            let index = groups.firstIndex { $0.ranges.contains { $0.contains(value) } } ?? groups.count
            buckets[index].append(Entry(character: character, name: words))
        }
        var result = groups.enumerated().map { index, group in
            Category(title: group.title, symbol: group.symbol, entries: buckets[index])
        }
        result.append(Category(title: "More", symbol: "ellipsis.circle", entries: buckets[groups.count]))
        return result.filter { !$0.entries.isEmpty }
    }()
}

/// Recently used emoji, newest first.
enum RecentEmoji {
    static let key = "recentEmoji"

    static func list(_ raw: String) -> [String] {
        raw.split(separator: " ").map(String.init)
    }

    static func record(_ emoji: String) {
        var items = list(UserDefaults.standard.string(forKey: key) ?? "")
        items.removeAll { $0 == emoji }
        items.insert(emoji, at: 0)
        UserDefaults.standard.set(items.prefix(16).joined(separator: " "), forKey: key)
    }
}

/// A searchable grid of every emoji, with a recents row.
struct EmojiPicker: View {
    let onPick: (String) -> Void
    @State private var query = ""
    @AppStorage(RecentEmoji.key) private var recentRaw = ""

    private let columns = Array(repeating: GridItem(.fixed(34), spacing: 2), count: 8)

    private var matches: [EmojiCatalog.Entry] {
        let terms = query.lowercased().split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }
        return EmojiCatalog.categories.flatMap(\.entries).filter { entry in
            terms.allSatisfy { entry.name.contains($0) || entry.character == $0 }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField("Search emoji", text: $query)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !query.isEmpty {
                        if matches.isEmpty {
                            Text("No emoji match “\(query)”")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .padding(.top, 20)
                                .frame(maxWidth: .infinity)
                        } else {
                            grid(matches.map(\.character))
                        }
                    } else {
                        let recents = RecentEmoji.list(recentRaw)
                        if !recents.isEmpty { section("Frequently Used", recents) }
                        ForEach(EmojiCatalog.categories) { category in
                            section(category.title, category.entries.map(\.character))
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 8 * 36 + 28, height: 320)
    }

    private func section(_ title: String, _ emoji: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            grid(emoji)
        }
    }

    private func grid(_ emoji: [String]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 2) {
            ForEach(emoji, id: \.self) { character in
                Button { onPick(character) } label: {
                    Text(character)
                        .font(.system(size: 22))
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
