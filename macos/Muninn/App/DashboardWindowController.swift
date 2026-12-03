import AppKit
import SwiftUI

/// Owns the dashboard window and its lifecycle. Views do not create or retain AppKit windows.
final class DashboardWindowController {
    private let model: DashboardModel
    private var window: NSWindow?

    init(model: DashboardModel) {
        self.model = model
    }

    var isVisible: Bool { window?.isVisible ?? false }
    var isKeyWindow: Bool { window?.isKeyWindow ?? false }

    func show() {
        let window = makeWindowIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindowIfNeeded() -> NSWindow {
        if let window { return window }
        let window = NSWindow(contentViewController: NSHostingController(rootView: DashboardView(model: model)))
        window.title = "Muninn"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 560, height: 540)
        window.minSize = NSSize(width: 560, height: 540)
        // Restore the last user size/position; first launch opens at a comfortable default.
        if !window.setFrameAutosaveName("MuninnDashboard") {
            window.setContentSize(NSSize(width: 600, height: 640))
            window.center()
        }
        self.window = window
        return window
    }
}
