import AppKit
import XCTest
@testable import Relay

final class AlertRulesTests: XCTestCase {
    private func conversation(snippet: String = "Hi", unread: Bool = true, fromMe: Bool = false) -> Conversation {
        Conversation(id: "1", name: "Ada", snippet: snippet, timestamp: "", unread: unread, fromMe: fromMe, isGroup: false, avatarURL: nil)
    }

    func testNewSnippetFromSomeoneElseAlerts() {
        XCTAssertTrue(AlertRules.isNewIncoming(conversation(snippet: "New"), previous: conversation(snippet: "Old", unread: false)))
    }

    func testBecomingUnreadAlerts() {
        XCTAssertTrue(AlertRules.isNewIncoming(conversation(unread: true), previous: conversation(unread: false)))
    }

    func testNothingChangedDoesNotAlert() {
        XCTAssertFalse(AlertRules.isNewIncoming(conversation(), previous: conversation()))
    }

    func testYourOwnMessagesNeverAlert() {
        XCTAssertFalse(AlertRules.isNewIncoming(conversation(snippet: "Mine", fromMe: true), previous: conversation(snippet: "Old")))
    }

    func testFirstSightingAlertsOnlyIfUnread() {
        XCTAssertTrue(AlertRules.isNewIncoming(conversation(unread: true), previous: nil))
        XCTAssertFalse(AlertRules.isNewIncoming(conversation(unread: false), previous: nil))
    }
}

final class AttachmentChunksTests: XCTestCase {
    func testChunksRoundTrip() throws {
        let data = Data((0..<10_000).map { UInt8($0 % 251) })
        let chunks = AttachmentChunks.base64Chunks(of: data, chunkSize: 3_000)
        XCTAssertEqual(chunks.count, 4)
        let joined = try chunks.reduce(into: Data()) { $0.append(try XCTUnwrap(Data(base64Encoded: $1))) }
        XCTAssertEqual(joined, data)
    }

    func testEmptyFileStillProducesOneChunk() {
        XCTAssertEqual(AttachmentChunks.base64Chunks(of: Data()), [""])
    }

    func testDefaultChunkSizeNeedsNoBase64Padding() {
        XCTAssertEqual(AttachmentChunks.chunkSize % 3, 0)
    }
}

final class ModelDecodingTests: XCTestCase {
    func testThreadSnapshotDecodesFromBridgeJSON() throws {
        let json = """
        {"type":"thread","payload":{"conversationId":"101","title":"Ada","canSend":true,"typing":false,
         "messages":[
           {"id":"m1","kind":"separator","text":"Today","outgoing":false,"images":[]},
           {"id":"m2","kind":"message","text":"Hello","outgoing":true,"sender":null,"status":"Delivered",
            "timestamp":null,"images":["blob:x"],"time":"7:13 PM","day":"Today",
            "reactions":[{"emoji":"👍","count":1,"from":["Ada"]}]}
         ]}}
        """
        let envelope = try JSONDecoder().decode(BridgeEnvelope<ThreadSnapshot>.self, from: Data(json.utf8))
        XCTAssertEqual(envelope.payload.messages.count, 2)
        XCTAssertEqual(envelope.payload.messages[0].kind, .separator)
        XCTAssertEqual(envelope.payload.messages[1].reactions?.first?.from, ["Ada"])
        XCTAssertFalse(envelope.payload.messages[1].isPending, "pending is local only")
    }

    func testCacheFileRoundTrips() throws {
        let conversation = Conversation(id: "1", name: "Ada", snippet: "Hi", timestamp: "2:45 PM", unread: false,
                                        fromMe: false, isGroup: false, avatarURL: nil)
        let message = Message(id: "m", kind: .message, text: "Hi", outgoing: false, sender: nil, status: nil,
                              timestamp: nil, images: [])
        let file = MessageCacheFile(conversations: [conversation], threads: ["1": [message]])
        let decoded = try JSONDecoder().decode(MessageCacheFile.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(decoded.conversations, [conversation])
        XCTAssertEqual(decoded.threads["1"], [message])
    }

    func testPhaseDecodes() throws {
        let json = #"{"type":"phase","payload":{"phase":"ready","banner":""}}"#
        let envelope = try JSONDecoder().decode(BridgeEnvelope<PhaseSnapshot>.self, from: Data(json.utf8))
        XCTAssertEqual(envelope.payload.phase, .ready)
    }
}

@MainActor
final class StoreHelperTests: XCTestCase {
    func testImageFormatSniffing() {
        XCTAssertEqual(MessagesStore.fileExtension(for: Data([0xFF, 0xD8, 0xFF, 0xE0])), "jpg")
        XCTAssertEqual(MessagesStore.fileExtension(for: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])), "png")
        XCTAssertEqual(MessagesStore.fileExtension(for: Data([0x47, 0x49, 0x46, 0x38])), "gif")
        let webp = Data([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])
        XCTAssertEqual(MessagesStore.fileExtension(for: webp), "webp")
        let heic = Data([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63])
        XCTAssertEqual(MessagesStore.fileExtension(for: heic), "heic")
        XCTAssertEqual(MessagesStore.fileExtension(for: Data()), "jpg", "unknown data falls back to jpg")
    }

    func testImageViewerNavigationFlags() {
        let viewer = ImageViewerState(sources: ["a", "b", "c"], index: 1)
        XCTAssertEqual(viewer.current, "b")
        XCTAssertTrue(viewer.hasPrevious)
        XCTAssertTrue(viewer.hasNext)
        XCTAssertFalse(ImageViewerState(sources: ["a"], index: 0).hasNext)
    }
}

final class MessageLinksTests: XCTestCase {
    func testDetectsWebAddressesEmailsAndPhoneNumbers() {
        XCTAssertTrue(MessageLinks.hasLinks(in: "see https://youtube.com/shorts/abc"))
        XCTAssertTrue(MessageLinks.hasLinks(in: "I found you bean content https://example.com/x?is=1"))
        XCTAssertTrue(MessageLinks.hasLinks(in: "mail me@example.com"))
    }

    func testPlainTextHasNoLinks() {
        XCTAssertFalse(MessageLinks.hasLinks(in: "Lunch tomorrow?"))
        XCTAssertFalse(MessageLinks.hasLinks(in: ""))
    }
}

final class ConversationSearchTests: XCTestCase {
    private let conversations = [
        Conversation(id: "1", name: "Alex Kim", snippet: "See you soon", timestamp: "",
                     unread: false, fromMe: false, isGroup: false, avatarURL: nil),
        Conversation(id: "2", name: "Sam Lee", snippet: "Lunch?", timestamp: "",
                     unread: true, fromMe: false, isGroup: false, avatarURL: nil),
    ]

    private func ids(matching query: String) -> [String] {
        MessagesStore.matching(query, in: conversations).map(\.id)
    }

    func testBlankSearchListsEverything() {
        XCTAssertEqual(ids(matching: "  "), ["1", "2"])
    }

    func testMatchesNameOrSnippetIgnoringCase() {
        XCTAssertEqual(ids(matching: "alex"), ["1"])
        XCTAssertEqual(ids(matching: "LUNCH"), ["2"])
        XCTAssertEqual(ids(matching: "zebra"), [])
    }
}

@MainActor
final class PasteboardAttachmentsTests: XCTestCase {
    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])

    private func files(for contents: [NSPasteboard.PasteboardType: Data]) throws -> [URL] {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        for (type, data) in contents { item.setData(data, forType: type) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try PasteboardAttachments.files(from: pasteboard, savingImagesIn: directory)
    }

    func testCopiedImageBecomesAFileWithTheSameBytes() throws {
        let urls = try files(for: [.png: png])
        XCTAssertEqual(urls.map(\.pathExtension), ["png"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(urls.first)), png)
    }

    func testTextPastesAsTextEvenWithAPictureOfIt() throws {
        XCTAssertEqual(try files(for: [.string: Data("Quarterly totals".utf8)]), [])
        XCTAssertEqual(try files(for: [.string: Data("Quarterly totals".utf8), .png: png]), [])
    }

    func testBrowserImageCopyWithItsAddressAttachesTheImage() throws {
        let address = Data("https://example.com/cat.png".utf8)
        XCTAssertEqual(try files(for: [.string: address, .png: png]).count, 1)
    }

    func testTIFFIsConvertedToPNG() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let urls = try files(for: [.tiff: XCTUnwrap(bitmap.tiffRepresentation)])
        let written = try Data(contentsOf: XCTUnwrap(urls.first))
        XCTAssertEqual(MessagesStore.fileExtension(for: written), "png")
    }
}

final class SpacingFreeTests: XCTestCase {
    func testCollapsesWhitespaceSoSentMessagesMatchTheirPendingCopy() {
        XCTAssertEqual(
            MessagesStore.spacingFree("Are you coming?  If so,\n bring   food "),
            MessagesStore.spacingFree("Are you coming? If so, bring food")
        )
        XCTAssertNotEqual(MessagesStore.spacingFree("Hello"), MessagesStore.spacingFree("hello"))
    }
}
