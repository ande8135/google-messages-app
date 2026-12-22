import AppKit
import Network
import WebKit

/// Owns the (normally invisible) WKWebView running Google Messages for Web,
/// injects bridge.js, decodes its events and exposes typed async commands.
@MainActor
final class MessagesBridge: NSObject {
    static let homeURL = URL(string: "https://messages.google.com/web/conversations")!
    /// Appended to WebKit's user agent so Google treats the view as Safari
    /// (Google Messages and Google sign-in refuse unknown embedded browsers).
    private static let safariUserAgentSuffix = "Version/18.2 Safari/605.1.15"

    let webView: WKWebView
    /// Relay's scripts run in their own JavaScript world: the page (Google's scripts,
    /// or anything a link might load) can't see `window.__relay` or the message channel.
    private static let world = WKContentWorld.world(name: "relay")

    var onConversations: (([Conversation]) -> Void)?
    var onThread: ((ThreadSnapshot) -> Void)?
    var onPhase: ((PhaseSnapshot) -> Void)?

    private var retryTask: Task<Void, Never>?
    private var retryCount = 0
    private var lastPhase: ConnectionPhase = .loading
    private var pathMonitor: NWPathMonitor?
    private var wakeObserver: NSObjectProtocol?
    private var networkWasDown = false
    private var parkingWindow: NSWindow?

    override init() {
        Prefs.registerDefaults()
        let config = WKWebViewConfiguration()
        // The default persistent store keeps the pairing/session across launches
        // (~/Library/WebKit/<bundle id>).
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = Self.safariUserAgentSuffix
        // Keep the page fully running while the window is hidden or closed, so
        // new messages are still observed and notified.
        config.preferences.inactiveSchedulingPolicy = .none
        config.preferences.isElementFullscreenEnabled = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let controller = WKUserContentController()
        config.userContentController = controller
        webView = WKWebView(frame: .zero, configuration: config)

        super.init()

        controller.add(ScriptMessageProxy(self), contentWorld: Self.world, name: "relay")
        // The file-dialog interception has to patch the page's own prototypes.
        controller.addUserScript(WKUserScript(
            source: ResourceLoader.text(named: "page-shim", ext: "js"),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: Self.themeInstallerScript(),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: ResourceLoader.text(named: "bridge", ext: "js"),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: Self.world
        ))

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        // The Web Inspector can see the signed-in session, so it is off in release
        // builds. To fix selectors: `defaults write app.relay.messages allowWebInspector -bool YES`,
        // relaunch, then Safari ▸ Develop ▸ <Mac> ▸ Relay.
        #if DEBUG
        webView.isInspectable = true
        #else
        webView.isInspectable = UserDefaults.standard.bool(forKey: "allowWebInspector")
        #endif
        webView.load(URLRequest(url: Self.homeURL))
        startWatchingConnectivity()
    }

    // MARK: - Reconnecting

    /// After sleep, or when the network returns, Google's page often sits on
    /// "trying to reconnect" or an error. If it isn't connected a few seconds
    /// later, reload it.
    private func startWatchingConnectivity() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.recoverIfNotConnected(reason: "wake from sleep") }
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                if up, self.networkWasDown { self.recoverIfNotConnected(reason: "network returned") }
                self.networkWasDown = !up
            }
        }
        monitor.start(queue: DispatchQueue(label: "relay.network"))
        pathMonitor = monitor
    }

    private func recoverIfNotConnected(reason: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            // Never reload while you're signing in or pairing: it would reset what you entered.
            guard let self, self.lastPhase == .loading || self.lastPhase == .offline else { return }
            Log.info("Not connected 4 s after \(reason); reloading Google Messages", category: "web")
            self.reload()
        }
    }

    // MARK: - Commands

    func reload() {
        retryTask?.cancel()
        lastPhase = .loading
        webView.load(URLRequest(url: Self.homeURL))
    }

    func setWebTheme(enabled: Bool) {
        webView.evaluateJavaScript("document.documentElement.classList.toggle('relay-theme', \(enabled))")
    }

    // MARK: One page action at a time

    /// Every action that changes what Google's page shows or does (open, close, send,
    /// attach, react, delete, start) runs alone, in order. Without this, a conversation
    /// switch could land between typing a message and pressing Send, and the press
    /// would reach whichever conversation was open by then.
    private var actionRunning = false
    private var actionQueue: [CheckedContinuation<Void, Never>] = []

    private func exclusive<T>(_ body: () async throws -> T) async rethrows -> T {
        if actionRunning {
            await withCheckedContinuation { actionQueue.append($0) }
        } else {
            actionRunning = true
        }
        defer {
            if actionQueue.isEmpty { actionRunning = false } else { actionQueue.removeFirst().resume() }
        }
        return try await body()
    }

    @discardableResult
    func openConversation(_ id: String) async -> Bool {
        await exclusive {
            // A newer selection replaced this one while it waited: don't open it at all.
            guard !Task.isCancelled else { return false }
            return (try? await call("openConversation", "openConversation(id)", ["id": id])) as? Bool ?? false
        }
    }

    /// Leaves the open conversation so Google doesn't mark new messages read.
    func closeConversation() async {
        await exclusive {
            _ = try? await call("closeConversation", "closeConversation()", logFailures: false)
        }
    }

    /// Sends exactly `text`, with exactly `expectedAttachments` attachments (the ones
    /// Relay put in Google's box), to `conversationID`, or nothing at all.
    func send(_ text: String, to conversationID: String, expectedAttachments: Int) async throws {
        try await exclusive {
            Log.info("Sending \(text.count) characters and \(expectedAttachments) attachment(s) to conversation \(conversationID)", category: "bridge")
            let result = try await call(
                "sendMessage",
                "sendMessage(id, body, { trustedFallback: true, expectedAttachments: expected })",
                ["id": conversationID, "body": text, "expected": expectedAttachments]
            )
            guard let state = result as? [String: Any] else { return }
            if (state["refused"] as? String) == "attachments" {
                let found = (state["found"] as? NSNumber)?.intValue ?? 0
                throw BridgeError.attachmentsChanged(expected: expectedAttachments, found: found)
            }
            guard (state["needsTrustedInput"] as? Bool) == true else { return }
            let baseline = SendBaseline(
                conversationID: conversationID,
                text: text,
                expectedAttachments: expectedAttachments,
                tail: state["tailBefore"] as? String ?? "",
                hadText: (state["hadText"] as? Bool) ?? !text.isEmpty,
                attachments: (state["attachmentsBefore"] as? NSNumber)?.intValue ?? 0
            )
            defer { Task { @MainActor in _ = try? await self.call("endSend", "endSend()", logFailures: false) } }
            try await sendWithRealInput(baseline)
        }
    }

    /// What Google's composer held before Send, to tell when it has really sent,
    /// and to check nothing changed before any real click or key press.
    struct SendBaseline {
        var conversationID: String
        var text: String
        var expectedAttachments: Int
        /// Id of the newest message before sending; a send is a new outgoing message after it.
        var tail: String
        var hadText: Bool
        var attachments: Int
    }

    /// Reacts to (or, if already yours, un-reacts) a message with an emoji.
    /// Google builds its react button only for a real mouse hover, so the
    /// pointer is moved over the message with real events.
    func react(with emoji: String, toMessage messageID: String, in conversationID: String) async throws {
        try await exclusive { try await reactNow(with: emoji, toMessage: messageID, in: conversationID) }
    }

    private func reactNow(with emoji: String, toMessage messageID: String, in conversationID: String) async throws {
        let window = hostWindow()
        func point(_ value: Any?) -> CGPoint? {
            guard let d = value as? [String: Any],
                  let x = (d["x"] as? NSNumber)?.doubleValue,
                  let y = (d["y"] as? NSNumber)?.doubleValue else { return nil }
            return CGPoint(x: x, y: y)
        }

        // 1. Scroll to the message and hover it for real.
        let target = try await call(
            "reactPrepare", "reactPrepare(conversationId, messageId)",
            ["conversationId": conversationID, "messageId": messageID]
        )
        guard let hover = point(target) else { throw BridgeError.unexpectedResult }
        moveMouse(toPagePoint: CGPoint(x: hover.x - 6, y: hover.y), in: window)
        moveMouse(toPagePoint: hover, in: window)
        try? await Task.sleep(for: .milliseconds(350))

        // 2. Open Google's reaction menu.
        var opened = try await call("reactOpen", "reactOpen(messageId)", ["messageId": messageID]) as? [String: Any]
        if (opened?["found"] as? Bool) != true, let again = point(opened?["point"]) {
            // No button yet: sweep the pointer across the message, like a person would, and look again.
            Log.info("react: no button after hover; sweeping the pointer across the message", category: "bridge")
            for dx in [-40.0, -20, 0, 20, 40, 20, 0] {
                moveMouse(toPagePoint: CGPoint(x: again.x + dx, y: again.y), in: window)
                try? await Task.sleep(for: .milliseconds(60))
            }
            try? await Task.sleep(for: .milliseconds(300))
            opened = try await call("reactOpen", "reactOpen(messageId)", ["messageId": messageID]) as? [String: Any]
        }
        guard (opened?["found"] as? Bool) == true else {
            throw BridgeError.reaction("Google Messages didn’t show a reaction button for this message. Details are in Help ▸ Show Log File.")
        }
        if (opened?["menuOpen"] as? Bool) != true {
            // Only a visible, unobstructed button is clicked for real.
            guard let opener = point(opened?["opener"]) else {
                throw BridgeError.reaction("Google’s reaction menu didn’t open.")
            }
            Log.info("react: scripted click did not open the menu; clicking for real", category: "bridge")
            moveMouse(toPagePoint: opener, in: window)
            click(atPagePoint: opener, in: window)
            guard (try await call("reactMenuReady", "reactMenuReady()") as? Bool) == true else {
                throw BridgeError.reaction("Google’s reaction menu didn’t open.")
            }
        }

        // 3. Choose the emoji.
        let picked = try await call(
            "reactPick", "reactPick(messageId, emoji, true)",
            ["messageId": messageID, "emoji": emoji]
        ) as? [String: Any]
        if (picked?["done"] as? Bool) == true { return }
        guard let option = point(picked?["option"]) else { throw BridgeError.unexpectedResult }
        Log.info("react: scripted click did not apply; clicking \(emoji) for real", category: "bridge")
        moveMouse(toPagePoint: option, in: window)
        click(atPagePoint: option, in: window)
        guard (try await call("reactApplied", "reactApplied(messageId)", ["messageId": messageID]) as? Bool) == true else {
            throw BridgeError.reaction("Clicked the reaction, but Google Messages didn’t apply it.")
        }
    }

    /// Deletes a conversation with Google's own ⋮ menu (its "Move to trash"): hover
    /// for real so the menu button exists, open the menu, choose it and confirm if asked. Real clicks are the fallback for each step.
    func deleteConversation(_ conversationID: String) async throws {
        try await exclusive { try await deleteNow(conversationID) }
    }

    private func deleteNow(_ conversationID: String) async throws {
        let window = hostWindow()
        func point(_ value: Any?) -> CGPoint? {
            guard let d = value as? [String: Any],
                  let x = (d["x"] as? NSNumber)?.doubleValue,
                  let y = (d["y"] as? NSNumber)?.doubleValue else { return nil }
            return CGPoint(x: x, y: y)
        }

        guard let hover = point(try await call("deletePrepare", "deletePrepare(id)", ["id": conversationID])) else {
            throw BridgeError.unexpectedResult
        }
        moveMouse(toPagePoint: CGPoint(x: hover.x - 6, y: hover.y), in: window)
        moveMouse(toPagePoint: hover, in: window)
        try? await Task.sleep(for: .milliseconds(350))

        var opened = try await call("deleteOpen", "deleteOpen(id)", ["id": conversationID]) as? [String: Any]
        if (opened?["found"] as? Bool) != true, let again = point(opened?["point"]) {
            for dx in [-30.0, -10, 10, 30, 10] {
                moveMouse(toPagePoint: CGPoint(x: again.x + dx, y: again.y), in: window)
                try? await Task.sleep(for: .milliseconds(60))
            }
            try? await Task.sleep(for: .milliseconds(300))
            opened = try await call("deleteOpen", "deleteOpen(id)", ["id": conversationID]) as? [String: Any]
        }
        guard (opened?["found"] as? Bool) == true else {
            throw BridgeError.action("Google Messages didn’t show a menu for this conversation. Use View ▸ Show Google Messages Web. Details are in Help ▸ Show Log File.")
        }
        // A point only when the ⋮ button is visible and on top (it's 0×0 until hovered).
        let opener = point(opened?["opener"])
        if (opened?["menuOpen"] as? Bool) != true {
            func menuIsOpen() async -> Bool {
                (try? await call("deleteMenuOpen", "deleteMenuOpen()", logFailures: false)) as? Bool ?? false
            }
            // The scripted press may just be slow; a second click would close the menu again.
            try? await Task.sleep(for: .milliseconds(400))
            if !(await menuIsOpen()), let opener {
                Log.info("delete: scripted click did not open the menu; clicking for real", category: "bridge")
                moveMouse(toPagePoint: opener, in: window)
                click(atPagePoint: opener, in: window)
                try? await Task.sleep(for: .milliseconds(500))
            }
            if !(await menuIsOpen()) {
                // Last resort: focus the button and press a real Return key.
                Log.info("delete: real click did not open the menu; trying the keyboard", category: "bridge")
                let previousResponder = window.firstResponder
                window.makeFirstResponder(webView)
                if (try? await call("deleteFocusOpener", "deleteFocusOpener()", logFailures: false)) as? Bool == true {
                    pressReturn(in: window)
                }
                try? await Task.sleep(for: .milliseconds(500))
                window.makeFirstResponder(previousResponder)
            }
        }

        var step = try await call("deleteChoose", "deleteChoose(id)", ["id": conversationID]) as? [String: Any]
        for _ in 0..<2 where (step?["done"] as? Bool) != true {
            guard let option = point(step?["option"]) else { break }
            Log.info("delete: scripted click did not apply at the \(step?["stage"] as? String ?? "?") step; clicking for real", category: "bridge")
            moveMouse(toPagePoint: option, in: window)
            click(atPagePoint: option, in: window)
            step = try await call("deleteChoose", "deleteChoose(id)", ["id": conversationID]) as? [String: Any]
        }
        guard (step?["done"] as? Bool) == true else {
            throw BridgeError.action("Google Messages couldn’t confirm the conversation was deleted. Check Google Messages (View ▸ Show Google Messages Web) before trying again.")
        }
        Log.info("delete: conversation deleted", category: "bridge")
    }

    /// What Google's message box holds right now, and for which conversation (nil: none is open).
    struct BoxState {
        var conversationID: String?
        /// Previews Relay could count (can miss some).
        var attachments: Int
        /// Whether anything at all seems to be attached (a count of 0 can still be true).
        var filesPresent: Bool
    }

    func boxState() async -> BoxState? {
        await exclusive { () async -> BoxState? in
            guard let state = try? await call("sendState", "sendState()", logFailures: false) as? [String: Any] else { return nil }
            let count = (state["attachments"] as? NSNumber)?.intValue ?? 0
            return BoxState(
                conversationID: state["conversationId"] as? String,
                attachments: count,
                filesPresent: (state["filesPresent"] as? Bool) ?? (count > 0)
            )
        }
    }

    /// Removes every pending attachment from Google's box in `conversationID`.
    /// (Google's previews can't be matched to Relay's list reliably, so never one by position.)
    /// Returns false if Google offered no way to.
    func removeAttachments(in conversationID: String) async -> Bool {
        await exclusive {
            let result = try? await call("removeAttachments", "removeAttachments(id)", ["id": conversationID])
            return (result as? Bool) ?? false
        }
    }

    // MARK: - Real input fallback

    /// Google ignores scripted clicks on Send, so click it (then press Return)
    /// with real macOS events delivered straight to the web view. These are
    /// trusted input as far as the page can tell, so before each one the page must
    /// confirm the same conversation is on screen with exactly the same message in
    /// its box; otherwise nothing is pressed.
    private func sendWithRealInput(_ baseline: SendBaseline) async throws {
        let window = hostWindow()
        let previousResponder = window.firstResponder
        defer { window.makeFirstResponder(previousResponder) }
        window.makeFirstResponder(webView)

        func verifiedTarget() async throws -> [String: Any] {
            let target = try await call(
                "sendTarget", "sendTarget(id, body, expected)",
                ["id": baseline.conversationID, "body": baseline.text, "expected": baseline.expectedAttachments]
            ) as? [String: Any]
            guard let target, (target["ok"] as? Bool) == true else {
                let problem = target?["problem"] as? String ?? "unknown"
                Log.error("sendMessage: real input refused, \(problem) changed", category: "bridge")
                throw BridgeError.sendStopped(problem)
            }
            return target
        }

        // 1. A real click on the visible Send button.
        let target = try await verifiedTarget()
        if let button = target["button"] as? [String: Any],
           let x = (button["x"] as? NSNumber)?.doubleValue,
           let y = (button["y"] as? NSNumber)?.doubleValue {
            Log.info("Real click on Send at (\(Int(x)), \(Int(y))) in a \(Int(webView.bounds.width))×\(Int(webView.bounds.height)) web view", category: "bridge")
            click(atPagePoint: CGPoint(x: x, y: y), in: window)
            switch await waitUntilSent(baseline) {
            case .sent:
                Log.info("sendMessage: sent via real click", category: "bridge")
                return
            case .conversationChanged:
                throw BridgeError.maybeSent
            case .notYet:
                break
            }
        } else {
            Log.info("No visible Send button to click; trying Return", category: "bridge")
        }

        // 2. A real Return key in Google's message box, only if the message is still
        //    sitting there unchanged (if the click sent it after all, the box is empty
        //    and the check refuses, so it is never sent twice).
        do {
            _ = try await verifiedTarget() // also refocuses the box with the caret at the end
        } catch {
            let progress = await waitUntilSent(baseline, timeout: .seconds(1))
            if case .sent = progress { return }
            throw BridgeError.maybeSent
        }
        pressReturn(in: window)
        switch await waitUntilSent(baseline) {
        case .sent:
            Log.info("sendMessage: sent via real Return key", category: "bridge")
        case .conversationChanged:
            throw BridgeError.maybeSent
        case .notYet:
            Log.error("sendMessage: real click and Return both failed to send", category: "bridge")
            throw BridgeError.notSent
        }
    }

    /// The web view needs a window to receive events. When Relay's window is
    /// closed (e.g. replying from a notification), park it in an offscreen one;
    /// the SwiftUI container takes it back when the main window reopens.
    private func hostWindow() -> NSWindow {
        if let window = webView.window { return window }
        let window: NSWindow
        if let existing = parkingWindow {
            window = existing
        } else {
            window = NSWindow(
                contentRect: NSRect(x: -20_000, y: -20_000, width: 1100, height: 740),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            parkingWindow = window
        }
        webView.removeFromSuperview()
        webView.frame = window.contentView?.bounds ?? window.frame
        webView.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(webView)
        Log.info("Parked the web view in an offscreen window to send", category: "bridge")
        return window
    }

    /// A real click only lands on a point inside the page, never at (0, 0) or off the edge.
    private func isClickable(_ point: CGPoint) -> Bool {
        point.x >= 1 && point.y >= 1 && point.x < webView.bounds.width - 1 && point.y < webView.bounds.height - 1
    }

    private func click(atPagePoint point: CGPoint, in window: NSWindow) {
        guard isClickable(point) else {
            Log.error("Skipped a real click outside the page at (\(Int(point.x)), \(Int(point.y)))", category: "bridge")
            return
        }
        // Page coordinates are CSS pixels from the top-left (pageZoom is 1).
        let local = NSPoint(x: point.x, y: webView.isFlipped ? point.y : webView.bounds.height - point.y)
        let location = webView.convert(local, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ) else { continue }
            if type == .leftMouseDown { webView.mouseDown(with: event) } else { webView.mouseUp(with: event) }
        }
    }

    private func moveMouse(toPagePoint point: CGPoint, in window: NSWindow) {
        guard isClickable(point) else { return }
        let local = NSPoint(x: point.x, y: webView.isFlipped ? point.y : webView.bounds.height - point.y)
        let location = webView.convert(local, to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .mouseMoved,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0
        ) else { return }
        webView.mouseMoved(with: event)
    }

    private func pressReturn(in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            ) else { continue }
            if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
        }
    }

    enum SendProgress { case sent, notYet, conversationChanged }

    private func waitUntilSent(_ baseline: SendBaseline, timeout: Duration = .seconds(4)) async -> SendProgress {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(150))
            guard let state = try? await call("sendState", "sendState()", logFailures: false) as? [String: Any] else { continue }
            // Evidence from another conversation proves nothing about this send.
            guard (state["conversationId"] as? String) == baseline.conversationID else { return .conversationChanged }
            let chars = (state["composerChars"] as? NSNumber)?.intValue ?? -1
            let tail = state["tail"] as? String ?? ""
            let tailOutgoing = (state["tailOutgoing"] as? Bool) ?? false
            let attachments = (state["attachments"] as? NSNumber)?.intValue ?? -1
            if baseline.hadText && chars == 0 { return .sent }
            if baseline.attachments > 0 && attachments == 0 { return .sent }
            if tailOutgoing, tail != baseline.tail { return .sent }
        }
        return .notYet
    }

    func attach(_ files: [OutgoingFile], to conversationID: String) async throws {
        try await exclusive { try await attachNow(files, to: conversationID) }
    }

    private func attachNow(_ files: [OutgoingFile], to conversationID: String) async throws {
        Log.info("Attaching \(files.count) file(s) to conversation \(conversationID)", category: "bridge")
        // Files travel in ~1.5 MB pieces: one giant base64 string would need several
        // times the file's size in memory on both sides.
        var staged: [[String: String]] = []
        do {
            for file in files {
                let stagedID = UUID().uuidString
                for chunk in AttachmentChunks.base64Chunks(of: file.data) {
                    _ = try await call("stageChunk", "stageChunk(stagedId, chunk)", ["stagedId": stagedID, "chunk": chunk], logFailures: false)
                }
                staged.append(["name": file.name, "type": file.mimeType, "stagedId": stagedID])
            }
            _ = try await call("attachFiles", "attachFiles(id, files)", ["id": conversationID, "files": staged])
        } catch {
            _ = try? await call("discardStaged", "discardStaged(ids)", ["ids": staged.compactMap { $0["stagedId"] }], logFailures: false)
            throw error
        }
    }

    /// Starts (or opens) a conversation with a phone number or contact name;
    /// returns the conversation id Google Messages navigated to.
    func startConversation(with recipient: String) async throws -> String {
        try await exclusive {
            let result = try await call("startConversation", "startConversation(to)", ["to": recipient])
            guard let id = result as? String else { throw BridgeError.unexpectedResult }
            return id
        }
    }

    /// Returns image bytes for a `blob:` / `https:` URL from the page,
    /// fetched inside the page so its cookies and blob store apply.
    func imageData(for source: String) async -> Data? {
        guard let dataURL = try? await call("fetchImage", "fetchImage(src)", ["src": source], logFailures: false) as? String,
              let comma = dataURL.firstIndex(of: ",")
        else { return nil }
        return Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
    }

    /// Tells the page whether to read and report the open thread. With no window on
    /// screen only the conversation list is read, which is far cheaper.
    func setObservingThread(_ on: Bool) {
        webView.evaluateJavaScript("window.__relay && window.__relay.setObserveThread && window.__relay.setObserveThread(\(on));", in: nil, in: Self.world, completionHandler: nil)
    }

    func loadOlderMessages() {
        // Never while an action runs: loading older messages must not look like a send.
        guard !actionRunning else { return }
        webView.evaluateJavaScript("window.__relay && window.__relay.loadOlder && window.__relay.loadOlder();", in: nil, in: Self.world, completionHandler: nil)
    }

    /// A JSON report of the page state and which selectors match, for debugging
    /// when Google changes its markup (Help ▸ Copy Diagnostics).
    func diagnostics() async -> String {
        do {
            let result = try await call("diagnose", "diagnose()")
            return result as? String ?? String(describing: result)
        } catch {
            return "Could not collect diagnostics: \(error.localizedDescription)\nURL: \(webView.url?.absoluteString ?? "none")"
        }
    }

    /// Deletes cookies and storage (unpairs this Mac) and reloads.
    func signOut() async {
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        reload()
    }

    // MARK: - Plumbing

    enum BridgeError: LocalizedError {
        case unexpectedResult
        case notSent
        /// Real input was about to be used, but the conversation, text or attachments had changed.
        case sendStopped(String)
        /// Something changed mid-send, so Relay can't tell whether Google sent it.
        case maybeSent
        /// Google's box doesn't hold the attachments Relay put there (found -1: some, count unknown).
        case attachmentsChanged(expected: Int, found: Int)
        case reaction(String)
        /// A failed action with a user-readable reason (e.g. deleting a conversation).
        case action(String)
        /// A JS exception from the page; `message` is the real reason
        /// (WebKit's own description is just "A JavaScript exception occurred").
        case javaScript(command: String, message: String, line: Int?)

        var errorDescription: String? {
            switch self {
            case .unexpectedResult:
                "Google Messages returned an unexpected response."
            case .reaction(let message), .action(let message):
                message
            case .notSent:
                "Google Messages didn’t send the message. It’s still in Google’s message box; try View ▸ Show Google Messages Web."
            case .sendStopped(let what):
                what == "conversation"
                    ? "Stopped before sending: Google Messages switched to a different conversation. Nothing was sent."
                    : "Stopped before sending: Google’s message box changed (\(what)). Nothing was sent."
            case .maybeSent:
                "Google Messages may or may not have sent this message. Check the conversation before sending it again."
            case let .attachmentsChanged(expected, found):
                Self.attachmentsChangedMessage(expected: expected, found: found)
            case let .javaScript(command, message, _):
                "\(message)\n\n(\(command) failed. Details are in Help ▸ Show Log File.)"
            }
        }

        static func attachmentsChangedMessage(expected: Int, found: Int) -> String {
            if expected == 0 {
                let what = found > 0 ? (found == 1 ? "1 attachment" : "\(found) attachments") : "an attachment"
                return "Nothing was sent: Google’s message box for this conversation holds \(what) Relay didn’t put there, "
                    + "and it would have gone with your message. Remove it with View ▸ Show Google Messages Web."
            }
            let files = expected == 1 ? "attachment Relay added is" : "\(expected) attachments Relay added are"
            return "Nothing was sent: the \(files) no longer in Google’s message box. Attach again, then send."
        }
    }

    /// Calls `window.__relay.<invocation>` in the page and logs failures with the
    /// real JavaScript exception message.
    private func call(
        _ command: String,
        _ invocation: String,
        _ arguments: [String: Any] = [:],
        logFailures: Bool = true
    ) async throws -> Any {
        let body = """
        if (!window.__relay || typeof window.__relay.\(command) !== 'function') {
          throw new Error('Relay bridge is not loaded on ' + location.href + '. Try View ▸ Reload Google Messages.');
        }
        const result = await window.__relay.\(invocation);
        return result === undefined || result === null ? true : result;
        """
        let started = Date()
        do {
            let result = try await run(body, arguments)
            Log.debug("\(command) ok in \(Int(Date().timeIntervalSince(started) * 1000)) ms", category: "bridge")
            return result
        } catch {
            let mapped = Self.describe(error, command: command)
            if logFailures {
                Log.error("\(command) failed: \(Self.logDescription(of: error)) | page: \(webView.url?.absoluteString ?? "none")", category: "bridge")
            }
            throw mapped
        }
    }

    /// Runs an async JS function body in the page. The JS must return a non-null value.
    private func run(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any {
        // The async overload runs on the main actor with the bridge, so the result never crosses threads.
        guard let result = try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: Self.world) else {
            throw BridgeError.unexpectedResult
        }
        return result
    }

    private static let exceptionMessageKey = "WKJavaScriptExceptionMessage"
    private static let exceptionLineKey = "WKJavaScriptExceptionLineNumber"
    private static let exceptionColumnKey = "WKJavaScriptExceptionColumnNumber"
    private static let exceptionSourceKey = "WKJavaScriptExceptionSourceURL"

    private static func describe(_ error: Error, command: String) -> Error {
        let nsError = error as NSError
        guard let message = nsError.userInfo[exceptionMessageKey] as? String else { return error }
        let cleaned = message.replacingOccurrences(of: "Error: ", with: "", options: .anchored)
        return BridgeError.javaScript(command: command, message: cleaned, line: nsError.userInfo[exceptionLineKey] as? Int)
    }

    private static func logDescription(of error: Error) -> String {
        let nsError = error as NSError
        var parts = ["\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)"]
        if let message = nsError.userInfo[exceptionMessageKey] { parts.append("message=\(message)") }
        if let line = nsError.userInfo[exceptionLineKey] { parts.append("line=\(line)") }
        if let column = nsError.userInfo[exceptionColumnKey] { parts.append("column=\(column)") }
        if let source = nsError.userInfo[exceptionSourceKey] { parts.append("source=\(source)") }
        return parts.joined(separator: " ")
    }

    fileprivate func handle(_ body: Any) {
        guard let string = body as? String, let data = string.data(using: .utf8) else { return }
        let decoder = JSONDecoder()
        guard let head = try? decoder.decode(BridgeEventType.self, from: data) else { return }
        do {
            switch head.type {
            case "phase":
                let snapshot = try decoder.decode(BridgeEnvelope<PhaseSnapshot>.self, from: data).payload
                lastPhase = snapshot.phase
                if snapshot.phase == .ready { retryCount = 0 }
                onPhase?(snapshot)
            case "conversations":
                onConversations?(try decoder.decode(BridgeEnvelope<[Conversation]>.self, from: data).payload)
            case "thread":
                onThread?(try decoder.decode(BridgeEnvelope<ThreadSnapshot>.self, from: data).payload)
            case "log":
                let entry = try decoder.decode(BridgeEnvelope<BridgeLogEntry>.self, from: data).payload
                switch entry.level {
                case "error": Log.error(entry.message, category: "page")
                case "info": Log.info(entry.message, category: "page")
                default: Log.debug(entry.message, category: "page")
                }
            default:
                break
            }
        } catch {
            Log.error("Could not decode bridge event \(head.type): \(error)", category: "bridge")
        }
    }

    private static func themeInstallerScript() -> String {
        let css = ResourceLoader.text(named: "theme", ext: "css")
        let cssLiteral = (try? String(data: JSONEncoder().encode(css), encoding: .utf8)) ?? "\"\""
        let enabled = Prefs.bool(Prefs.webTheme)
        return """
        (() => {
          if (document.getElementById('relay-theme-css')) return;
          const style = document.createElement('style');
          style.id = 'relay-theme-css';
          style.textContent = \(cssLiteral);
          (document.head || document.documentElement).appendChild(style);
          document.documentElement.classList.toggle('relay-theme', \(enabled));
        })();
        """
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            // 5 s, 10 s, 20 s … up to 2 minutes, so a long outage doesn't hammer Google.
            let seconds = min(5 << min(self?.retryCount ?? 0, 5), 120)
            self?.retryCount += 1
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    private static func isAppPage(_ url: URL?) -> Bool { NavigationPolicy.isAppPage(url) }
    private static func isGoogleSignInHost(_ url: URL?) -> Bool { NavigationPolicy.isGoogleSignInHost(url) }

    /// Opens a link in the default browser, for schemes that are safe to hand to the system.
    private static func openExternally(_ url: URL) {
        guard NavigationPolicy.isSafeExternalScheme(url) else {
            Log.error("Blocked a link with scheme \(url.scheme ?? "none")", category: "web")
            return
        }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - WKNavigationDelegate

extension MessagesBridge: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard navigationAction.targetFrame?.isMainFrame ?? true else { return .allow }
        guard let url = navigationAction.request.url else { return .cancel }
        if url.scheme == "about" { return .allow }
        // Clicked links (which can come from anyone texting you) only stay in the app
        // if they go to Messages or sign-in; everything else opens in the browser.
        if navigationAction.navigationType == .linkActivated {
            if Self.isAppPage(url) { return .allow }
            Self.openExternally(url)
            return .cancel
        }
        // Redirects and scripted navigations: Google sign-in may hop between Google hosts, nothing else.
        if Self.isAppPage(url) || Self.isGoogleSignInHost(url) { return .allow }
        Log.error("Blocked a navigation of the web view to \(url.host ?? "?")", category: "web")
        return .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let code = (error as NSError).code
        guard code != NSURLErrorCancelled else { return }
        Log.error("Page failed to load: \(error.localizedDescription) (code \(code))", category: "web")
        lastPhase = .offline
        onPhase?(PhaseSnapshot(phase: .offline, banner: error.localizedDescription))
        scheduleRetry()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Log.info("Loaded \(webView.url?.absoluteString ?? "page")", category: "web")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.error("Web content process terminated; reloading", category: "web")
        scheduleRetry()
    }
}

// MARK: - WKUIDelegate

extension MessagesBridge: WKUIDelegate {
    /// target=_blank links and window.open.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            if Self.isAppPage(url) { webView.load(navigationAction.request) } else { Self.openExternally(url) }
        }
        return nil
    }

    /// File pickers opened by the web UI itself (when shown directly).
    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.urls : nil
    }
}

// MARK: - Script message proxy

/// Breaks the retain cycle WKUserContentController would create with the bridge.
@MainActor
private final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: MessagesBridge?

    init(_ target: MessagesBridge) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the Google Messages page itself may talk to Relay: not a subframe,
        // and not any other site the web view might have been steered to.
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              message.frameInfo.securityOrigin.host == "messages.google.com" || message.frameInfo.securityOrigin.host == "accounts.google.com"
        else {
            Log.error("Ignored a bridge message from \(message.frameInfo.securityOrigin.host) (main frame: \(message.frameInfo.isMainFrame))", category: "bridge")
            return
        }
        target?.handle(message.body)
    }
}
