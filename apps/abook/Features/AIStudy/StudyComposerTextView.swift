#if os(iOS)
import SwiftUI
import UIKit

/// The multiline SwiftUI inputs in the reader sheet do not report focus reliably.
struct StudyComposerTextView: UIViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var text: String
    @Binding var isEditing: Bool
    let label: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.backgroundColor = .clear
        view.textContainerInset = .init(top: 12, left: 0, bottom: 12, right: 0)
        view.textContainer.lineFragmentPadding = DesignTokens.spacing4
        view.accessibilityIdentifier = "aiComposerTextField"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.input = self
        if view.text != text {
            view.text = text
        }
        view.accessibilityLabel = label
        view.isEditable = isEnabled
        if !isEditing, view.isFirstResponder {
            view.resignFirstResponder()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(input: self)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var input: StudyComposerTextView

        init(input: StudyComposerTextView) {
            self.input = input
        }

        func textViewDidBeginEditing(_: UITextView) {
            input.isEditing = true
        }

        func textViewDidEndEditing(_: UITextView) {
            if input.isEditing {
                input.isEditing = false
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            input.text = textView.text
        }
    }
}
#endif
