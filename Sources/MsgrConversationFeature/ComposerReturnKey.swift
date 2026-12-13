import MsgrDesign
import SwiftUI

/// What a hardware Return key does in the composer (MSGR-32.3-IOS): pure, so the whole truth table is unit-tested.
///
/// Return sends and Shift-Return inserts a newline, but only where `enabled` — the conversation column of the regular
/// layout while a hardware keyboard is attached. Everywhere else (the compact screen, no hardware keyboard) the key
/// passes through to the text field, which inserts a newline exactly as it did before this ticket.
enum ComposerReturnKey {
    enum Action: Equatable {
        /// Send the draft; the key is consumed.
        case send
        /// Leave the key to the text field (a newline).
        case passThrough
        /// Consume the key and do nothing: Return on an empty composer must not insert a blank line.
        case swallow
    }

    static func action(shift: Bool, enabled: Bool, canSend: Bool) -> Action {
        guard enabled, !shift else { return .passThrough }
        return canSend ? .send : .swallow
    }
}

/// The composer field's hardware-keyboard behaviour (MSGR-32.3-IOS, design/msgr/iPadMain.dc.html line 120): while
/// `enabled`, Return sends (`ComposerReturnKey`) and the field's row ends in the "Return to send" hint, 10 pt after
/// the text, inside the field's own fill. Disabled, the content is wrapped in a one-child stack and nothing else
/// changes.
struct ComposerHardwareKeyboard: ViewModifier {
    let enabled: Bool
    let canSend: Bool
    let send: @MainActor () -> Void

    func body(content: Content) -> some View {
        HStack(spacing: ConversationStyle.composerHintGap) {
            content
            if enabled {
                Text(ConversationPresenter.returnToSendHint)
                    .font(ConversationStyle.composerHintFont)
                    .foregroundStyle(ConversationStyle.composerHintInk)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("conversation-return-hint")
                    .msgrTestFrame("conversation-return-hint")
            }
        }
        .onKeyPress(.return, phases: .down) { press in
            let action = ComposerReturnKey.action(
                shift: press.modifiers.contains(.shift), enabled: enabled, canSend: canSend
            )
            switch action {
            case .send:
                send()
                return .handled
            case .swallow:
                return .handled
            case .passThrough:
                return .ignored
            }
        }
    }
}
