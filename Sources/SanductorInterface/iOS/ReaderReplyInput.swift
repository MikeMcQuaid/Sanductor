#if os(iOS)
    import SwiftUI
    import UIKit

    struct ReaderReplyInput: UIViewRepresentable {
        // MARK: Internal

        final class TextView: UITextView, UITextViewDelegate, UITextPasteDelegate {
            // MARK: Lifecycle

            deinit { /* No resources beyond the native text view. */ }

            // MARK: Internal

            var input: ReaderReplyInput?

            override func didMoveToWindow() {
                super.didMoveToWindow()
                updateFocus()
            }

            override func insertText(_ text: String) {
                if text == "\n", markedTextRange == nil {
                    input?.submit()
                } else {
                    super.insertText(text)
                }
            }

            func updateFocus() {
                guard window != nil, isEditable, let input, input.focused != isFirstResponder else {
                    return
                }

                if input.focused {
                    becomeFirstResponder()
                } else {
                    resignFirstResponder()
                }
            }

            func textViewDidBeginEditing(_: UITextView) {
                if input?.focused == false {
                    input?.focused = true
                }
            }

            func textViewDidEndEditing(_: UITextView) {
                if isEditable, input?.focused == true {
                    input?.focused = false
                }
            }

            func textPasteConfigurationSupporting(
                _: any UITextPasteConfigurationSupporting,
                performPasteOf paste: NSAttributedString,
                to range: UITextRange,
            ) -> UITextRange {
                let selection = NSRange(
                    location: offset(from: beginningOfDocument, to: range.start),
                    length: offset(from: range.start, to: range.end),
                )
                guard let input, let bounds = Range(selection, in: text) else {
                    return range
                }

                let edited = text.replacingCharacters(in: bounds, with: paste.string)
                input.text = edited
                guard input.text == edited else {
                    return range
                }

                selectedTextRange = range
                super.insertText(paste.string)
                return selectedTextRange ?? range
            }

            func textViewDidChange(_ textView: UITextView) {
                guard let input else {
                    return
                }

                input.text = textView.text
                if textView.text != input.text {
                    textView.text = input.text
                }
            }
        }

        @Binding var text: String
        @Binding var focused: Bool

        let submit: () -> Void

        func makeUIView(context _: Context) -> TextView {
            let view = TextView()
            view.delegate = view
            view.pasteDelegate = view
            view.returnKeyType = .send
            view.font = .preferredFont(forTextStyle: .body)
            view.adjustsFontForContentSizeCategory = true
            view.accessibilityLabel = "Reply to agent"
            view.backgroundColor = .clear
            view.textContainer.lineFragmentPadding = 0
            return view
        }

        func updateUIView(_ view: TextView, context: Context) {
            view.input = self
            if view.text != text {
                view.text = text
            }
            if view.isEditable != context.environment.isEnabled {
                view.isEditable = context.environment.isEnabled
            }
            view.updateFocus()
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: TextView, context _: Context) -> CGSize? {
            guard let width = proposal.width, let font = uiView.font else {
                return nil
            }

            let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let insets = uiView.textContainerInset
            let limit = ceil(font.lineHeight * Self.lines) + insets.top + insets.bottom
            return CGSize(width: width, height: min(size.height, limit))
        }

        // MARK: Private

        private static let lines: CGFloat = 4
    }
#endif
