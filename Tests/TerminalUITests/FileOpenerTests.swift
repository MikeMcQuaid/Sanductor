import Foundation
import SanductorData
@testable import TerminalUI
import Testing

struct FileOpenerTests {
    @MainActor
    @Test
    func `file links open beside the previewed Markdown document`() throws {
        let root = URL.currentDirectory().appending(path: ".test-scratch/markdown-links-" + UUID().uuidString)
        let repo = root.appending(path: "repo", directoryHint: .isDirectory)
        let docs = repo.appending(path: "docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["repo/docs/LLMS.md", "repo/My Notes.md", "LLMS.md"] {
            try Data().write(to: root.appending(path: path))
        }
        try FileManager.default.createSymbolicLink(at: docs.appending(path: "escape"), withDestinationURL: root)
        let keys = ["editorFilePath", "editorFileLine", "editorFileWorktree", "editorFileRequest"]
        let defaults = UserDefaults.standard
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                defaults.set(value, forKey: key)
            }
        }
        for (document, link, expected) in [
            ("docs/README.md", "LLMS.md", "docs/LLMS.md"),
            ("docs/README.md", "../My%20Notes.md#usage", "My Notes.md"),
            (root.appending(path: "README.md").path, "LLMS.md", root.appending(path: "LLMS.md").path),
            ("docs/README.md", "../../LLMS.md", nil),
            ("docs/README.md", "escape/LLMS.md", nil),
            ("docs/README.md", "missing.md", nil),
        ] {
            defaults.removeObject(forKey: "editorFilePath")
            let url = try #require(MarkdownText.content("[Guide](" + link + ")").runs.compactMap(\.link).first)
            FileOpener.markdownLinks(in: document, worktreePath: repo.path)(url)
            #expect(defaults.string(forKey: "editorFilePath") == expected)
            if expected != nil {
                #expect(defaults.string(forKey: "editorFileWorktree") == repo.path)
            }
        }
    }

    @Test
    func `repository paths cannot become absolute editor requests`() {
        #expect(FileOpener.safePath(relativePath: "/outside/file", worktreePath: "/repo") == nil)
        #expect(FileOpener.safePath(relativePath: "../outside/file", worktreePath: "/repo") == nil)
        #expect(FileOpener.safePath(relativePath: "Sources/file.swift", worktreePath: "/repo")
            == "/repo/Sources/file.swift")
    }

    @Test
    func `the external editor runs only when Settings names a command`() {
        let saved = UserDefaults.standard.object(forKey: AppSettings.externalEditorKey)
        defer { UserDefaults.standard.set(saved, forKey: AppSettings.externalEditorKey) }
        UserDefaults.standard.set("  ", forKey: AppSettings.externalEditorKey)
        #expect(FileOpener.openInExternalEditor("/repo") == false)
        UserDefaults.standard.set("true", forKey: AppSettings.externalEditorKey)
        #expect(FileOpener.openInExternalEditor("/repo"))
        #expect(FileOpener.openInExternalEditor("/repo", "/repo/Sources/file.swift"))
    }

    @Test
    func `a file from a worktree not on screen opens there by its absolute path`() {
        let keys = ["editorFilePath", "editorFileLine", "editorFileWorktree", "editorFileRequest"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                UserDefaults.standard.set(value, forKey: key)
            }
        }
        FileOpener.open(relativePath: "Sources/file.swift", line: 3, worktreePath: "/holder", showingIn: "/shown")
        #expect(UserDefaults.standard.string(forKey: "editorFilePath") == "/holder/Sources/file.swift")
        #expect(UserDefaults.standard.string(forKey: "editorFileWorktree") == "/shown")
        FileOpener.open(relativePath: "Sources/file.swift", line: 3, worktreePath: "/shown", showingIn: "/shown")
        #expect(UserDefaults.standard.string(forKey: "editorFilePath") == "Sources/file.swift")
        #expect(UserDefaults.standard.string(forKey: "editorFileWorktree") == "/shown")
    }
}
