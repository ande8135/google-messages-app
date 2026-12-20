import Foundation

/// UserDefaults keys shared by `@AppStorage` views and the store.
enum Prefs {
    static let notificationsEnabled = "notificationsEnabled"
    static let showPreviews = "showPreviews"
    static let playSound = "playSound"
    static let showMenuBarExtra = "showMenuBarExtra"
    static let webTheme = "webTheme"
    static let keepLocalCopy = "keepLocalCopy"
    static let showLinkPreviews = "showLinkPreviews"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            notificationsEnabled: true,
            showPreviews: true,
            playSound: true,
            showMenuBarExtra: true,
            webTheme: true,
            keepLocalCopy: true,
            showLinkPreviews: false,
        ])
    }

    static func bool(_ key: String) -> Bool {
        UserDefaults.standard.bool(forKey: key)
    }
}
