import AppKit
import SanductorData
import SwiftUI
@testable import TerminalUI
import Testing

extension TerminalKeyRoutingTests {
    @Test(arguments: [
        ("file:///Users/Shared/notes/review.md", "file:///Users/Shared/notes/review.md"),
        ("/Users/Shared/notes/a review.md", "/Users/Shared/notes/a%20review.md"),
        ("main.swift:12", "./main.swift:12"),
        ("Sources/App/main.swift:12:4", "./Sources/App/main.swift:12:4"),
    ])
    func `a detected path becomes a file destination`(text: String, expected: String) {
        #expect(PaneTerminalView.detectedFileURL(text)?.absoluteString == expected)
    }

    @Test(arguments: [
        "mailto:someone@example.org", "mailto:someone@example.org/path", "mailto:x/y", "tel:12345", "tel:1:2",
        "ftp://example.org/file.txt",
    ])
    func `a detected link with another scheme is not a file`(text: String) {
        #expect(PaneTerminalView.detectedFileURL(text) == nil)
    }

    @Test(arguments: [false, true])
    func `a detected path previews, deferring to an underlined label`(enabled: Bool) throws {
        let defaults = UserDefaults.standard
        let key = AppSettings.opensDetectedFileLinksKey
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }
        defaults.set(enabled, forKey: key)
        let pane = try Self.focusedPane(herdrBacked: true)
        defer { pane.window.close() }
        let coordinator = TerminalRepresentable.Coordinator(onProcessTerminated: nil)
        pane.view.terminalDelegate = coordinator
        var opened = [AgentOutputLink]()
        pane.view.agentOutputLink = Binding(get: { nil }, set: { link in
            if let link {
                opened.append(link)
            }
        })
        let path = "/Users/Shared/notes/review.md"
        let label = "docs/review.md"
        pane.view.feed(text: path + "\r\n\u{1B}[4m" + label + "\u{1B}[0m")
        try Self.click(pane.view, row: 0, column: 3)
        try Self.click(pane.view, row: 1, column: 3)
        let detected = try #require(URL(string: "./" + label))
        let expected: [AgentOutputLink] = try enabled
            ? [
                .detected(#require(URL(string: path)), openExternally: false),
                .label(label, openExternally: false, detected: detected),
            ]
            : [.label(label, openExternally: false)]
        #expect(opened == expected)
    }

    /// Hovers first: agent panes only open a detected link under the pointer.
    private static func click(_ view: PaneTerminalView, row: Int, column: Double) throws {
        let cell = PaneTerminalView.cellSize(of: view)
        let centre = 0.5
        let point = NSPoint(x: column * cell.width, y: view.bounds.height - (Double(row) + centre) * cell.height)
        let moved = try #require(NSEvent.mouseEvent(
            with: .mouseMoved,
            location: view.convert(point, to: nil),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: unsafe view.window?.windowNumber ?? 0,
            context: nil,
            eventNumber: 0,
            clickCount: 0,
            pressure: 0,
        ))
        view.mouseMoved(with: moved)
        try TerminalMouse.select(in: view, row: row, from: column, to: column)
    }
}
