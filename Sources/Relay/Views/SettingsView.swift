import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(MessagesStore.self) private var store

    @AppStorage(Prefs.notificationsEnabled) private var notificationsEnabled = true
    @AppStorage(Prefs.showPreviews) private var showPreviews = true
    @AppStorage(Prefs.playSound) private var playSound = true
    @AppStorage(Prefs.showMenuBarExtra) private var showMenuBarExtra = true
    @AppStorage(Prefs.webTheme) private var webTheme = true
    @AppStorage(Prefs.keepLocalCopy) private var keepLocalCopy = true
    @AppStorage(Prefs.showLinkPreviews) private var showLinkPreviews = false

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var confirmSignOut = false
    @State private var notificationStatus = "Checking…"

    var body: some View {
        Form {
            Section("Notifications") {
                Toggle("Show notifications for new messages", isOn: $notificationsEnabled)
                Toggle("Show message previews", isOn: $showPreviews)
                    .disabled(!notificationsEnabled)
                Toggle("Play sound", isOn: $playSound)
                    .disabled(!notificationsEnabled)
                LabeledContent("macOS permission", value: notificationStatus)
                HStack {
                    Button("Send Test Notification") {
                        store.notifications.sendTest()
                        Task { await refreshNotificationStatus() }
                    }
                    Spacer()
                    Button("Open Notification Settings…") { NotificationService.openSystemSettings() }
                }
            }

            Section("General") {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Toggle("Show in menu bar", isOn: $showMenuBarExtra)
                Toggle("Keep a local copy of recent messages", isOn: $keepLocalCopy)
                    .onChange(of: keepLocalCopy) { _, enabled in
                        if !enabled { store.clearLocalCopy() }
                    }
                    .help("Shows conversations instantly while Google Messages loads them from your phone. Stored only on this Mac.")
                Toggle("Show link previews", isOn: $showLinkPreviews)
                    .help("Fetches each linked page’s title and picture from the site itself. That tells the site your IP address and that the message was read, so it is off by default. Links always show their address either way.")
                Toggle("Mac styling for Google Messages Web", isOn: $webTheme)
                    .onChange(of: webTheme) { _, enabled in store.bridge.setWebTheme(enabled: enabled) }
            }

            Section("Account") {
                LabeledContent("Status", value: statusText)
                HStack {
                    Button("Reload Google Messages") { store.bridge.reload() }
                    Spacer()
                    Button("Unpair This Mac…", role: .destructive) { confirmSignOut = true }
                }
            }
        }
        .formStyle(.grouped)
        .task { await refreshNotificationStatus() }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Unpair this Mac from Google Messages?", isPresented: $confirmSignOut) {
            Button("Unpair", role: .destructive) { Task { await store.signOut() } }
        } message: {
            Text("This deletes Relay’s Google Messages session. You’ll need to scan a QR code or sign in again.")
        }
    }

    private func refreshNotificationStatus() async {
        notificationStatus = await store.notifications.authorizationSummary()
    }

    private var statusText: String {
        switch store.phase {
        case .ready: "Connected"
        case .pairing, .auth: "Not paired"
        case .loading: "Connecting…"
        case .offline: "Offline"
        }
    }
}
