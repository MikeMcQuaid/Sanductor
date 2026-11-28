import AppKit

/// Attachment and output transfers shared by terminal clipboard actions.
extension PaneTerminalView {
    func attach(from board: NSPasteboard) -> Bool {
        guard let onAttach else {
            return false
        }

        let attachments = AttachmentPasteboard.attachments(from: board)
        return attachments.isEmpty == false && onAttach(attachments)
    }

    /// The newest reply onto the clipboard, formatted and as Markdown.
    @objc
    func copyReply(_: Any?) {
        copyLastReply()
    }

    @discardableResult
    func copyLastReply() -> Task<Void, Never>? {
        guard let onCopyReply else {
            return nil
        }

        let clipboard = ClipboardCopy(to: copyPasteboard)
        return Task {
            await MarkdownClipboard.copy(to: clipboard, reading: onCopyReply)
        }
    }
}
