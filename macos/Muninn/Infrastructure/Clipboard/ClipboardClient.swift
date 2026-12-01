import AppKit

protocol ClipboardClient {
    @discardableResult func write(_ value: String) -> Bool
}

struct SystemClipboardClient: ClipboardClient {
    @discardableResult
    func write(_ value: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(value, forType: .string)
    }
}
