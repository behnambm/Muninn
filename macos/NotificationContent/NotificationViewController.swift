import AppKit
import UserNotifications
import UserNotificationsUI

/// Expanded notifications only. The host owns detection and all clipboard writes.
@objc(MuninnNotificationViewController)
final class NotificationViewController: NSViewController, UNNotificationContentExtension {
    private let message = NSTextField(wrappingLabelWithString: "")
    private let caption = NSTextField(labelWithString: "MESSAGE FROM YOUR PHONE")

    override func loadView() {
        let card = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 100))
        caption.font = .systemFont(ofSize: 10, weight: .semibold)
        caption.textColor = .secondaryLabelColor
        message.font = .systemFont(ofSize: 15, weight: .medium)
        let stack = NSStackView(views: [caption, message])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -10)
        ])
        view = card
    }

    func didReceive(_ notification: UNNotification) {
        _ = view // Ensure labels are configured before updating content.
        let content = notification.request.content
        message.stringValue = content.body
        preferredContentSize = NSSize(width: 340, height: 100)
        extensionContext?.notificationActions = Self.actions(for: content)
    }

    static func actions(for content: UNNotificationContent) -> [UNNotificationAction] {
        let copyText = UNNotificationAction(identifier: "MUNINN_COPY_TEXT",
            title: "Copy text", options: [.authenticationRequired],
            icon: UNNotificationActionIcon(systemImageName: "doc.on.doc"))
        guard content.categoryIdentifier == "MUNINN_CODE", let code = content.userInfo["muninn.code"] as? String else {
            return content.categoryIdentifier == "MUNINN_MESSAGE" ? [copyText] : []
        }
        // The system draws action buttons; a per-entry title works in the expanded view.
        let copyCode = UNNotificationAction(identifier: "MUNINN_COPY_CODE",
            title: "Copy \"\(code)\"", options: [.authenticationRequired],
            icon: UNNotificationActionIcon(systemImageName: "doc.on.doc"))
        return [copyCode, copyText]
    }
}
