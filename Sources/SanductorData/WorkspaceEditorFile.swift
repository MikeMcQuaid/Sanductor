import Darwin
import Foundation

// MARK: - WorkspaceEditorFile

/// Rechecks the worktree boundary when the editor reads or saves a shared file.
public struct WorkspaceEditorFile: Sendable {
    // MARK: Public

    public func read() throws -> Data {
        try access { file, parent in
            try SandboxFile.read(file, byteLimit: Self.byteLimit, relativeTo: parent)
        }
    }

    public func save(_ text: String) throws {
        try access { file, parent in
            try SandboxFile.withRegularFile(file, byteLimit: Self.byteLimit, relativeTo: parent) { original, _ in
                try SandboxFile.replace(
                    file, in: parent, with: Data(text.utf8), mode: 0o600, metadataFrom: original.fileDescriptor,
                )
            }
        }
    }

    // MARK: Internal

    static let byteLimit = 67_108_864

    let path: String
    let worktreePath: String
    let sharedWorkspace: String

    // MARK: Private

    private func access<T>(_ perform: (String, Int32) throws -> T?) throws -> T {
        let file = try SandboxFile.canonicalURL(at: path)
        let root = try SandboxFile.canonicalURL(at: worktreePath)
        guard try root.path.hasPrefix(SandboxFile.canonicalURL(at: sharedWorkspace).path + "/"),
              file.path.hasPrefix(root.path + "/"),
              let result = try SandboxFile.inParent(of: file, perform: { try perform(file.lastPathComponent, $0) })
        else {
            throw SessionServiceError("Cannot open the file in this worktree: " + path)
        }

        return result
    }
}

public extension SessionService {
    /// A shared worktree file whose enclosing directories the agent can change.
    func workspaceEditorFile(at path: String, in worktreePath: String) -> WorkspaceEditorFile? {
        guard worktreePath.hasPrefix(paths.sharedWorkspace + "/") else {
            return nil
        }

        return WorkspaceEditorFile(path: path, worktreePath: worktreePath, sharedWorkspace: paths.sharedWorkspace)
    }
}

extension SandboxFile {
    static func inParent<T>(of file: URL, perform: (Int32) throws -> T) throws -> T {
        let parent = unsafe open(
            file.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC,
        )
        guard parent >= 0 else {
            throw SessionServiceError("Cannot read the linked file’s directory.")
        }

        defer { close(parent) }
        return try perform(parent)
    }

    /// Foundation can shorten a resolved /private/var path back to the /var symlink.
    static func canonicalURL(at path: String) throws -> URL {
        guard let resolved = unsafe realpath(path, nil) else {
            throw SessionServiceError("Cannot find the linked file: " + path)
        }

        defer { unsafe free(resolved) }
        return unsafe URL(filePath: String(cString: resolved))
    }
}
