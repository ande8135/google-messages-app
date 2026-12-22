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
    var showsUnreadOnly = false
    var showWebInterface = false
    var isComposingNew = false
    var drafts: [String: String] = [:] {
        didSet { scheduleSave() }
    }
    /// Names of the files Relay put in Google's box, per conversation (shown in the composer).
    var pendingAttachments: [String: [String]] = [:] {
        didSet {
            for id in pendingAttachmentURLs.keys where pendingAttachments[id] == nil { pendingAttachmentURLs[id] = nil }
        }
    }
    /// The same files' locations, so one can be removed by removing all and attaching the rest again.
    @ObservationIgnored private var pendingAttachmentURLs: [String: [URL]] = [:]
    /// Conversations with a send in progress (a second Return mustn't start another).
    private(set) var sendingTo: Set<String> = []
    /// How many attach operations are running per conversation.
    private(set) var attachingTo: [String: Int] = [:]
    var errorMessage: String?
    /// The in-app photo viewer, when open.
    var imageViewer: ImageViewerState?
    var isAppActive = true

    /// Optimistic bubbles per conversation until Google Messages shows them.
    private var pendingSends: [String: [Message]] = [:]
    /// Last thread seen per conversation (memory only), shown while a conversation reloads.
    private var threadCache: [String: [Message]] = [:]

    /// Opens the main window; set by the root view (SwiftUI's openWindow action).
    @ObservationIgnored var openMainWindow: (() -> Void)?

    @ObservationIgnored private var lastSeen: [String: Conversation] = [:]
    @ObservationIgnored private var hasBaseline = false
    @ObservationIgnored private var lastOlderLoad = Date.distantPast
    /// When the selected conversation was opened, to log how long Google takes.
    @ObservationIgnored private var openStartedAt: (id: String, at: Date)?
    /// Recent conversation load timings, included in Help ▸ Copy Diagnostics.
    @ObservationIgnored private(set) var loadTimings: [String] = []
    /// Conversations opened at least once since launch.
    @ObservationIgnored private var openedSinceLaunch: Set<String> = []
    @ObservationIgnored private let imageCache = NSCache<NSString, NSImage>()
    @ObservationIgnored private var imageSizes: [String: CGSize] = [:]
    @ObservationIgnored private var failedImages: [String: Date] = [:]

    init() {
        Prefs.registerDefaults()
        imageCache.totalCostLimit = 150 * 1024 * 1024
        TempFiles.clear()
        if Prefs.bool(Prefs.keepLocalCopy), let cached = MessageCache.load() {
            conversations = cached.conversations
            threadCache = cached.threads
            // Pick up where you left off: the conversation and unsent drafts.
            drafts = cached.drafts ?? [:]
            if let id = cached.selectedID, cached.conversations.contains(where: { $0.id == id }) {
                selectedID = id
                pendingOpen = id
            }
            Log.info("Loaded \(cached.conversations.count) conversations and \(cached.threads.count) threads from the local copy", category: "cache")
        }
        bridge.onConversations = { [weak self] in self?.apply(conversations: $0) }
        bridge.onThread = { [weak self] in self?.apply(thread: $0) }
        bridge.onPhase = { [weak self] snapshot in
            self?.phase = snapshot.phase
            self?.banner = snapshot.banner
            if snapshot.phase != .ready { self?.pageListSeen = false }
        }

        notifications.onOpen = { [weak self] id in self?.reveal(conversationID: id) }
        notifications.onReply = { [weak self] id, text in
            Task { await self?.reply(text, to: id) }
        }
        notifications.onMarkRead = { [weak self] id in
            Task {
                guard let self else { return }
                // Opening another conversation would drop files waiting in this one's box.
                guard !self.hasAttachmentsWaiting(besides: id) else {
                    Log.info("Skipped Mark as Read: files are waiting to send in another conversation", category: "store")
                    return
                }
                await self.bridge.openConversation(id)
                // Let Google record the read, then go back to what you're looking at (or leave).
                self.restoreView(after: .seconds(2))
            }
        }
        notifications.setUp()
    }

    // MARK: - Derived state

    /// Show Google's own UI: during pairing/sign-in, or when the user asks for it.
    var showsWeb: Bool { showWebInterface || phase == .pairing || phase == .auth }

    /// Unread conversations, not counting ones you've already looked at in Relay:
    /// Google doesn't always mark a conversation read while its page is hidden.
    var unreadCount: Int { conversations.lazy.filter { self.isUnread($0) }.count }

    /// The snippet each conversation showed when you last had it on screen.
    @ObservationIgnored private var seenSnippets: [String: String] = [:]

    func isUnread(_ conversation: Conversation) -> Bool {
        guard conversation.unread else { return false }
        if isLooking && conversation.id == selectedID { return false }
        return seenSnippets[conversation.id] != conversation.snippet
    }

    /// Remembers that the conversation on screen has been seen, then updates the badge.
    private func markSeenAndRefreshBadge() {
        if isLooking, let id = selectedID, let conversation = conversations.first(where: { $0.id == id }) {
            seenSnippets[id] = conversation.snippet
        }
        refreshBadge()
    }

    var filteredConversations: [Conversation] {
        // The open conversation stays listed after reading it, so it doesn't vanish under you.
        let listed = showsUnreadOnly
            ? conversations.filter { $0.id == selectedID || isUnread($0) }
            : conversations
        return Self.matching(searchText, in: listed)
    }

    /// Conversations whose name or last message contains the search text.
    nonisolated static func matching(_ searchText: String, in conversations: [Conversation]) -> [Conversation] {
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
    /// The selected thread: live from the web view, or the last copy seen while
    /// Google Messages is still loading it (so opening a conversation is instant).
    var visibleMessages: [Message]? {
        guard let selectedID else { return nil }
        let pending = pendingSends[selectedID] ?? []
        if thread.conversationId == selectedID, !thread.messages.isEmpty || threadCache[selectedID] == nil {
            return thread.messages + pending
        }
        guard let cached = threadCache[selectedID] else { return nil }
        return cached + pending
    }

    /// True while showing a cached copy of the selected thread.
    var isShowingCachedThread: Bool {
        guard let selectedID else { return false }
        return thread.conversationId != selectedID && threadCache[selectedID] != nil
    }

    private func showError(_ message: String) {
        Log.error("Shown to user: \(message)", category: "store")
        errorMessage = message
    }

    // MARK: - Away / parking

    /// Whatever conversation is open in the hidden Google Messages page gets new
    /// messages marked read instantly. When you're not looking at Relay, leave the
    /// conversation so they stay unread (dock badge, alerts), like Messages does.
    @ObservationIgnored private var parkTask: Task<Void, Never>?
    @ObservationIgnored private var isParked = false
    private(set) var isWindowOpen = true

    private var isLooking: Bool { isAppActive && isWindowOpen && !showsWeb }

    /// The open thread is only read from Google's page while Relay is on screen.
    /// In the background only the conversation list is (it's all alerts need).
    private func updateThreadObservation() {
        bridge.setObservingThread(isAppActive && isWindowOpen)
    }

    func appDidBecomeActive() {
        isAppActive = true
        updateThreadObservation()
        unparkIfLooking()
        markSeenAndRefreshBadge()
    }

    func appDidResignActive() {
        isAppActive = false
        updateThreadObservation()
        markSeenAndRefreshBadge()
        parkIfAway(after: .seconds(2))
    }

    func windowDidOpen() {
        isWindowOpen = true
        updateThreadObservation()
        unparkIfLooking()
        markSeenAndRefreshBadge()
    }

    func windowDidClose() {
        isWindowOpen = false
        updateThreadObservation()
        markSeenAndRefreshBadge()
        parkIfAway()
    }

    private func parkIfAway(after delay: Duration = .zero) {
        parkTask?.cancel()
        parkTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return }
            await self.parkNow()
        }
    }

    private func parkNow() async {
        guard !isLooking else { return }
        // Leaving the conversation would throw away files waiting in Google's composer.
        if hasAttachmentsWaiting(besides: nil) {
            Log.debug("Stayed in the open conversation: attachments are waiting to send", category: "store")
            return
        }
        await bridge.closeConversation()
        isParked = true
        Log.debug("Left the open conversation while away", category: "store")
    }

    /// Files Relay put in Google's box for any conversation other than `id`.
    private func hasAttachmentsWaiting(besides id: String?) -> Bool {
        pendingAttachments.contains { $0.key != id && !$0.value.isEmpty }
    }

    /// After something (a notification reply or Mark as Read) opened another conversation in
    /// Google's page: go back to the one you're looking at, or leave if you're away.
    private func restoreView(after delay: Duration = .zero) {
        parkTask?.cancel()
        parkTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return }
            if self.isLooking, let id = self.selectedID {
                await self.bridge.openConversation(id)
            } else {
                await self.parkNow()
            }
        }
    }

    private func unparkIfLooking() {
        parkTask?.cancel()
        guard isLooking, isParked else { return }
        isParked = false
        if let id = selectedID {
            notifications.clear(conversationID: id)
            Task { await bridge.openConversation(id) }
        }
    }

    // MARK: - Local copy

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// A restored conversation to open in Google's page once it is ready.
    @ObservationIgnored private var pendingOpen: String?

    /// The running store, so app termination can flush the local copy.
    static private(set) var current: MessagesStore?

    static func makeShared() -> MessagesStore {
        let store = MessagesStore()
        current = store
        return store
    }

    /// Writes the local copy immediately (on quit) instead of after the usual delay.
    func saveNow() {
        guard Prefs.bool(Prefs.keepLocalCopy), !conversations.isEmpty else { return }
        saveTask?.cancel()
        MessageCache.save(snapshotForCache())
    }

    private func snapshotForCache() -> MessageCacheFile {
        let recent = conversations.prefix(MessageCache.maxThreads).map(\.id)
        var threads: [String: [Message]] = [:]
        for id in recent {
            if let messages = threadCache[id] { threads[id] = Array(messages.suffix(MessageCache.maxMessagesPerThread)) }
        }
        return MessageCacheFile(
            conversations: conversations, threads: threads,
            selectedID: selectedID, drafts: drafts.filter { !$0.value.isEmpty }
        )
    }

    private func scheduleSave() {
        guard Prefs.bool(Prefs.keepLocalCopy) else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            let file = self.snapshotForCache()
            await Task.detached(priority: .utility) { MessageCache.save(file) }.value
        }
    }

    func clearLocalCopy() {
        saveTask?.cancel()
        MessageCache.clear()
        Log.info("Deleted the local copy of messages", category: "cache")
    }

    // MARK: - Selection

    @ObservationIgnored private var selectTask: Task<Void, Never>?

    func select(_ id: String?) {
        if let id {
            newMessage = nil
            applyPendingShare(to: id)
        }
        guard id != selectedID else { return }
        pendingOpen = nil
        scheduleSave()
        imageViewer = nil
        selectedID = id
        openStartedAt = id.map { (id: $0, at: Date()) }
        markSeenAndRefreshBadge()
        guard let id else { return }
        notifications.clear(conversationID: id)
        let started = Date()
        // A short pause so skimming with the arrow keys only opens where you stop.
        selectTask?.cancel()
        selectTask = Task {
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            let ok = await bridge.openConversation(id)
            if ok { await syncAttachments() }
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            recordTiming("\(shortID(id)): Google switched conversation in \(ms) ms\(ok ? "" : " (failed)")")
        }
    }

    /// Google keeps a conversation's waiting files when you switch away and back, so the names
    /// Relay recorded for other conversations are kept too. When a conversation is opened, its
    /// list is checked against Google's box: the same count keeps the names, an empty box
    /// clears them, and any other count means Google holds files Relay can't name. An
    /// undercounted box is never taken as empty: only "nothing attached at all" clears the list.
    private func syncAttachments() async {
        guard let box = await bridge.boxState() else { return }
        guard let id = box.conversationID else { return }
        let known = pendingAttachments[id]?.count ?? 0
        if !box.filesPresent {
            pendingAttachments[id] = nil
            pendingAttachmentURLs[id] = nil
        } else if box.attachments > 0, box.attachments != known {
            // Files Google kept that Relay no longer has a record of.
            pendingAttachments[id] = (1...box.attachments).map { "Attachment \($0)" }
            pendingAttachmentURLs[id] = nil
        }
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
        // Sending before the files are in Google's box would be refused.
        guard let id = selectedID, !sendingTo.contains(id), attachingTo[id] == nil else { return }
        let text = (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = pendingAttachments[id]?.count ?? 0
        guard !text.isEmpty || attachments > 0 else { return }
        drafts[id] = ""
        let ok = await send(text, to: id, expectedAttachments: attachments)
        if !ok { restoreDraft(text, in: id) }
    }

    /// Puts unsent text back in front of anything typed since, never over it.
    private func restoreDraft(_ text: String, in id: String) {
        guard !text.isEmpty else { return }
        let current = drafts[id] ?? ""
        if current == text { return }
        drafts[id] = current.isEmpty ? text : text + "\n" + current
    }

    /// A reply typed into a notification: text only, so files waiting in that
    /// conversation's box never go out with it. If it can't be sent it is kept as a draft.
    func reply(_ text: String, to id: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !(pendingAttachments[id] ?? []).isEmpty {
            showError("Your reply wasn’t sent: files are waiting to go in that conversation, and they would have gone with it. It’s saved as a draft there.")
        } else if hasAttachmentsWaiting(besides: id) {
            showError("Your reply wasn’t sent: it would have made Google leave a conversation that has files waiting to send. It’s saved as a draft.")
        } else if await send(text, to: id, expectedAttachments: 0) {
            return
        }
        restoreDraft(text, in: id)
    }

    /// Sends `text` plus exactly the `expectedAttachments` files Relay put in Google's box
    /// to conversation `id`. The bridge refuses (and nothing is sent) if anything differs.
    @discardableResult
    func send(_ text: String, to id: String, expectedAttachments: Int) async -> Bool {
        guard !sendingTo.contains(id) else { return false }
        sendingTo.insert(id)
        defer { sendingTo.remove(id) }
        let pending = Message(id: "pending-\(UUID().uuidString)", kind: .message, text: text, outgoing: true,
                              sender: nil, status: "Sending…", timestamp: nil, images: [], isPending: true)
        if !text.isEmpty { pendingSends[id, default: []].append(pending) }
        do {
            try await bridge.send(text, to: id, expectedAttachments: expectedAttachments)
            pendingAttachments[id] = nil
            // A reply from a notification opened another conversation: go back to the one on screen.
            if id != selectedID || !isLooking { restoreView() }
            // Fallback cleanup in case the echo is never matched (e.g. text was rewritten).
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.pendingSends[id]?.removeAll { $0.id == pending.id }
            }
            return true
        } catch MessagesBridge.BridgeError.attachmentsChanged(let expected, let found) {
            pendingSends[id]?.removeAll { $0.id == pending.id }
            // Google dropped the files Relay attached: stop showing them.
            if expected > 0 && found == 0 { pendingAttachments[id] = nil }
            showError(MessagesBridge.BridgeError.attachmentsChanged(expected: expected, found: found).localizedDescription)
            return false
        } catch {
            pendingSends[id]?.removeAll { $0.id == pending.id }
            showError(error.localizedDescription)
            return false
        }
    }

    /// Deletes a conversation through Google's own menu (see `MessagesBridge.deleteConversation`).
    func deleteConversation(_ id: String) async {
        do {
            try await bridge.deleteConversation(id)
            if selectedID == id {
                selectedID = nil
                await bridge.closeConversation()
            }
            threadCache[id] = nil
            pendingSends[id] = nil
            drafts[id] = nil
            pendingAttachments[id] = nil
            seenSnippets[id] = nil
            scheduleSave()
        } catch {
            showError(error.localizedDescription)
        }
    }

    func startConversation(with recipient: String) async -> Bool {
        do {
            let id = try await bridge.startConversation(with: recipient)
            // Google opened another conversation: files waiting elsewhere were dropped.
            for other in pendingAttachments.keys where other != id { pendingAttachments[other] = nil }
            pendingAttachmentURLs = [:]
            showWebInterface = false
            selectedID = id
            pendingOpen = nil
            scheduleSave()
            applyPendingShare(to: id)
            return true
        } catch {
            pendingShare = nil
            showError(error.localizedDescription)
            // Google may already have left the conversation you were in, dropping its files.
            await syncAttachments()
            return false
        }
    }

    // MARK: - Restoring where you left off

    /// The page can't open a conversation until it has loaded; once it has, open
    /// the one restored from last time (if you're looking at Relay; otherwise when you return).
    private func openRestoredConversation() {
        guard let id = pendingOpen, selectedID == id, conversations.contains(where: { $0.id == id }) else { return }
        pendingOpen = nil
        if isLooking {
            Task { await bridge.openConversation(id) }
        } else {
            isParked = true // opened by unparkIfLooking when you come back
        }
    }

    // MARK: - Links, Services and other apps handing Relay something

    /// Text and files to put into a conversation, from an `sms:` link or the Services menu.
    struct IncomingShare {
        var text = ""
        var files: [URL] = []
    }

    var pendingShare: IncomingShare?

    // MARK: - New messages (nothing exists in Google until you send)

    /// A message to someone with no conversation yet. Google Messages creates a
    /// conversation the moment one is started, even unsent, so Relay waits until you send.
    struct NewMessageDraft {
        var recipient: String
        var text = ""
        var files: [URL] = []
    }

    var newMessage: NewMessageDraft?
    private(set) var isStartingNew = false

    /// Opens the existing conversation with `recipient`, or a blank new message to them.
    func beginNewMessage(to recipient: String) {
        let recipient = recipient.trimmingCharacters(in: .whitespaces)
        guard !recipient.isEmpty else { return }
        switch RecipientMatch.match(recipient, among: conversations.map { (id: $0.id, name: $0.name) }) {
        case .one(let id):
            select(id)
            return
        case .several:
            // Never guess between two people with the same name.
            pendingShare = nil
            showError("More than one conversation is named “\(recipient)”. Choose it in the sidebar, or use the phone number.")
            return
        case .none:
            break
        }
        let share = pendingShare
        pendingShare = nil
        select(nil)
        showWebInterface = false
        newMessage = NewMessageDraft(recipient: recipient, text: share?.text ?? "", files: share?.files ?? [])
    }

    func discardNewMessage() {
        newMessage = nil
    }

    func sendNewMessage() async {
        guard let draft = newMessage, !isStartingNew else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !draft.files.isEmpty else { return }
        isStartingNew = true
        defer { isStartingNew = false }
        guard await startConversation(with: draft.recipient), let id = selectedID else { return }
        newMessage = nil
        // Files that didn't attach mean the message isn't what you wrote: keep it as a draft instead.
        if !draft.files.isEmpty, !(await attach(draft.files, to: id)) {
            restoreDraft(text, in: id)
            return
        }
        let attachments = pendingAttachments[id]?.count ?? 0
        if !(await send(text, to: id, expectedAttachments: attachments)) { restoreDraft(text, in: id) }
    }

    /// Brings Relay forward. With a recipient the conversation is opened (or started)
    /// straight away; without one the New Message sheet asks who it is for.
    func receive(_ share: IncomingShare, recipient: String? = nil) {
        guard !share.text.isEmpty || !share.files.isEmpty || recipient != nil else { return }
        showWebInterface = false
        openMainWindow?()
        NSApp.activate()
        pendingShare = share
        if let recipient, !recipient.isEmpty {
            beginNewMessage(to: recipient)
        } else if share.text.isEmpty && share.files.isEmpty {
            pendingShare = nil
        } else {
            isComposingNew = true
        }
    }

    /// Handles `sms:` / `smsto:` links.
    func handle(url: URL) {
        guard let link = SMSLink.parse(url) else {
            Log.info("Ignored a link Relay can't handle: \(url.scheme ?? "?")", category: "store")
            return
        }
        Log.info("Opened an sms link", category: "store")
        receive(IncomingShare(text: link.body ?? ""), recipient: link.recipient)
    }

    /// Puts a pending share into the conversation just chosen: text becomes a draft
    /// (never sent for you), files are attached.
    private func applyPendingShare(to id: String) {
        guard let share = pendingShare else { return }
        pendingShare = nil
        if !share.text.isEmpty {
            let existing = drafts[id] ?? ""
            drafts[id] = existing.isEmpty ? share.text : existing + "\n" + share.text
        }
        if !share.files.isEmpty {
            Task { await attach(share.files, to: id) }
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
        let id = selectedID
        Task { await attach(urls, to: id) }
    }

    /// Attaches copied files or images to the conversation. False if the clipboard
    /// holds neither, so it should paste as text.
    func pasteAttachments(to conversationID: String) -> Bool {
        let urls = pastedFiles()
        guard !urls.isEmpty else { return false }
        Task { await attach(urls, to: conversationID) }
        return true
    }

    /// The same for a message that has no conversation yet: the files wait until you send.
    func pasteIntoNewMessage() -> Bool {
        guard newMessage != nil, !isStartingNew else { return false }
        let urls = pastedFiles()
        newMessage?.files.append(contentsOf: urls)
        return !urls.isEmpty
    }

    private func pastedFiles() -> [URL] {
        do {
            return try PasteboardAttachments.files(from: .general)
        } catch {
            showError("Couldn’t paste that image: \(error.localizedDescription)")
            return []
        }
    }

    /// Puts files into Google's box for the conversation. True if all of them went in.
    @discardableResult
    func attach(_ urls: [URL], to conversationID: String? = nil) async -> Bool {
        guard let id = conversationID ?? selectedID, !urls.isEmpty else { return false }
        attachingTo[id, default: 0] += 1
        defer {
            let remaining = attachingTo[id, default: 1] - 1
            attachingTo[id] = remaining > 0 ? remaining : nil
        }
        // Read from disk off the main thread: these can be large.
        let (files, tooLarge) = await Task.detached(priority: .userInitiated) { () -> ([OutgoingFile], [String]) in
            let maxBytes = 100 * 1024 * 1024
            var files: [OutgoingFile] = []
            var tooLarge: [String] = []
            for url in urls {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard size <= maxBytes else { tooLarge.append(url.lastPathComponent); continue }
                guard let data = try? Data(contentsOf: url) else { continue }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                files.append(OutgoingFile(name: url.lastPathComponent, mimeType: mime, data: data))
            }
            return (files, tooLarge)
        }.value
        for name in tooLarge { showError("\(name) is too large to send (limit 100 MB).") }
        guard !files.isEmpty else { return false }
        // Attaching opens the conversation in Google's page. If you've moved on while the files
        // loaded, that would pull the page back and mark its new messages read unseen.
        guard id == selectedID else {
            showError("Files weren’t attached: you switched conversations while they were loading.")
            return false
        }
        do {
            try await bridge.attach(files, to: id)
            let attachedURLs = urls.filter { url in files.contains { $0.name == url.lastPathComponent } }
            pendingAttachments[id, default: []].append(contentsOf: files.map(\.name))
            pendingAttachmentURLs[id, default: []].append(contentsOf: attachedURLs)
            return tooLarge.isEmpty && files.count == urls.count
        } catch {
            showError(error.localizedDescription)
            return false
        }
    }

    /// The six reactions Google Messages for web supports (its popup has no others).
    static let reactionChoices = ["👍", "❤️", "😂", "😮", "😢", "😡"]

    func react(_ emoji: String, to message: Message) async {
        guard let id = selectedID, !message.isPending, message.kind == .message else { return }
        do {
            try await bridge.react(with: emoji, toMessage: message.id, in: id)
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// Removes one file: Google's box is emptied and the other files are attached again,
    /// so the wrong file can never be the one removed.
    func removeAttachment(at index: Int, in conversationID: String) async {
        let id = conversationID
        guard let names = pendingAttachments[id], names.indices.contains(index) else { return }
        let urls = pendingAttachmentURLs[id] ?? []
        let removedName = names[index]
        // Files Relay no longer has locations for can't be put back after emptying the box.
        if urls.count != names.count, names.count > 1 {
            showError("Relay can’t remove just one of these files any more. Use View ▸ Show Google Messages Web to remove it, or remove all and attach again.")
            return
        }
        guard await bridge.removeAttachments(in: id) else {
            showError("Couldn’t remove \(removedName) from Google Messages. Use View ▸ Show Google Messages Web to remove it there.")
            return
        }
        pendingAttachments[id] = nil
        var keep = urls
        if let at = keep.firstIndex(where: { $0.lastPathComponent == removedName }) { keep.remove(at: at) }
        guard !keep.isEmpty else { return }
        if !(await attach(keep, to: id)) {
            showError("Removed \(removedName), but couldn’t put the other files back. Attach them again.")
        }
    }

    // MARK: - Images

    /// A photo already in memory, so a row that scrolls back into view can show it at once
    /// (a placeholder first would change the row's height and make the thread jump).
    func cachedImage(for source: String) -> NSImage? {
        imageCache.object(forKey: source as NSString)
    }

    /// The size a photo had when it was last shown, to size its placeholder the same.
    func knownImageSize(for source: String) -> CGSize? {
        imageSizes[source]
    }

    /// A photo that couldn't be loaded stays hidden for a while (not retried on every rebuilt row,
    /// which would make the row pop in and out), then may be tried again.
    func hasFailedImage(_ source: String) -> Bool {
        guard let when = failedImages[source] else { return false }
        return Date.now.timeIntervalSince(when) < 30
    }

    /// Loads photos one at a time in the background so scrolling never waits on them.
    func prefetchImages(_ sources: [String]) async {
        for source in sources.prefix(60) {
            if Task.isCancelled { return }
            if imageCache.object(forKey: source as NSString) != nil || hasFailedImage(source) { continue }
            _ = await image(for: source)
        }
    }

    func image(for source: String) async -> NSImage? {
        if let cached = imageCache.object(forKey: source as NSString) { return cached }
        if hasFailedImage(source) { return nil }
        guard let data = await bridge.imageData(for: source), let image = NSImage(data: data) else {
            failedImages[source] = .now
            return nil
        }
        imageCache.setObject(image, forKey: source as NSString, cost: data.count)
        imageSizes[source] = image.size
        return image
    }

    // MARK: - Photo viewer

    /// Opens the viewer on `source`, with every photo in the thread reachable by ← →.
    func showImage(_ source: String) {
        let all = (visibleMessages ?? []).flatMap(\.images)
        let sources = all.contains(source) ? all : [source]
        imageViewer = ImageViewerState(sources: sources, index: sources.firstIndex(of: source) ?? 0)
    }

    func stepImage(_ offset: Int) {
        guard var viewer = imageViewer else { return }
        viewer.index = min(max(viewer.index + offset, 0), viewer.sources.count - 1)
        imageViewer = viewer
    }

    func closeImageViewer() {
        imageViewer = nil
    }

    func copyImage(_ source: String) async {
        guard let image = await image(for: source) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    func saveImage(_ source: String) async {
        guard let data = await bridge.imageData(for: source) else {
            showError("Couldn’t load that photo.")
            return
        }
        let ext = Self.fileExtension(for: data)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Photo.\(ext)"
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url)
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// Guesses the image format from its first bytes (blob: URLs carry no file name).
    static func fileExtension(for data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        if bytes.count >= 12, bytes[0...3] == [0x52, 0x49, 0x46, 0x46], bytes[8...11] == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if bytes.count >= 12, bytes[4...7] == [0x66, 0x74, 0x79, 0x70] {
            let brand = String(decoding: bytes[8...11], as: UTF8.self)
            return ["heic", "heix", "mif1", "msf1"].contains(brand) ? "heic" : "mp4"
        }
        return "jpg"
    }

    func openImage(_ source: String) async {
        guard let data = await bridge.imageData(for: source) else { return }
        let ext = Self.fileExtension(for: data)
        let url = TempFiles.directory.appendingPathComponent("Photo-\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: url)
            NSWorkspace.shared.open(url)
        } catch {
            showError(error.localizedDescription)
        }
    }

    // MARK: - Account

    func signOut() async {
        clearLocalCopy()
        TempFiles.clear()
        Log.clearFiles()
        notifications.removeAll()
        seenSnippets = [:]
        threadCache = [:]
        pendingSends = [:]
        drafts = [:]
        pendingAttachments = [:]
        loadTimings = []
        NSApp.dockTile.badgeLabel = nil
        conversations = []
        thread = .empty
        selectedID = nil
        hasBaseline = false
        lastSeen = [:]
        await bridge.signOut()
    }

    // MARK: - Applying bridge snapshots

    /// True once the page has delivered a real (non-empty) list since it last (re)loaded.
    @ObservationIgnored private var pageListSeen = false

    private func apply(conversations new: [Conversation]) {
        // A reloading page reports an empty list: that is "not loaded yet", not "no conversations".
        // Taking it would erase the local copy and make every unread conversation look new.
        if new.isEmpty, !pageListSeen, !conversations.isEmpty { return }
        if !new.isEmpty { pageListSeen = true }
        if hasBaseline {
            for conversation in new where shouldNotify(conversation, previous: lastSeen[conversation.id]) {
                notifications.notify(about: conversation)
            }
        } else if !new.isEmpty {
            hasBaseline = true // first load: remember state, don't alert for history
        }
        lastSeen = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        conversations = new
        openRestoredConversation()
        scheduleSave()
        markSeenAndRefreshBadge()
    }

    func refreshBadge() {
        let badge = unreadCount > 0 ? String(unreadCount) : nil
        if NSApp.dockTile.badgeLabel != badge {
            NSApp.dockTile.badgeLabel = badge
            Log.info("Dock badge: \(badge ?? "none") (\(unreadCount) unread)", category: "store")
        }
    }

    private func shouldNotify(_ conversation: Conversation, previous: Conversation?) -> Bool {
        guard AlertRules.isNewIncoming(conversation, previous: previous) else { return false }
        // Don't alert for the conversation the user is looking at.
        let onScreen = isLooking && selectedID == conversation.id
        Log.info(
            "New message in \(conversation.id) (unread: \(conversation.unread), app active: \(isAppActive), on screen: \(onScreen)) → \(onScreen ? "no alert" : "alert")",
            category: "store"
        )
        return !onScreen
    }

    private func recordTiming(_ line: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        loadTimings.append("\(stamp)  \(line)")
        if loadTimings.count > 30 { loadTimings.removeFirst(loadTimings.count - 30) }
    }

    /// The last few characters of a conversation ID: enough to tell them apart.
    /// Text with every run of whitespace (spaces, tabs, line breaks) reduced to one space.
    nonisolated static func spacingFree(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func shortID(_ id: String) -> String { "…" + id.suffix(6) }

    private func apply(thread new: ThreadSnapshot) {
        thread = new
        guard let id = new.conversationId else { return }
        if let started = openStartedAt, started.id == id, !new.messages.isEmpty {
            let ms = Int(Date().timeIntervalSince(started.at) * 1000)
            Log.info("Conversation \(id) showed \(new.messages.count) messages \(ms) ms after opening", category: "store")
            let visit = openedSinceLaunch.contains(id) ? "opened before" : "first open since launch"
            let cached = threadCache[id] != nil ? "local copy shown" : "no local copy"
            recordTiming("\(shortID(id)): \(new.messages.count) messages arrived \(ms) ms after click (\(visit), \(cached))")
            openedSinceLaunch.insert(id)
            openStartedAt = nil
        }
        if !new.messages.isEmpty {
            threadCache[id] = new.messages
            scheduleSave()
            if threadCache.count > 40, let evict = threadCache.keys.first(where: { $0 != id && $0 != selectedID }) {
                threadCache[evict] = nil
            }
        }
        // Follow the page only while Google's own interface is on screen: otherwise a
        // just-deleted conversation, or the previous one, would come back.
        if showWebInterface, newMessage == nil { selectedID = id }
        // Drop optimistic bubbles that Google Messages now shows.
        if var pending = pendingSends[id], !pending.isEmpty {
            // Google's copy has its spacing collapsed, so compare without regard to spacing.
            let recent = Set(new.messages.suffix(15).filter(\.outgoing).map { Self.spacingFree($0.text) })
            pending.removeAll { recent.contains(Self.spacingFree($0.text)) }
            pendingSends[id] = pending
        }
    }
}


struct ImageViewerState: Equatable {
    var sources: [String]
    var index: Int

    var current: String { sources[index] }
    var hasPrevious: Bool { index > 0 }
    var hasNext: Bool { index < sources.count - 1 }
}


/// Photos opened in other apps (Preview) are written here, and cleared on launch and when unpairing.
enum TempFiles {
    static var directory: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RelayPhotos", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    static func clear() {
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("RelayPhotos", isDirectory: true))
    }
}
