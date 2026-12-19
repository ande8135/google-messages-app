import AppKit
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

    var onConversations: (([Conversation]) -> Void)?
    var onThread: ((ThreadSnapshot) -> Void)?
    var onPhase: ((PhaseSnapshot) -> Void)?

    private var retryTask: Task<Void, Never>?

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

        controller.add(ScriptMessageProxy(self), name: "relay")
        controller.addUserScript(WKUserScript(
            source: Self.themeInstallerScript(),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: ResourceLoader.text(named: "bridge", ext: "js"),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.isInspectable = true // Safari ▸ Develop ▸ <Mac> ▸ Relay, for fixing selectors
        webView.load(URLRequest(url: Self.homeURL))
    }

    // MARK: - Commands

    func reload() {
        retryTask?.cancel()
        webView.load(URLRequest(url: Self.homeURL))
    }

    func setWebTheme(enabled: Bool) {
        webView.evaluateJavaScript("document.documentElement.classList.toggle('relay-theme', \(enabled))")
    }

    @discardableResult
    func openConversation(_ id: String) async -> Bool {
        (try? await run("return await window.__relay.openConversation(id);", ["id": id])) as? Bool ?? false
    }

    func send(_ text: String, to conversationID: String) async throws {
        _ = try await run(
            "return await window.__relay.sendMessage(id, body);",
            ["id": conversationID, "body": text]
        )
    }

    func attach(_ files: [OutgoingFile], to conversationID: String) async throws {
        let payload: [[String: String]] = files.map {
            ["name": $0.name, "type": $0.mimeType, "base64": $0.data.base64EncodedString()]
        }
        _ = try await run(
            "return await window.__relay.attachFiles(id, files);",
            ["id": conversationID, "files": payload]
        )
    }

    /// Starts (or opens) a conversation with a phone number or contact name;
    /// returns the conversation id Google Messages navigated to.
    func startConversation(with recipient: String) async throws -> String {
        let result = try await run("return await window.__relay.startConversation(to);", ["to": recipient])
        guard let id = result as? String else { throw BridgeError.unexpectedResult }
        return id
    }

    /// Returns image bytes for a `blob:` / `https:` URL from the page,
    /// fetched inside the page so its cookies and blob store apply.
    func imageData(for source: String) async -> Data? {
        guard let dataURL = try? await run("return await window.__relay.fetchImage(src);", ["src": source]) as? String,
              let comma = dataURL.firstIndex(of: ",")
        else { return nil }
        return Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
    }

    func loadOlderMessages() {
        webView.evaluateJavaScript("window.__relay && window.__relay.loadOlder && window.__relay.loadOlder();")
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
        var errorDescription: String? { "Google Messages returned an unexpected response." }
    }

    /// Runs an async JS function body in the page. The JS must return a non-null value.
    private func run(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any {
        try await withCheckedThrowingContinuation { continuation in
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                continuation.resume(with: result)
            }
        }
    }

    fileprivate func handle(_ body: Any) {
        guard let string = body as? String, let data = string.data(using: .utf8) else { return }
        let decoder = JSONDecoder()
        guard let head = try? decoder.decode(BridgeEventType.self, from: data) else { return }
        do {
            switch head.type {
            case "phase":
                onPhase?(try decoder.decode(BridgeEnvelope<PhaseSnapshot>.self, from: data).payload)
            case "conversations":
                onConversations?(try decoder.decode(BridgeEnvelope<[Conversation]>.self, from: data).payload)
            case "thread":
                onThread?(try decoder.decode(BridgeEnvelope<ThreadSnapshot>.self, from: data).payload)
            default:
                break
            }
        } catch {
            NSLog("Relay: could not decode bridge event %@: %@", head.type, String(describing: error))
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
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.reload()
        }
    }

    private static func isGoogleHost(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return host == "google.com" || host.hasSuffix(".google.com")
            || host.hasSuffix(".gstatic.com") || host.hasSuffix(".googleusercontent.com")
    }
}

// MARK: - WKNavigationDelegate

extension MessagesBridge: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        // Links people send each other open in the default browser.
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           !Self.isGoogleHost(url) {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let code = (error as NSError).code
        guard code != NSURLErrorCancelled else { return }
        onPhase?(PhaseSnapshot(phase: .offline, banner: error.localizedDescription))
        scheduleRetry()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        reload()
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
            if Self.isGoogleHost(url) { webView.load(navigationAction.request) } else { NSWorkspace.shared.open(url) }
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
        target?.handle(message.body)
    }
}
