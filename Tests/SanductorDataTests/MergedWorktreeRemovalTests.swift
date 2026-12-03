import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

// MARK: - MergedWorktreeRemovalTests

struct MergedWorktreeRemovalTests {
    @Test(arguments: ["locked", "merge", "delete"], [false, true])
    func `removal reports sudo only for leftover files`(action: String, filesRemain: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let worktree = Worktree(
            repositoryName: world.repository.name,
            repositoryPath: world.repository.path,
            branch: "topic",
            path: world.root + "/topic",
        )
        try await TestSupport.runGit(
            ["worktree", "add", "-b", "topic", worktree.path, "main"], in: world.repository.path,
        )
        let locked = action == "locked"
        if locked {
            try await TestSupport.runGit(["worktree", "lock", worktree.path], in: world.repository.path)
        }
        // A shared checkout can grant write access through an inherited ACL despite the mode.
        try await TestSupport.run(["/bin/chmod", "-RN", worktree.path])
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: worktree.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worktree.path) }
        let service = world.service(
            herdr: world.herdr, processes: SandboxRemovalRunner(path: worktree.path, filesRemain: filesRemain),
        )
        let item = WorktreeItem(worktree: worktree, session: nil, isDirty: false, aheadOfUpstream: 0)

        do {
            if action == "delete" {
                try await service.deleteWorktree(item: item)
            } else {
                #expect(try await service.cleanUpMergedWorktree(item: item, baseRef: "main") == nil)
            }
            #expect(locked == false && filesRemain == false)
        } catch {
            if locked {
                #expect(error is CommandError)
                #expect(error.localizedDescription.contains("sudo") == false)
            } else {
                #expect(filesRemain)
                #expect(error.localizedDescription.contains("sudo is required"))
                #expect(error.localizedDescription.contains(worktree.path))
            }
        }
        let kept = locked || filesRemain
        #expect(FileManager.default.fileExists(atPath: worktree.path) == kept)
        #expect(try await service.git.worktrees(of: world.repository).contains(worktree) == locked)
        #expect(await service.git.branchExists(repository: world.repository, branch: "topic") == kept)
    }
}

// MARK: - SandboxRemovalRunner

private struct SandboxRemovalRunner: ProcessRunner {
    let path: String
    let filesRemain: Bool

    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) async throws -> ProcessResult {
        try #require(arguments.contains("--user=sandvault-test"))
        try #require(FileManager.default.fileExists(atPath: path))
        if filesRemain {
            return ProcessResult(status: 0, standardOutput: "", standardError: "")
        }
        let shell = try #require(arguments.firstIndex(of: "/bin/zsh"))
        // Give the sandbox command its owner's access without requiring a second OS account.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        try await TestSupport.run(Array(arguments[shell...]))
        // The final filesystem state determines success, even when the command reports an error.
        return ProcessResult(status: 1, standardOutput: "", standardError: "Permission denied")
    }
}
