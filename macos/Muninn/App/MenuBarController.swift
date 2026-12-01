import AppKit

/// Owns menu-bar UI and forwards user actions to the application coordinator.
final class MenuBarController: NSObject {
    private let onOpenDashboard: () -> Void
    private let onQuit: () -> Void
    private let statusItem: NSStatusItem

    init(onOpenDashboard: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.onOpenDashboard = onOpenDashboard
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        if let button = statusItem.button { MenuBarIcon.configure(button) }
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Muninn", action: #selector(openDashboard), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Muninn", action: #selector(quitApplication), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
    }

    @objc private func openDashboard() { onOpenDashboard() }
    @objc private func quitApplication() { onQuit() }
}
