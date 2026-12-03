import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var container: ApplicationContainer?
    private var dashboardWindow: DashboardWindowController?
    private var menuBar: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        do {
            let container = try ApplicationContainer()
            let dashboardWindow = DashboardWindowController(model: container.dashboardModel)
            self.container = container
            self.dashboardWindow = dashboardWindow
            self.menuBar = MenuBarController(
                onOpenDashboard: { [weak self] in self?.showDashboard() },
                onQuit: { NSApp.terminate(nil) }
            )
            container.dashboardModel.requestDashboardPresentation = { [weak self] in
                self?.presentPairingRequest()
            }
            container.start()
            showDashboard()
        } catch {
            presentStartupFailure(error)
        }
    }

    /// A minimal App/Edit/Window menu is required for standard text editing key equivalents
    /// (Cmd+A, Cmd+C, Cmd+V, undo) to reach the focused field. Without a main menu, macOS has
    /// nowhere to route them.
    private func installMainMenu() {
        let appName = "Muninn"
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: appName)
        appMenu.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let hideItem = appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        hideItem.keyEquivalentModifierMask = [.command]
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let quitItem = appMenu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) {
        container?.notifications.refresh()
    }

    private func showDashboard() {
        container?.notifications.refresh()
        dashboardWindow?.show()
    }

    private func presentPairingRequest() {
        guard let container, let dashboardWindow,
              let prompt = container.session.prompt else { return }
        let link = prompt.central
        container.journal.add(.pairing, "approval.window_requested", link: link)
        dashboardWindow.show()
        DispatchQueue.main.async { [weak self] in
            guard let self, let container = self.container, let window = self.dashboardWindow else { return }
            container.journal.add(
                .pairing,
                "approval.window_observed",
                link: link,
                [(.visible, window.isVisible ? 1 : 0), (.keyWindow, window.isKeyWindow ? 1 : 0)]
            )
        }
    }

    private func presentStartupFailure(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Muninn could not open message history"
        alert.informativeText = "The app will not start Bluetooth until durable message storage is available. \(error.localizedDescription)"
        alert.addButton(withTitle: "Quit")
        alert.runModal()
        NSApp.terminate(nil)
    }
}
