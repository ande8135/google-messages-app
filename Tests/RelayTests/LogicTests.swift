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
    func testFindsWebLinksOnly() {
        let urls = MessageLinks.urls(in: "See https://example.com/a?b=1 and mail me@example.com, or https://example.com/a?b=1 again")
        XCTAssertEqual(urls.map(\.absoluteString), ["https://example.com/a?b=1"])
    }

    func testNoLinks() {
        XCTAssertTrue(MessageLinks.urls(in: "Lunch tomorrow?").isEmpty)
    }

    func testDisplayHostDropsWww() {
        XCTAssertEqual(MessageLinks.displayHost(URL(string: "https://www.example.com/x")!), "example.com")
        XCTAssertEqual(MessageLinks.displayHost(URL(string: "https://youtube.com/shorts/abc")!), "youtube.com")
    }

    func testPublicHttpsSitesArePreviewable() {
        XCTAssertTrue(MessageLinks.isPreviewable(URL(string: "https://youtube.com/shorts/abc")!))
        XCTAssertTrue(MessageLinks.isPreviewable(URL(string: "https://news.example.co.uk/a")!))
    }

    func testLocalAndPrivateTargetsAreNeverFetched() {
        for bad in ["http://example.com", "https://localhost/x", "https://192.168.1.1/admin", "https://10.0.0.5/", "https://[::1]/",
                    "https://printer.local/", "https://nas/", "https://intranet.corp/", "https://127.0.0.1:8080/"] {
            XCTAssertFalse(MessageLinks.isPreviewable(URL(string: bad)!), bad)
        }
    }
}
