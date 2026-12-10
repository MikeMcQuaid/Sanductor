import AppKit
import SanductorInterface
import SessionFeature
import SwiftUI
import TerminalUI
import Testing

extension WorktreePanesTests {
    @Test
    func `the visible Reader accepts a drag and Copy on its first visit`() async throws {
        let state = State()
        let host = NSHostingView(rootView: Readers(state: state))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false,
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        var views = [Int: NSView]()
        for index in [0, 1, 0] {
            state.selection = state.items[index]
            host.layoutSubtreeIfNeeded()
            let view = try #require(views[index] ?? interactionViews(in: host).first { candidate in
                views.values.contains(candidate) == false
            })
            views[index] = view
            let point = view.convert(NSPoint(x: 2, y: view.bounds.midY), to: nil)
            let parent = try #require(unsafe host.superview)
            let hit = try #require(host.hitTest(parent.convert(point, from: nil)))
            #expect(hit === view)
            func mouse(_ type: NSEvent.EventType, offset: CGFloat) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(
                    with: type,
                    location: NSPoint(x: point.x + offset, y: point.y),
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1,
                ))
            }
            // A headless window cannot become key. Dispatch the drag to its actual hit target.
            try hit.mouseDown(with: mouse(.leftMouseDown, offset: 0))
            try hit.mouseDragged(with: mouse(.leftMouseDragged, offset: 100))
            try hit.mouseUp(with: mouse(.leftMouseUp, offset: 100))
            try await Task.sleep(for: .milliseconds(20))
            #expect(window.firstResponder === view)
            #expect((view as? any NSUserInterfaceValidations)?.validateUserInterfaceItem(copy) == true)
        }
    }

    private struct Readers: View {
        let state: State

        var body: some View {
            WorktreePanes(items: state.items, selection: state.selection) { item, selected in
                VStack {
                    TranscriptLogView(entries: [.init(id: 0, role: .assistant, text: "Reply in " + item.id)]) { text in
                        MarkdownText(text)
                    }
                    ReaderReplyField(isActive: selected) { _ in Issue.record("Selecting a reply sent a message") }
                }
            }
        }
    }

    private func interactionViews(in view: NSView) -> [NSView] {
        if String(describing: type(of: view)).contains("NSTextInteractionView") {
            return [view]
        }
        return view.subviews.flatMap { interactionViews(in: $0) }
    }
}
