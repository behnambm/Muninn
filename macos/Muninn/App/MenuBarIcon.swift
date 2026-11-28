import AppKit

/// A transparent vector mask: AppKit supplies the correct color for the bar and selection.
enum MenuBarIcon {
    static func configure(_ button: NSStatusBarButton) {
        let crow = Bundle.main.url(forResource: "MenuBarCrowTemplate", withExtension: "pdf")
            .flatMap { NSImage(contentsOf: $0) }
        // Keep the menu accessible even if the application bundle is incomplete.
        let image = crow ?? NSImage(systemSymbolName: "bird.fill", accessibilityDescription: "Muninn")
        image?.size = NSSize(width: 22, height: 18)
        image?.isTemplate = true
        button.title = ""
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = "Muninn"
        button.setAccessibilityLabel("Muninn")
    }
}
