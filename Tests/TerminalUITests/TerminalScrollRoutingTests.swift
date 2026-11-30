import AppKit
import SanductorDomain
@testable import TerminalUI
import Testing

@MainActor
struct TerminalScrollRoutingTests {
    // MARK: Internal

    @Test(arguments: [false, true])
    func `terminals skip window hit testing when scrolling another pane`(hidden: Bool) throws {
        let window = makeWindow()
        defer { window.close() }
        let wheel = try wheelEvent(in: window, cell: PaneTerminalView.cellSize(of: view))
        let event = try #require(NSEvent(cgEvent: wheel))
        let neighbour = HitTestCounter(frame: window.contentLayoutRect)
        window.contentView?.addSubview(neighbour)
        view.onScroll = { _, _, _, _ in Issue.record("Scrolling another pane reached the terminal") }
        if hidden {
            view.setActive(false)
        } else {
            view.setFrameOrigin(NSPoint(x: event.locationInWindow.x + 1, y: 0))
        }
        let hits = neighbour.hits
        #expect(view.routeWheel(event) === event)
        #expect(neighbour.hits == hits)
    }

    @Test(arguments: [false, true])
    func `wheel commands carry the cell under the pointer`(precise: Bool) throws {
        let window = makeWindow()
        defer { window.close() }
        var commands = [String]()
        view.onScroll = { upwards, lines, column, row in
            commands.append(HerdrTerminal.scrollCommand(upwards: upwards, lines: lines, column: column, row: row))
        }
        let cell = PaneTerminalView.cellSize(of: view)
        let wheel = try wheelEvent(in: window, cell: cell)
        wheel.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 3)
        var event = try #require(NSEvent(cgEvent: wheel))
        if precise {
            wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            wheel.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 1)
            wheel.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 1)
            wheel.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 1)
            event = try #require(NSEvent(cgEvent: wheel))
            #expect(event.hasPreciseScrollingDeltas)
            #expect(event.scrollingDeltaY > 0 && event.scrollingDeltaY < cell.height)
            for _ in 0 ..< Int((cell.height / event.scrollingDeltaY).rounded(.up)) {
                wheel.timestamp += 1_000_000
                event = try #require(NSEvent(cgEvent: wheel))
                #expect(view.routeWheel(event) == nil)
            }
        } else {
            #expect(view.routeWheel(event) == nil)
        }
        let command = try #require(commands.first)
        let records = command.split(separator: "\n")
        #expect(records.count == (precise ? 1 : 3))
        let record = try #require(records.first)
        let fields = try #require(JSONSerialization.jsonObject(
            with: Data(record.utf8),
        ) as? [String: Any])
        #expect(fields["direction"] as? String == "up")
        #expect(fields["lines"] as? Int == 1)
        #expect(fields["column"] as? Int == 7)
        #expect(fields["row"] as? Int == 4)
        _ = view.routeWheel(event)
        #expect(commands.count == 1)
    }

    @Test
    func `a trackpad flick keeps its full distance after the fingers lift`() throws {
        let window = makeWindow()
        defer { window.close() }
        let cell = PaneTerminalView.cellSize(of: view)
        let wheel = try wheelEvent(in: window, cell: cell)
        wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        var counts = [Int]()
        view.onScroll = { upwards, lines, _, _ in counts.append(upwards ? lines : -lines) }
        let flick: [(CGMomentumScrollPhase, Int)] = [(.begin, 8), (.continuous, 4), (.continuous, 2)]
        for (phase, lines) in flick {
            wheel.timestamp += 8_000_000
            wheel.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(phase.rawValue))
            wheel.setIntegerValueField(
                .scrollWheelEventPointDeltaAxis1, value: Int64(ceil(CGFloat(lines) * cell.height)),
            )
            let event = try #require(NSEvent(cgEvent: wheel))
            #expect(event.momentumPhase == (phase == .begin ? .began : .changed))
            #expect(view.routeWheel(event) == nil)
        }
        #expect(counts == [8, 4, 2])
    }

    // MARK: Private

    private final class HitTestCounter: NSView {
        // MARK: Lifecycle

        deinit {
            // Only counts hits during the test.
        }

        // MARK: Internal

        var hits = 0

        override func hitTest(_ point: NSPoint) -> NSView? {
            hits += 1
            return super.hitTest(point)
        }
    }

    private let view: PaneTerminalView = .init(frame: NSRect(x: 100, y: 30, width: 400, height: 203))

    private func makeWindow() -> NSWindow {
        view.hideScroller()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 300),
            styleMask: [],
            backing: .buffered,
            defer: false,
        )
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        return window
    }

    private func wheelEvent(in window: NSWindow, cell: CGSize) throws -> CGEvent {
        let mouse = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: view.convert(NSPoint(x: 7.5 * cell.width, y: view.bounds.height - 4.5 * cell.height), to: nil),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 0,
        ))
        let wheel = try #require(mouse.cgEvent)
        wheel.type = .scrollWheel
        return wheel
    }
}
