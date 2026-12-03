import MsgrDesign
import SwiftUI

/// One of the contact profile's three equal action buttons (Message, Voice, Video): a glyph over its label on the
/// raised surface, at least 44 pt tall, labelled for VoiceOver.
struct ContactProfileAction: View {
    let symbol: String
    let label: String
    let identifier: String
    let action: @MainActor () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: ContactProfileStyle.actionInnerGap) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: ContactProfileStyle.iconSize, height: ContactProfileStyle.iconSize)
                Text(label)
                    .font(ContactProfileStyle.captionFont)
            }
            .foregroundStyle(
                isEnabled ? ContactProfileStyle.actionForeground : ContactProfileStyle.actionDisabledForeground
            )
            .frame(maxWidth: .infinity, minHeight: ContactProfileStyle.actionHeight)
            .msgrPressFill(
                ContactProfileStyle.actionFill.fill(isEnabled: isEnabled),
                in: ContactProfileView.cardShape,
                traceID: identifier
            )
            .contentShape(ContactProfileView.cardShape)
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// One card row: the title, the value (muted unless the caller colours it, e.g. Verified in the accent), an optional
/// chevron and a 1 pt divider under it, at least 44 pt tall. With an `action` it is a button; without one a plain
/// element. Either way VoiceOver and UI tests read the title as its label and the value as its value. A disabled row
/// (`isDisabled`, e.g. Disappearing messages in a pending request or a blocked chat) is a disabled button: its title is
/// muted, it draws no chevron, and VoiceOver reads it as dimmed.
struct ContactProfileRow: View {
    let title: String
    let value: String
    let identifier: String
    let showsDivider: Bool
    var valueFont = ContactProfileStyle.bodyFont
    var valueColor = ContactProfileStyle.rowValue
    var showsChevron = false
    var isDisabled = false
    var action: (@MainActor () -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { content }
                .buttonStyle(MsgrPressStyle())
                .disabled(isDisabled)
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityIdentifier(identifier)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityIdentifier(identifier)
        }
    }

    private var content: some View {
        HStack(spacing: ContactProfileStyle.rowGap) {
            Text(title)
                .font(ContactProfileStyle.bodyFont)
                .foregroundStyle(ContactProfileStyle.rowLabelColor(isDisabled: isDisabled))
            Spacer(minLength: ContactProfileStyle.rowGap)
            HStack(spacing: ContactProfileStyle.valueGap) {
                Text(value)
                    .font(valueFont)
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                if showsChevron, !isDisabled {
                    Image(systemName: "chevron.right")
                        .resizable()
                        .scaledToFit()
                        .frame(width: ContactProfileStyle.chevronSize, height: ContactProfileStyle.chevronSize)
                        .foregroundStyle(ContactProfileStyle.chevron)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, ContactProfileStyle.rowPadding)
        .frame(maxWidth: .infinity, minHeight: max(ContactProfileStyle.rowHeight, ContactProfileStyle.minHitTarget))
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(ContactProfileStyle.rowDivider)
                    .frame(height: ContactProfileStyle.rowDividerHeight)
            }
        }
        .contentShape(Rectangle())
    }
}

extension View {
    /// A screen pushed from the contact profile (Verify safety number, Disappearing messages): its own Back, no
    /// navigation bar and no tab bar, like every screen the conversation pushes.
    func contactProfilePushed() -> some View {
        #if os(iOS)
            toolbar(.hidden, for: .navigationBar)
                .toolbar(.hidden, for: .tabBar)
                .navigationBarBackButtonHidden(true)
        #else
            navigationBarBackButtonHidden(true)
        #endif
    }
}

/// The conversation's push of the contact profile (MSGR-18.2-IOS): kept beside the profile so `ConversationView` only
/// holds the model and calls this.
extension View {
    func contactProfileDestination(
        _ profile: Binding<ContactProfileModel?>
    ) -> some View {
        navigationDestination(
            isPresented: Binding(get: { profile.wrappedValue != nil }, set: {
                if !$0 {
                    profile.wrappedValue = nil
                }
            })
        ) {
            if let model = profile.wrappedValue {
                ContactProfileView(model: model) { profile.wrappedValue = nil }
                    .contactProfilePushed()
            }
        }
    }
}
