import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var container: ApplicationContainer?
    private var dashboardWindow: DashboardWindowController?
    private var menuBar: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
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
