import AppKit

@main
struct MuninnApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        // Regular (not accessory) so the dashboard is a real window: it appears in the Dock and
        // Cmd+Tab, and can take keyboard focus. The menu-bar crow remains available.
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
