import Foundation
import Markdown
import SanductorDomain

// MARK: - MatchingLinks

private struct MatchingLinks: MarkupWalker {
    let label: String
    var destinations: Set<String> = []

    mutating func visitLink(_ link: Link) {
        if link.plainText == label, let destination = link.destination {
            destinations.insert(destination)
        }
    }
}

// MARK: - AgentFileDestination

/// Where to open a validated file clicked in agent output.
public enum AgentFileDestination: Equatable, Sendable {
    case editor(file: String, line: Int?)
    case defaultApp(URL)
    case preview(URL)
}

public extension SessionService {
    /// Codex can draw a local link as underlined text without an OSC 8 target.
    @concurrent
    func linkDestination(label: String, transcript: URL) async -> URL? {
        // Filter out tool output without guessing how Markdown spells the label.
        // The reply marker can precede or follow its prose in a JSON record.
        let reply = #""(?:assistant|agent_message)""#
        let prose = #""(?:text|content|message)"\s*:\s*".*(?:\[|<|\\u)"#
        let pattern = reply + ".*" + prose + "|" + prose + ".*" + reply
        guard label.isEmpty == false, let matches = try? await processes.run(
            ["rg", "--no-config", "--no-heading", "--no-line-number", "--", pattern, transcript.path],
            workingDirectory: nil,
            environment: [:],
            outputLimit: Self.linkMatchByteLimit,
        ), matches.succeeded else {
            return nil
        }

        var entries = [TranscriptEntry]()
        TranscriptParser.append(matches.standardOutput, to: &entries)
        var links = MatchingLinks(label: label)
        for entry in entries where entry.role == .assistant {
            links.visit(Document(parsing: entry.text))
        }
        guard links.destinations.count == 1, let destination = links.destinations.first else {
            return nil
        }

        return URL(string: destination)
    }

    /// Resolves an untrusted local link before opening it. Without
    /// `editsWorktreeFiles`, a plain click previews worktree files too.
    @concurrent
    func agentFileDestination(
        _ link: URL,
        in worktreePath: String,
        relativeTo directory: String? = nil,
        openExternally: Bool = false,
        editsWorktreeFiles: Bool = true,
    ) async throws -> AgentFileDestination {
        guard link.scheme == nil || link.isFileURL, (link.host ?? "").isEmpty || link.host == "localhost",
              link.query == nil, link.path.isEmpty == false, link.path.utf8.contains(0) == false
        else {
            throw SessionServiceError("This link does not name a local file.")
        }

        let base = URL(filePath: directory ?? worktreePath, directoryHint: .isDirectory)
        let path = URL(filePath: link.path, relativeTo: base).path
        let file: URL
        var line = link.fragment?.wholeMatch(of: /L([0-9]+)(?:-L[0-9]+)?/).flatMap { Int($0.1) }
        do {
            file = try SandboxFile.canonicalURL(at: path)
        } catch {
            guard let location = path.wholeMatch(of: /(.+?):([0-9]+)(?::[0-9]+)?/) else {
                throw error
            }

            file = try SandboxFile.canonicalURL(at: String(location.1))
            line = line ?? Int(location.2)
        }
        guard try file.path.hasPrefix(SandboxFile.canonicalURL(at: paths.sharedWorkspace).path + "/") else {
            throw SessionServiceError("The linked file is outside the shared workspace.")
        }

        let root = try SandboxFile.canonicalURL(at: worktreePath).path + "/"
        return try SandboxFile.inParent(of: file) { parent in
            if openExternally || editsWorktreeFiles && file.path.hasPrefix(root) {
                guard let destination: AgentFileDestination = try SandboxFile.withRegularFile(
                    file.lastPathComponent,
                    byteLimit: WorkspaceEditorFile.byteLimit,
                    relativeTo: parent,
                    perform: { _, attributes in
                        if openExternally {
                            // The agent can replace the path before Launch Services opens the file.
                            return .defaultApp(URL(filePath: "/.vol/\(attributes.st_dev)/\(attributes.st_ino)"))
                        }
                        return .editor(file: String(file.path.dropFirst(root.count)), line: line)
                    },
                ) else {
                    throw SessionServiceError("The linked file is missing: " + file.path)
                }

                return destination
            }
            guard let data = try SandboxFile.read(
                file.lastPathComponent, byteLimit: WorkspaceEditorFile.byteLimit, relativeTo: parent,
            ) else {
                throw SessionServiceError("The linked file is missing: " + file.path)
            }

            return try .preview(Self.previewCopy(of: file, data: data))
        }
    }

    private static let linkMatchByteLimit = 8_388_608

    private static func previewCopy(of file: URL, data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700],
        )
        let copy = directory.appending(path: file.lastPathComponent)
        do {
            try data.write(to: copy)
            return copy
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
