import AppKit
import Observation
import UniformTypeIdentifiers

/// App state: mirrors what the bridge scrapes and turns user actions into bridge commands.
@MainActor
@Observable
final class MessagesStore {
    @ObservationIgnored let bridge = MessagesBridge()
    @ObservationIgnored let notifications = NotificationService()

    private(set) var conversations: [Conversation] = []
    private(set) var thread: ThreadSnapshot = .empty
    private(set) var phase: ConnectionPhase = .loading
    private(set) var banner = ""
    private(set) var selectedID: String?

    var searchText = ""
    var showWebInterface = false
    var isComposingNew = false
    var drafts: [String: String] = [:]
    var pendingAttachments: [String: [String]] = [:]
    var errorMessage: String?
    var isAppActive = true

    /// Optimistic bubbles per conversation until Google Messages shows them.
    private var pendingSends: [String: [Message]] = [:]

    /// Opens the main window; set by the root view (SwiftUI's openWindow action).
    @ObservationIgnored var openMainWindow: (() -> Void)?

    @ObservationIgnored private var lastSeen: [String: Conversation] = [:]
    @ObservationIgnored private var hasBaseline = false
    @ObservationIgnored private var lastOlderLoad = Date.distantPast
    @ObservationIgnored private let imageCache = NSCache<NSString, NSImage>()

    init() {
        Prefs.registerDefaults()
        bridge.onConversations = { [weak self] in self?.apply(conversations: $0) }
        bridge.onThread = { [weak self] in self?.apply(thread: $0) }
        bridge.onPhase = { [weak self] snapshot in
            self?.phase = snapshot.phase
            self?.banner = snapshot.banner
        }

        notifications.onOpen = { [weak self] id in self?.reveal(conversationID: id) }
        notifications.onReply = { [weak self] id, text in
            Task { await self?.send(text, to: id) }
        }
        notifications.onMarkRead = { [weak self] id in
            Task { await self?.bridge.openConversation(id) }
        }
        notifications.setUp()
    }

    // MARK: - Derived state

    /// Show Google's own UI: during pairing/sign-in, or when the user asks for it.
    var showsWeb: Bool { showWebInterface || phase == .pairing || phase == .auth }

    var unreadCount: Int { conversations.lazy.filter(\.unread).count }

    var filteredConversations: [Conversation] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return conversations }
        return conversations.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.snippet.localizedCaseInsensitiveContains(query)
        }
    }

    var selectedConversation: Conversation? {
        guard let selectedID else { return nil }
        return conversations.first { $0.id == selectedID }
            ?? Conversation(id: selectedID, name: thread.title ?? "Conversation", snippet: "", timestamp: "",
                            unread: false, fromMe: false, isGroup: false, avatarURL: nil)
    }

    /// The thread for the selected conversation, once the web view has opened it.
    var visibleMessages: [Message]? {
        guard let selectedID, thread.conversationId == selectedID else { return nil }
        return thread.messages + (pendingSends[selectedID] ?? [])
    }

    private func showError(_ message: String) {
        Log.error("Shown to user: \(message)", category: "store")
        errorMessage = message
    }

    // MARK: - Selection

    func select(_ id: String?) {
        guard id != selectedID else { return }
        selectedID = id
        guard let id else { return }
        notifications.clear(conversationID: id)
        Task { await bridge.openConversation(id) }
    }

    func selectAdjacent(_ offset: Int) {
        let list = filteredConversations
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == selectedID } ?? (offset > 0 ? -1 : list.count)
        let next = min(max(index + offset, 0), list.count - 1)
        select(list[next].id)
    }

    func reveal(conversationID: String) {
        showWebInterface = false
        openMainWindow?()
        NSApp.activate()
        select(conversationID)
    }

    func loadOlderMessages() {
        guard Date().timeIntervalSince(lastOlderLoad) > 1.5 else { return }
        lastOlderLoad = Date()
        bridge.loadOlderMessages()
    }

    // MARK: - Sending

    func sendDraft() async {
        guard let id = selectedID else { return }
        let text = (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !(pendingAttachments[id] ?? []).isEmpty else { return }
        drafts[id] = ""
        let ok = await send(text, to: id)
        if !ok { drafts[id] = text }
    }

    @discardableResult
    func send(_ text: String, to id: String) async -> Bool {
        let pending = Message(id: "pending-\(UUID().uuidString)", kind: .message, text: text, outgoing: true,
                              sender: nil, status: "Sending…", timestamp: nil, images: [], isPending: true)
        if !text.isEmpty { pendingSends[id, default: []].append(pending) }
        do {
            try await bridge.send(text, to: id)
            pendingAttachments[id] = nil
            // Fallback cleanup in case the echo is never matched (e.g. text was rewritten).
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.pendingSends[id]?.removeAll { $0.id == pending.id }
            }
            return true
        } catch {
            pendingSends[id]?.removeAll { $0.id == pending.id }
            showError(error.localizedDescription)
            return false
        }
    }

    func startConversation(with recipient: String) async -> Bool {
        do {
            let id = try await bridge.startConversation(with: recipient)
            showWebInterface = false
            selectedID = id
            return true
        } catch {
            showError(error.localizedDescription)
            return false
        }
    }

    // MARK: - Attachments

    func presentAttachPanel() {
        guard selectedID != nil else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .movie, .audio, .pdf, .vCard, .data]
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await attach(urls) }
    }

    func attach(_ urls: [URL]) async {
        guard let id = selectedID, !urls.isEmpty else { return }
        let maxBytes = 100 * 1024 * 1024
        var files: [OutgoingFile] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { continue }
            guard data.count <= maxBytes else {
                showError("\(url.lastPathComponent) is too large to send.")
                continue
            }
            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            files.append(OutgoingFile(name: url.lastPathComponent, mimeType: mime, data: data))
        }
        guard !files.isEmpty else { return }
        do {
            try await bridge.attach(files, to: id)
            pendingAttachments[id, default: []].append(contentsOf: files.map(\.name))
        } catch {
            showError(error.localizedDescription)
        }
    }

    // MARK: - Images

    func image(for source: String) async -> NSImage? {
        if let cached = imageCache.object(forKey: source as NSString) { return cached }
        guard let data = await bridge.imageData(for: source), let image = NSImage(data: data) else { return nil }
        imageCache.setObject(image, forKey: source as NSString)
        return image
    }

    func openImage(_ source: String) async {
        guard let data = await bridge.imageData(for: source) else { return }
        let ext = NSImage(data: data).map { _ in "jpg" } ?? "bin"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Relay-\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: url)
            NSWorkspace.shared.open(url)
        } catch {
            showError(error.localizedDescription)
        }
    }

    // MARK: - Account

    func signOut() async {
        conversations = []
        thread = .empty
        selectedID = nil
        hasBaseline = false
        lastSeen = [:]
        await bridge.signOut()
    }

    // MARK: - Applying bridge snapshots

    private func apply(conversations new: [Conversation]) {
        if hasBaseline {
            for conversation in new where shouldNotify(conversation, previous: lastSeen[conversation.id]) {
                notifications.notify(about: conversation)
            }
        } else if !new.isEmpty {
            hasBaseline = true // first load: remember state, don't alert for history
        }
        lastSeen = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        conversations = new
        NSApp.dockTile.badgeLabel = unreadCount > 0 ? String(unreadCount) : nil
    }

    private func shouldNotify(_ conversation: Conversation, previous: Conversation?) -> Bool {
        guard !conversation.fromMe else { return false }
        let isNew: Bool
        if let previous {
            isNew = previous.snippet != conversation.snippet || (!previous.unread && conversation.unread)
        } else {
            isNew = conversation.unread
        }
        guard isNew else { return false }
        // Don't alert for the conversation the user is looking at.
        let onScreen = isAppActive && !showsWeb && selectedID == conversation.id
        return !onScreen
    }

    private func apply(thread new: ThreadSnapshot) {
        thread = new
        guard let id = new.conversationId else { return }
        if selectedID == nil || showWebInterface { selectedID = id }
        // Drop optimistic bubbles that Google Messages now shows.
        if var pending = pendingSends[id], !pending.isEmpty {
            let recent = new.messages.suffix(15).filter(\.outgoing).map(\.text)
            pending.removeAll { recent.contains($0.text) }
            pendingSends[id] = pending
        }
    }
}
