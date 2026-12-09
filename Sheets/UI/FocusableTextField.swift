import SwiftUI
import UIKit

/// A UIKit-backed text field whose focus is driven by a binding, and which keeps the keyboard up when return is pressed.
struct FocusableTextField: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var font: UIFont
    var alignment: NSTextAlignment = .natural
    var placeholder: String?
    var keyboardType: UIKeyboardType = .default
    var returnKey: UIReturnKeyType = .default
    var isEnabled = true
    let onReturn: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.font = font
        field.textAlignment = alignment
        field.textColor = .sheetsInk
        field.tintColor = .sheetsAccent
        field.returnKeyType = returnKey
        field.keyboardType = keyboardType
        if let placeholder {
            field.attributedPlaceholder = NSAttributedString(
                string: placeholder,
                attributes: [.foregroundColor: UIColor.sheetsInk2, .font: font]
            )
        }
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.text = text
        field.isEnabled = isEnabled
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.markedTextRange == nil, field.text != text {
            field.text = text
        }
        if field.isEnabled != isEnabled {
            field.isEnabled = isEnabled
        }
        if field.keyboardType != keyboardType {
            field.keyboardType = keyboardType
            if field.isFirstResponder { field.reloadInputViews() }
        }
        if isFocused, !field.isFirstResponder {
            DispatchQueue.main.async {
                guard coordinator.parent.isFocused, field.window != nil, !field.isFirstResponder else { return }
                field.becomeFirstResponder()
            }
        } else if !isFocused, field.isFirstResponder {
            DispatchQueue.main.async {
                guard !coordinator.parent.isFocused, field.isFirstResponder else { return }
                field.resignFirstResponder()
            }
        }
    }

    static func dismantleUIView(_ field: UITextField, coordinator: Coordinator) {
        if field.isFirstResponder {
            field.resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: FocusableTextField

        init(parent: FocusableTextField) { self.parent = parent }

        @objc func textChanged(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onReturn()
            return false
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            guard !parent.isFocused else { return }
            parent.isFocused = true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            guard parent.isFocused else { return }
            DispatchQueue.main.async {
                guard self.parent.isFocused, !textField.isFirstResponder else { return }
                self.parent.isFocused = false
            }
        }
    }
}
