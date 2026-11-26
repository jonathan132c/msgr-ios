import MsgrCore
import MsgrDesign
import SwiftUI

#if os(iOS)
    import UIKit

    /// Applies an edit and its formatting atomically, before UIKit accepts another keystroke. An onChange
    /// rewrite can otherwise race later keyboard edits and replace a newer number with an older snapshot.
    struct PhoneNumberField: UIViewRepresentable {
        @Binding var text: String
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        func makeCoordinator() -> Coordinator {
            Coordinator(text: $text)
        }

        func makeUIView(context: Context) -> UITextField {
            let field = UITextField()
            field.delegate = context.coordinator
            field.textContentType = .telephoneNumber
            field.keyboardType = .numbersAndPunctuation
            field.autocorrectionType = .no
            field.accessibilityLabel = "Phone number"
            field.accessibilityIdentifier = "registration-number-field"
            field.attributedPlaceholder = NSAttributedString(
                string: "+1 (555) 010-1234",
                attributes: [.foregroundColor: MsgrColor.dynamicUIColor(MsgrColor.muted)]
            )
            // MSGR-25.4-IOS: trait-resolved colors, so the field follows a live light / dark switch.
            field.textColor = MsgrColor.dynamicUIColor(MsgrColor.text)
            field.tintColor = MsgrColor.dynamicUIColor(MsgrColor.accent)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return field
        }

        func updateUIView(_ field: UITextField, context: Context) {
            _ = dynamicTypeSize
            context.coordinator.text = $text
            field.font = MsgrFont.scaledUIFont(MsgrFont.monoMedium, size: MsgrMetric.bodySize)
            if field.text != text {
                field.text = text
            }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
            CGSize(
                width: proposal.width ?? uiView.intrinsicContentSize.width,
                height: uiView.intrinsicContentSize.height
            )
        }

        final class Coordinator: NSObject, UITextFieldDelegate {
            var text: Binding<String>

            init(text: Binding<String>) {
                self.text = text
            }

            func textField(
                _ field: UITextField,
                shouldChangeCharactersIn range: NSRange,
                replacementString replacement: String
            ) -> Bool {
                let current = field.text ?? ""
                guard let edit = Range(range, in: current) else { return false }
                let proposed = current.replacingCharacters(in: edit, with: replacement)
                let formatted = PhoneNumberFormatter.format(proposed)
                let prefix = String(current[..<edit.lowerBound]) + replacement
                let digitsBeforeCursor = prefix.filter { $0.isASCII && $0.isNumber }.count
                field.text = formatted
                // Keep the cursor beside the edited digits when formatting inserts punctuation.
                let offset = Self.cursorOffset(in: formatted, afterDigits: digitsBeforeCursor)
                if let position = field.position(from: field.beginningOfDocument, offset: offset) {
                    field.selectedTextRange = field.textRange(from: position, to: position)
                }
                text.wrappedValue = formatted
                return false
            }

            private static func cursorOffset(in text: String, afterDigits count: Int) -> Int {
                guard count > 0 else { return text.hasPrefix("+") ? 1 : 0 }
                var seen = 0
                for (offset, character) in text.enumerated() {
                    if character.isASCII, character.isNumber {
                        seen += 1
                    }
                    if seen == count {
                        return offset + 1
                    }
                }
                return text.utf16.count
            }
        }
    }
#else
    struct PhoneNumberField: View {
        @Binding var text: String

        var body: some View {
            TextField("Phone number", text: $text, prompt: Text("+1 (555) 010-1234"))
                .accessibilityLabel("Phone number")
                .accessibilityIdentifier("registration-number-field")
                .onChange(of: text) { _, value in
                    let formatted = PhoneNumberFormatter.format(value)
                    if formatted != value {
                        text = formatted
                    }
                }
        }
    }
#endif
