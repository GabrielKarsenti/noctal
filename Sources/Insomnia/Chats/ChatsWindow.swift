import AppKit
import SwiftUI

/// Chats has its own window, like the usage dashboard. It stops
/// reading when closed and stops checking for news while it is covered.
@MainActor
final class ChatsWindow: NSObject, NSWindowDelegate {
    static let shared = ChatsWindow()
    let store = ChatStore()
    private var window: NSWindow?

    func show() {
        let window = window ?? make()
        self.window = window
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        store.resume()
    }

    private func make() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Noctal · Chats"
        window.contentViewController = NSHostingController(rootView: ChatsView(store: store))
        window.setContentSize(NSSize(width: 1080, height: 740))
        window.minSize = NSSize(width: 820, height: 520)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("NoctalChats")
        return window
    }

    func windowWillClose(_ notification: Notification) { store.stop() }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window, window.isVisible else { return }
        store.visible = window.occlusionState.contains(.visible)
    }
}
