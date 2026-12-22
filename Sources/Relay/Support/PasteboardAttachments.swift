import AppKit
import UniformTypeIdentifiers

/// Turns what's on the clipboard into files that can be attached to a message.
enum PasteboardAttachments {
    /// Copied files, or copied images written out as new files. Empty when the clipboard
    /// should paste as ordinary text instead.
    @MainActor
    static func files(from pasteboard: NSPasteboard, savingImagesIn directory: URL = TempFiles.directory) throws -> [URL] {
        // Files first: Finder also puts their names (as text) and icons (as images) on the clipboard.
        let copied = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !copied.isEmpty { return copied.filter { !$0.hasDirectoryPath } }

        // Apps like Word or Excel add a picture of the copied text: the text is what was meant.
        // A lone link is different: browsers add the address to "Copy Image".
        let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !text.isEmpty && !isLink(text) { return [] }

        return try (pasteboard.pasteboardItems ?? []).compactMap { item -> URL? in
            guard let image = imageData(of: item) else { return nil }
            // Unique names: removing an attachment finds its file by name.
            let url = directory.appendingPathComponent("Pasted image \(UUID().uuidString.prefix(8)).\(image.fileExtension)")
            try image.data.write(to: url)
            return url
        }
    }

    /// GIF, PNG and JPEG are kept byte for byte (so GIFs stay animated); anything else,
    /// such as the TIFF many Mac apps copy, becomes a PNG.
    private static func imageData(of item: NSPasteboardItem) -> (data: Data, fileExtension: String)? {
        for (type, fileExtension) in [(UTType.gif, "gif"), (.png, "png"), (.jpeg, "jpg")] {
            if let data = item.data(forType: NSPasteboard.PasteboardType(type.identifier)) {
                return (data, fileExtension)
            }
        }
        guard let type = item.types.first(where: { UTType($0.rawValue)?.conforms(to: .image) == true }),
              let data = item.data(forType: type),
              let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
        else { return nil }
        return (png, "png")
    }

    private static func isLink(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let scheme = URL(string: text)?.scheme?.lowercased() else { return false }
        return ["http", "https", "data"].contains(scheme)
    }
}
