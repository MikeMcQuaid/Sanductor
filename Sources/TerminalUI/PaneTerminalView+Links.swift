import SanductorData
import SwiftTerm
import SwiftUI

// MARK: - AgentOutputLink

public enum AgentOutputLink: Equatable {
    case destination(URL, openExternally: Bool)
    /// An underlined label; `detected` is the plain-text path under
    /// it, opened when the transcript names no destination.
    case label(String, openExternally: Bool, detected: URL? = nil)
    /// A plain-text path SwiftTerm found, previewed even inside the
    /// worktree.
    case detected(URL, openExternally: Bool)
}

public extension EnvironmentValues {
    /// The link selected in the visible agent session.
    @Entry var agentOutputLink: Binding<AgentOutputLink?>?
}

extension PaneTerminalView {
    /// Notes a plain-text path SwiftTerm detected, when Settings opts
    /// in; `mouseUp` opens it unless an underlined label claims the click.
    func noteDetectedLink(_ text: String) {
        if UserDefaults.standard.bool(forKey: AppSettings.opensDetectedFileLinksKey) {
            detectedLink = Self.detectedFileURL(text)
        }
    }

    /// A `file://` URL or path SwiftTerm found in plain text, shaped
    /// for `agentFileDestination`: a relative path such as
    /// `main.swift:12` would otherwise parse as a URL scheme.
    static func detectedFileURL(_ text: String) -> URL? {
        if text.lowercased().hasPrefix("file:") {
            return URL(string: text)
        }
        // A scheme-shaped prefix is a URL (`tel:123`, `mailto:a/b`)
        // unless it is a file name followed by a line and column.
        if let colon = text.firstIndex(of: ":"),
           text[..<colon].wholeMatch(of: /[A-Za-z][A-Za-z0-9+.-]*/) != nil,
           text[..<colon].contains(".") == false
           || text[text.index(after: colon)...].wholeMatch(of: /[0-9]+(?::[0-9]+)?/) == nil
        {
            return nil
        }

        let path = text.hasPrefix("/") ? text : "./" + text
        return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap(URL.init(string:))
    }

    /// Match SwiftTerm's drag threshold, including a drag into the next cell.
    func isClick(_ event: NSEvent, from press: NSEvent) -> Bool {
        let start = convert(press.locationInWindow, from: nil)
        let end = convert(event.locationInWindow, from: nil)
        let cell = Self.cellSize(of: self)
        guard cell.width > 0, cell.height > 0 else {
            return false
        }

        // SwiftTerm uses half a cell with a three-point minimum.
        // swiftlint:disable:next no_magic_numbers
        let threshold = max(3, min(cell.width, cell.height) / 2)
        return hypot(end.x - start.x, end.y - start.y) < threshold
            && gridPosition(at: start, cell: cell) == gridPosition(at: end, cell: cell)
    }

    /// Read the styled cells only when the user clicks a label without a target.
    func underlinedLabel(at point: NSPoint) -> String? {
        let cell = Self.cellSize(of: self)
        guard bounds.contains(point), cell.width > 0, cell.height > 0 else {
            return nil
        }

        let (row, column) = gridPosition(at: point, cell: cell)
        guard let rows = terminalContentSnapshot(region: .viewport)?.rows, rows.indices.contains(row),
              rows[row].cells.indices.contains(column), rows[row].cells[column].attribute.style.contains(.underline)
        else {
            return nil
        }

        let first = rows[...row].lastIndex { $0.isWrapped == false } ?? rows.startIndex
        let limit = rows.dropFirst(row + 1).firstIndex { $0.isWrapped == false } ?? rows.endIndex
        let cells = rows[first ..< limit].flatMap(\.cells)
        let index = rows[first ..< row].reduce(column) { $0 + $1.cells.count }
        let start = cells[..<index].lastIndex { $0.attribute.style.contains(.underline) == false }.map { $0 + 1 } ?? 0
        let end = cells[index...].firstIndex { $0.attribute.style.contains(.underline) == false } ?? cells.endIndex
        return cells[start ..< end].filter { $0.width > 0 }.map { $0.isBlank ? " " : $0.text }.joined()
    }

    private func gridPosition(at point: NSPoint, cell: CGSize) -> (row: Int, column: Int) {
        (Int(floor((bounds.height - point.y) / cell.height)), Int(floor(point.x / cell.width)))
    }
}
