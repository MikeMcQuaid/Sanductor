import SanductorData
import SwiftUI

/// Opens a worktree or directory at its root in the external editor
/// chosen in General settings. Available in menus and pane toolbars.
public struct ExternalEditorButton: View {
    // MARK: Lifecycle

    public init(path: String, iconOnly: Bool = false) {
        self.path = path
        self.iconOnly = iconOnly
    }

    // MARK: Public

    public var body: some View {
        if iconOnly {
            PaneIconButton("arrow.up.forward.app", help: help, disabled: isUnset) {
                FileOpener.openInExternalEditor(path)
            }
        } else {
            Button("Open in external editor") { FileOpener.openInExternalEditor(path) }
                .disabled(isUnset)
                .hoverHelp(help)
        }
    }

    // MARK: Private

    @AppStorage(AppSettings.externalEditorKey)
    private var command = ""

    private let path: String
    private let iconOnly: Bool

    private var isUnset: Bool {
        command.split(separator: " ").isEmpty
    }

    private var help: String {
        guard let executable = command.split(separator: " ").first else {
            return "Choose an editor command in Settings → General → External apps"
        }

        return "Open " + URL(filePath: path).lastPathComponent + " in "
            + URL(filePath: String(executable)).lastPathComponent
    }
}
