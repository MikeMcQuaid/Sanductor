#if os(iOS)
    import SanductorDomain
    @testable import SanductorInterface
    import SwiftUI
    import Testing
    import UIKit

    struct ReaderReplyInputTests {
        @Test
        func `the reply field keeps its place when the keyboard hides and returns`() throws {
            let host = UIHostingController(rootView: ReaderReplyField { _ in Issue.record("Unexpected send") })
            let root = try #require(host.view)
            root.frame = CGRect(x: 0, y: 0, width: 390, height: 100)
            root.layoutIfNeeded()
            var views = [root]
            while let view = views.popLast() {
                if let field = view as? ReaderReplyInput.TextView {
                    #expect(field.inputAccessoryView == nil)
                    #expect(field.bounds.width >= 250)
                    let frame = field.convert(field.bounds, to: root)
                    field.textViewDidEndEditing(field)
                    root.layoutIfNeeded()
                    #expect(field.input?.focused == false)
                    #expect(field.convert(field.bounds, to: root) == frame)
                    field.textViewDidBeginEditing(field)
                    root.layoutIfNeeded()
                    #expect(field.input?.focused == true)
                    #expect(field.convert(field.bounds, to: root) == frame)
                    return
                }
                views.append(contentsOf: view.subviews)
            }
            Issue.record("Missing Reader reply field")
        }

        @Test(arguments: [0, 5, 10])
        func `a pasted newline is validated and only Return sends the Reader draft`(caret: Int) throws {
            var draft = "Check this"
            var rejected = false
            var submissions = [String]()
            let view = ReaderReplyInput.TextView()
            view.text = draft
            view.delegate = view
            view.pasteDelegate = view
            let binding = Binding(get: { draft }, set: { value in
                if ReaderReply.accepts(value) {
                    draft = value
                } else {
                    rejected = true
                }
            })
            view.input = ReaderReplyInput(text: binding, focused: .constant(true)) { submissions.append(draft) }

            let position = try #require(view.position(from: view.beginningOfDocument, offset: caret))
            let range = try #require(view.textRange(from: position, to: position))
            view.selectedTextRange = range
            _ = view.textPasteConfigurationSupporting(view, performPasteOf: NSAttributedString(string: "\n"), to: range)
            #expect(rejected)
            #expect(submissions.isEmpty)
            #expect(binding.wrappedValue == "Check this")
            #expect(view.text == "Check this")
            let selection = try #require(view.selectedTextRange)
            #expect(view.offset(from: view.beginningOfDocument, to: selection.start) == caret)
            view.insertText("\n")
            #expect(submissions == ["Check this"])
        }
    }
#endif
