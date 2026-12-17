import Foundation
@testable import SanductorData
import Testing

/// The sandbox keychain check: what the probe asks and what it
/// advises.
struct KeychainHealthTests {
    @Test(arguments: [false, true])
    func `a locked dedicated keychain never triggers a credential lookup`(hasLegacy: Bool) async throws {
        let root = try TestSupport.temporaryDirectory("keychain")
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/Library/Keychains", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: root + "/Library/Keychains/sandvault.keychain-db", contents: nil)
        if hasLegacy {
            FileManager.default.createFile(atPath: root + "/Library/Keychains/login.keychain-db", contents: nil)
        }
        let script = "security() { [[ \"${1}\" == find-generic-password ]] && touch "
            + (root + "/looked-up").shellQuoted + "; return 1; }; "
            + KeychainHealth.probe.replacing("${HOME}", with: root)
        let result = try await TestSupport.run(TestSupport.sudoLoginArguments(["/bin/zsh", "-fc", script]))
        #expect(result.standardOutput.contains("sandvault-locked"))
        #expect(FileManager.default.fileExists(atPath: root + "/looked-up") == false)
        let advice = KeychainHealth.advice(
            from: result.standardOutput, sandboxUser: "sandvault-test", sandboxHome: root,
        )
        #expect(advice?.contains(root + "/Library/Keychains/sandvault.keychain-db") == true)
        #expect(advice?.contains("login.keychain-db") == false)
    }

    @Test
    func `only a shut legacy keychain still holding credentials earns advice`() {
        let advice = KeychainHealth.advice(
            from: "legacy-locked\n",
            sandboxUser: "sandvault-mike",
            sandboxHome: "/Users/sandvault-mike",
        )
        #expect(advice?.contains("`sv build --rebuild`") == true)
        #expect(advice?.contains("/Users/sandvault-mike/Library/Keychains/login.keychain-db") == true)
        #expect(advice?.contains("sandvault.keychain-db") == false)
        #expect(advice?.contains("`sv claude`") == true)
        for answer in ["no-legacy\n", "legacy-opens\n", "migrated\n", "", "zsh: command not found: security\n"] {
            let quiet = KeychainHealth.advice(
                from: answer,
                sandboxUser: "sandvault-mike",
                sandboxHome: "/Users/sandvault-mike",
            )
            #expect(quiet == nil)
        }
    }

    @Test(arguments: ["login", "sandvault"])
    func `repeated repairs preserve earlier backups`(_ name: String) async throws {
        let root = try TestSupport.temporaryDirectory("keychain")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let directory = root + "/Library/Keychains"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let keychain = directory + "/" + name + ".keychain-db"
        let advice = try #require(KeychainHealth.advice(
            from: name == "login" ? "legacy-locked" : "sandvault-locked",
            sandboxUser: "sandvault-test",
            sandboxHome: root,
        ))
        let prefix = "sudo --user=sandvault-test "
        let command = try #require(advice.split(separator: "`").first { $0.hasPrefix(prefix) })
        try "original".write(toFile: keychain + ".backup", atomically: true, encoding: .utf8)
        for contents in ["first", "second"] {
            try contents.write(toFile: keychain, atomically: true, encoding: .utf8)
            try await TestSupport.run(["/bin/zsh", "-fc", String(command.dropFirst(prefix.count))])
            #expect(FileManager.default.fileExists(atPath: keychain) == false)
        }
        #expect(try String(contentsOfFile: keychain + ".backup", encoding: .utf8) == "original")
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory).map { file in
            try String(contentsOfFile: directory + "/" + file, encoding: .utf8)
        }
        #expect(backups.sorted() == ["first", "original", "second"])
    }

    @Test
    func `the probe never looks a shut keychain up`() {
        // A lookup in a keychain that will not open raises the very
        // dialog the check exists to warn about.
        let lookups = KeychainHealth.probe.components(separatedBy: "find-generic-password")
        #expect(lookups.count == 2)
        #expect(lookups[1].contains("${own}"))
        #expect(lookups[1].contains("${legacy}") == false)
        #expect(KeychainHealth.probe.contains("unlock-keychain -p '' \"${legacy}\""))
    }
}
