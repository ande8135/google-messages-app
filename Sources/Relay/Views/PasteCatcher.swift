import AppKit
import SwiftUI

/// Lets a composer take ⌘V before the message field does, which can only paste text.
struct PasteCatcher: NSViewRepresentable {
    /// Return true if the paste was handled; false leaves it to the message field.
    let onPaste: () -> Bool

    func makeNSView(context: Context) -> PasteCatcherView {
        PasteCatcherView()
    }

    func updateNSView(_ view: PasteCatcherView, context: Context) {
        view.onPaste = onPaste
    }

    static func dismantleNSView(_ view: PasteCatcherView, coordinator: ()) {
        view.stopMonitoring()
    }
}

final class PasteCatcherView: NSView {
    var onPaste: () -> Bool = { false }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoring()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPasteIntoTextField(event), self.onPaste() else { return event }
            return nil
        }
    }

    func stopMonitoring() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// ⌘V while typing in this window (not in Google's web page, a sheet or another window).
    private func isPasteIntoTextField(_ event: NSEvent) -> Bool {
        event.window === window
            && window?.firstResponder is NSTextView
            && !event.isARepeat
            && event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
            && event.characters(byApplyingModifiers: .command)?.lowercased() == "v"
    }
}
