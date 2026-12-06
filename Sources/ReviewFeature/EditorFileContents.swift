import AppKit
import SanductorData

enum EditorFileContents {
    case text(String)
    case image(NSImage)
    case unavailable(String)

    // MARK: Lifecycle

    init(path: String, workspaceFile: WorkspaceEditorFile?) {
        guard let workspaceFile else {
            self = .text((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
            return
        }

        do {
            let data = try workspaceFile.read()
            if data.contains(0) == false, let text = String(data: data, encoding: .utf8) {
                self = .text(text)
            } else if let image = NSImage(data: data) {
                self = .image(image)
            } else {
                self = .unavailable("This file is not UTF-8 text.")
            }
        } catch {
            self = .unavailable(error.localizedDescription)
        }
    }
}
