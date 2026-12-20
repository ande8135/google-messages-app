import AppKit
import SwiftUI

/// A card under a message that contains a link: the site and address, and with
/// "Show link previews" on, its title and picture. Hover shows the full address.
struct LinkCard: View {
    let url: URL
    @AppStorage(Prefs.showLinkPreviews) private var showPreviews = false
    @State private var preview: LinkPreview?
    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                if let image = preview?.image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 240, height: 126)
                        .clipped()
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let title = preview?.title {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(2)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "link").font(.system(size: 9))
                        Text(MessageLinks.displayHost(url)).lineLimit(1)
                    }
                    .font(.system(size: 11, weight: preview?.title == nil ? .semibold : .regular))
                    .foregroundStyle(preview?.title == nil ? Color.primary : Color.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(width: 240, alignment: .leading)
            }
            .background(Color(nsColor: .controlBackgroundColor).opacity(isHovering ? 1 : 0.85))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(url.absoluteString) // the real destination, before you click
        .accessibilityLabel("Link to \(MessageLinks.displayHost(url))")
        .contextMenu {
            Button("Open in Browser", action: open)
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
        .task(id: showPreviews) {
            preview = showPreviews ? await LinkPreviewLoader.shared.preview(for: url) : nil
        }
    }

    private func open() {
        guard NavigationPolicy.isSafeExternalScheme(url) else { return }
        NSWorkspace.shared.open(url)
    }
}
