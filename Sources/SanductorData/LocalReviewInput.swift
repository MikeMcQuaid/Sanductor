import CryptoKit
import Foundation
import SanductorDomain

/// A frozen view of the hunks and commit messages being reviewed.
public enum LocalReviewInput {
    // MARK: Public

    /// The displayed hunks with both old and new line numbers.
    public static func snapshot(files: [DiffFile]) -> String {
        files.lazy
            .map { file in
                file.path + "\n" + file.hunks
                    .lazy
                    .map { hunk in
                        var oldLine = hunk.oldStart
                        var newLine = hunk.newStart
                        return hunk.lines
                            .lazy
                            .map { line in
                                let old = line.kind == .addition ? "" : String(oldLine)
                                let new = line.kind == .deletion ? "" : String(newLine)
                                if line.kind != .addition {
                                    oldLine += 1
                                }
                                if line.kind != .deletion {
                                    newLine += 1
                                }
                                let marker = line.kind == .addition ? "+" : line.kind == .deletion ? "-" : " "
                                return old + "\t" + new + "\t" + marker + line.content
                            }
                            .joined(separator: "\n")
                    }
                    .joined(separator: "\n\n")
            }
            .joined(separator: "\n\n")
    }

    /// A stable identity for a diff or worktree revision.
    public static func fingerprint(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    // MARK: Internal

    static let byteLimit = 262_144
    static let findingLimit = 50

    static let schema = """
    {"type":"object","properties":{"findings":{"type":"array","maxItems":50,"items":{
    "type":"object","properties":{"path":{"type":"string"},"line":{"type":["integer","null"]},
    "title":{"type":"string"},"body":{"type":"string"}},
    "required":["path","line","title","body"],"additionalProperties":false}}},
    "required":["findings"],"additionalProperties":false}
    """

    static func prompt(
        instructions: String,
        snapshot: String,
        commitContext: String = "",
        uncommittedSnapshot: String = "",
    ) throws -> String {
        guard snapshot.isEmpty == false || commitContext.isEmpty == false else {
            throw SessionServiceError("There are no uncommitted changes to review. Choose a commit or branch instead.")
        }
        guard (commitContext.isEmpty ? snapshot : uncommittedSnapshot).utf8.count <= byteLimit else {
            throw SessionServiceError("Uncommitted changes exceed 256 KiB. Commit them, then review the commit.")
        }
        guard instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
              instructions.utf8.count <= byteLimit
        else {
            throw SessionServiceError("Enter a review prompt smaller than 256 KiB.")
        }

        return BuiltInPrompt.reviewInput.render(["brief": instructions, "commits": commitContext, "diff": snapshot])
    }

    static func threads(from output: String, files: [DiffFile], reviewer: AgentKind) throws -> [ReviewThread] {
        guard output.utf8.count <= byteLimit else {
            throw SessionServiceError("The reviewer returned too much text. Review a smaller scope.")
        }

        let result = try JSONDecoder().decode(Result.self, from: Data(output.utf8))
        guard result.findings.count <= findingLimit else {
            throw SessionServiceError("The reviewer returned too many findings. Review a smaller scope.")
        }

        return try result.findings.enumerated().map { index, finding in
            guard let file = files.first(where: { $0.path == finding.path }),
                  finding.path.hasPrefix("/") == false,
                  finding.path.split(separator: "/").contains("..") == false,
                  finding.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  finding.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                  [finding.path, finding.title, finding.body].allSatisfy(Self.hasSafeCharacters),
                  finding.line.map({ line in
                      line > 0 && file.hunkIndex(containing: line) != nil
                  }) ?? true
            else {
                throw SessionServiceError("The reviewer returned an invalid finding or an anchor outside the diff.")
            }

            return ReviewThread(
                id: "R" + String(index + 1),
                path: finding.path,
                line: finding.line,
                isResolved: false,
                comments: [
                    ReviewThreadComment(author: reviewer.displayName, body: finding.title + "\n\n" + finding.body),
                ],
                resolveID: "",
                codeContext: context(file: file, line: finding.line),
            )
        }
    }

    // MARK: Private

    private struct Result: Decodable {
        let findings: [Finding]
    }

    private struct Finding: Decodable {
        let path: String
        let line: Int?
        let title: String
        let body: String
    }

    private static func hasSafeCharacters(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            scalar == "\n" || scalar == "\t" || CharacterSet.controlCharacters.contains(scalar) == false
        }
    }
}
