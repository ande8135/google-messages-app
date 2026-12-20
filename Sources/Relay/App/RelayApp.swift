import AppKit
import SwiftUI

@main
struct RelayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = MessagesStore.makeShared()
    @AppStorage(Prefs.showMenuBarExtra) private var showMenuBarExtra = true

    var body: some Scene {
        Window("Relay", id: "main") {
            RootView()
                .environment(store)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1100, height: 740)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { RelayCommands(store: store) }

        Settings {
            SettingsView()
                .environment(store)
        }

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarContent()
                .environment(store)
        } label: {
            Image(systemName: store.unreadCount > 0 ? "message.badge.filled.fill" : "message")
        }
    }
}

/// Keeps the app (and the Google Messages connection) alive with no windows open,
/// like Messages, so notifications keep arriving.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let servicesProvider = ServicesProvider()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MessagesStore.current?.saveNow() }
        }
        // "Send with Relay" in the Services menu.
        NSApp.servicesProvider = servicesProvider
        NSUpdateDynamicServices()
        Log.info("Relay \(version) (\(build)) launched on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: Dock menu

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let store = MessagesStore.current else { return nil }
        let menu = NSMenu()
        let newMessage = NSMenuItem(title: "New Message", action: #selector(dockNewMessage), keyEquivalent: "")
        newMessage.target = self
        menu.addItem(newMessage)

        let unread = store.conversations.filter { store.isUnread($0) }.prefix(8)
        if !unread.isEmpty {
            menu.addItem(.separator())
            let showPreviews = Prefs.bool(Prefs.showPreviews)
            for conversation in unread {
                let preview = showPreviews ? " – \(conversation.snippet.prefix(40))" : ""
                let item = NSMenuItem(title: "\(conversation.name)\(preview)", action: #selector(dockOpenConversation(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = conversation.id
                item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: "Unread")?
                    .withSymbolConfiguration(.init(pointSize: 7, weight: .regular))
                menu.addItem(item)
            }
        }
        return menu
    }

    @objc private func dockNewMessage() {
        guard let store = MessagesStore.current else { return }
        store.showWebInterface = false
        store.openMainWindow?()
        NSApp.activate()
        store.isComposingNew = true
    }

    @objc private func dockOpenConversation(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        MessagesStore.current?.reveal(conversationID: id)
    }
}

/// Receives "Send with Relay" from the Services menu (selected text, or files in Finder).
@MainActor
final class ServicesProvider: NSObject {
    @objc func sendWithRelay(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !text.isEmpty || !files.isEmpty else {
            error.pointee = "Nothing to send." as NSString
            return
        }
        MessagesStore.current?.receive(MessagesStore.IncomingShare(text: files.isEmpty ? text : "", files: files))
    }
}

struct RelayCommands: Commands {
    let store: MessagesStore

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { store.isComposingNew = true }
                .keyboardShortcut("n")
        }

        CommandMenu("Conversation") {
            Button("Next Conversation") { store.selectAdjacent(1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Previous Conversation") { store.selectAdjacent(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Divider()
            Button("Attach Files…") { store.presentAttachPanel() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(store.selectedID == nil)
            Button("Load Earlier Messages") { store.loadOlderMessages() }
                .disabled(store.selectedID == nil)
        }

        CommandGroup(after: .sidebar) {
            Toggle("Show Google Messages Web", isOn: Binding(
                get: { store.showWebInterface },
                set: { store.showWebInterface = $0 }
            ))
            .keyboardShortcut("g", modifiers: [.command, .option])
            Button("Reload Google Messages") { store.bridge.reload() }
                .keyboardShortcut("r")
            Divider()
        }

        CommandGroup(after: .help) {
            Button("Show Log File") { Log.openLogFile() }
            Button("Reveal Log File in Finder") { Log.revealInFinder() }
            Button("Copy Recent Log") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Log.recentLines(), forType: .string)
            }
            Button("Copy Diagnostics") {
                Task {
                    var report = await store.bridge.diagnostics()
                    let timings = store.loadTimings
                    report += "\n\nLoad timings (oldest first):\n"
                    report += timings.isEmpty ? "  none yet. Open a conversation first.\n" : timings.map { "  \($0)\n" }.joined()
                    report += "\nRecent log (last 60 lines):\n" + Log.recentLines(60) + "\n"
                    Log.info("Diagnostics copied (\(report.count) characters)", category: "diagnostics")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                }
            }
        }
    }
}
