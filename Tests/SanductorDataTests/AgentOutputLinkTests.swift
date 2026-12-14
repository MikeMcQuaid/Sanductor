import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

struct AgentOutputLinkTests {
    @Test(arguments: ["four po**se**s", "four po&#115;es"])
    func `a formatted word preserves every destination for its rendered label`(spelling: String) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let transcript = URL(filePath: world.root).appending(path: "test.jsonl")
        let plain = #"{"type":"assistant","message":{"content":"[four poses](a.jpg)"}}"#
        let styled = #"{"message":{"content":"[\#(spelling)](b.jpg)"},"type":"assistant"}"#
        try styled.write(to: transcript, atomically: true, encoding: .utf8)
        #expect(await world.service.linkDestination(label: "four poses", transcript: transcript)?.path == "b.jpg")
        try (plain + "\n" + styled).write(to: transcript, atomically: true, encoding: .utf8)
        #expect(await world.service.linkDestination(label: "four poses", transcript: transcript) == nil)
    }

    @Test
    func `ordinary mentions of a short label do not hide its link in a large transcript`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let transcript = URL(filePath: world.root).appending(path: "test.jsonl")
        let output = String(repeating: "click here ", count: 800_000)
        let tool = #"{"type":"tool","text":"\#(output)"}"#
        let reply = #"{"type":"assistant","message":{"content":[{"type":"text","text":"[here](https://x.test)"}]}}"#
        try (tool + "\n" + reply).write(to: transcript, atomically: true, encoding: .utf8)
        #expect(await world.service.linkDestination(label: "here", transcript: transcript)?.host == "x.test")
    }

    @Test
    func `the editor saves the original file and refuses a path redirected after the click`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path + "/script"
        let outside = world.root + "/outside"
        try "original".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        let file = try #require(world.service.workspaceEditorFile(at: path, in: world.repository.path))
        #expect(try file.read() == Data("original".utf8))
        try file.save("edited")
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "edited")
        #expect(FileManager.default.isExecutableFile(atPath: path))
        try FileManager.default.moveItem(atPath: path, toPath: outside)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: outside)
        #expect(throws: (any Error).self) { try file.read() }
        #expect(throws: (any Error).self) { try file.save("redirected") }
        #expect(try String(contentsOfFile: outside, encoding: .utf8) == "edited")
    }

    @Test(arguments: AgentKind.allCases)
    func `a labelled worktree file opens in the editor`(agent: AgentKind) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let image = URL(filePath: world.repository.path).appending(path: "four poses.jpg")
        try Data("fixture".utf8).write(to: image)
        let label = "four poses side by side"
        let link = "[**four poses** side by side](four%20poses.jpg)"
        let record =
            switch agent {
            case .codexCLI:
                #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":["#
                    + #"{"type":"output_text","text":"\#(link)"}]}}"#

            case .claudeCode:
                #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(link)"}]}}"#
            }
        let transcript = URL(filePath: world.root).appending(path: "test.jsonl")
        try (record + "\n").write(to: transcript, atomically: true, encoding: .utf8)
        let destination = try #require(await world.service.linkDestination(label: label, transcript: transcript))
        #expect(try await world.service.agentFileDestination(destination, in: world.repository.path)
            == .editor(file: image.lastPathComponent, line: nil))
        let line = try #require(URL(string: "four%20poses.jpg#L12"))
        #expect(try await world.service.agentFileDestination(line, in: world.repository.path)
            == .editor(file: image.lastPathComponent, line: 12))
        let numbered = URL(filePath: image.path + ":9:3")
        #expect(try await world.service.agentFileDestination(numbered, in: world.repository.path)
            == .editor(file: image.lastPathComponent, line: 9))
        let detected = try #require(URL(string: "./four%20poses.jpg:7"))
        #expect(try await world.service.agentFileDestination(detected, in: world.repository.path)
            == .editor(file: image.lastPathComponent, line: 7))
        guard case let .preview(preview) = try await world.service.agentFileDestination(
            detected, in: world.repository.path, editsWorktreeFiles: false,
        ) else {
            Issue.record("A detected worktree file should preview")
            return
        }

        #expect(preview.lastPathComponent == image.lastPathComponent)
        try? FileManager.default.removeItem(at: preview.deletingLastPathComponent())
        try (record + "\n" + record.replacing("four%20poses.jpg", with: "other.jpg"))
            .write(to: transcript, atomically: true, encoding: .utf8)
        #expect(await world.service.linkDestination(label: label, transcript: transcript) == nil)
    }

    @Test
    func `a command click opens the original worktree document even if its path is replaced`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let file = URL(filePath: world.repository.path).appending(path: "My Notes.pdf")
        try Data("original".utf8).write(to: file)
        let link = try #require(URL(string: "My%20Notes.pdf#L12"))
        guard case let .defaultApp(target) = try await world.service.agentFileDestination(
            link, in: world.repository.path, openExternally: true,
        ) else {
            Issue.record("Cmd-click should open the PDF in its default app")
            return
        }

        #expect(try target.resourceValues(forKeys: [.nameKey]).name == file.lastPathComponent)
        try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appending(path: "Moved.pdf"))
        try Data("replacement".utf8).write(to: file)
        #expect(try Data(contentsOf: target) == Data("original".utf8))
    }

    @Test(arguments: [false, true])
    func `neighbouring files follow the click and links outside the workspace are refused`(
        openExternally: Bool,
    ) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let image = URL(filePath: world.repository.path).appending(path: "four poses.jpg")
        let neighbour = URL(filePath: world.repository.path + "-other")
        try FileManager.default.createDirectory(at: neighbour, withIntermediateDirectories: true)
        let otherFile = neighbour.appending(path: image.lastPathComponent)
        try Data("fixture".utf8).write(to: otherFile)
        let aliasToNeighbour = image.deletingLastPathComponent().appending(path: "elsewhere")
        try FileManager.default.createSymbolicLink(at: aliasToNeighbour, withDestinationURL: otherFile)
        switch try await world.service.agentFileDestination(
            aliasToNeighbour, in: world.repository.path, openExternally: openExternally,
        ) {
        case let .preview(preview):
            defer { try? FileManager.default.removeItem(at: preview.deletingLastPathComponent()) }
            #expect(openExternally == false)
            #expect(preview.lastPathComponent == image.lastPathComponent)
            #expect(preview != otherFile)
            #expect(try Data(contentsOf: preview) == Data("fixture".utf8))

        case let .defaultApp(target):
            #expect(openExternally)
            try Data("edited".utf8).write(to: target)
            #expect(try Data(contentsOf: otherFile) == Data("edited".utf8))

        case .editor:
            Issue.record("The editor should only open files in its own worktree")
        }
        let outside = URL(filePath: world.root).appending(path: "outside")
        try Data().write(to: outside)
        let alias = URL(filePath: world.repository.path).appending(path: "outside.jpg")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        let remote = try #require(URL(string: "file://other/file"))
        for rejected in [outside, alias, URL(filePath: world.repository.path), remote] {
            await #expect(throws: (any Error).self) {
                _ = try await world.service.agentFileDestination(
                    rejected, in: world.repository.path, openExternally: openExternally,
                )
            }
        }
    }
}
