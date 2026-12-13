import MsgrCore
import MsgrDesign
import SwiftUI

/// Find contacts (MSGR-2.9-IOS), pushed from New message: explains what happens before the Contacts prompt, asks only
/// on Continue, offers Open Settings when iOS will not ask again (or to share more under limited access), and lists
/// the contacts on msgr; choosing one opens the conversation. Every visual value comes from `ChatListStyle`. Public so
/// the shell's onboarding (MSGR-4.19-IOS) shows the same screen as its find contacts step.
public struct FindContactsView: View {
    @Bindable var model: FindContactsModel
    let onOpened: @MainActor (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// `onOpened` receives the id of the conversation a chosen contact opened.
    public init(model: FindContactsModel, onOpened: @escaping @MainActor (String) -> Void) {
        self.model = model
        self.onOpened = onOpened
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ChatListStyle.sectionSpacing) {
                Text(model.explanation)
                    .font(ChatListStyle.bodyFont)
                    .foregroundStyle(ChatListStyle.requestSubtitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("find-contacts-explanation")
                content
                if model.offersSettings {
                    actionButton("Open Settings", identifier: "find-contacts-settings") { model.openSettings() }
                }
            }
            .padding(ChatListStyle.screenPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ChatListStyle.screenBackground.ignoresSafeArea())
        .navigationTitle("Find contacts")
        .task { await model.start() }
        .task(id: model.phase) { await model.observeVerification() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .checking, .searching:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: ChatListStyle.minHitTarget)
        case .needsPermission:
            actionButton("Continue", identifier: "find-contacts-continue") {
                Task { await model.continueWithContacts() }
            }
        case let .results(found):
            ForEach(Array(found.enumerated()), id: \.element.id) { index, contact in
                resultRow(contact, traceID: "find-contacts-row-\(index)")
            }
        case .failed:
            actionButton("Try again", identifier: "find-contacts-retry") {
                Task { await model.start() }
            }
        case .blocked:
            EmptyView()
        }
    }

    /// One match. `traceID` names the row's DEBUG press samples by its position, since every row shares one identifier.
    func resultRow(_ contact: DiscoveredContact, traceID: String) -> some View {
        let verified = model.isVerified(contact)
        let mark = verified == true ? "Safety number verified" : "No verification mark"
        let verificationValue = switch verified {
        case true?: "Marked by you"
        case false?: "Safety number not verified"
        case nil: "Safety number status unavailable"
        }
        return Button {
            if let id = model.choose(contact) {
                onOpened(id)
            }
        } label: {
            HStack(spacing: ChatListStyle.rowSpacing) {
                Text(AvatarMonogram.initials(for: contact.displayName))
                    .font(ChatListStyle.bodySemiBoldFont)
                    .foregroundStyle(ChatListStyle.chipText)
                    .frame(width: ChatListStyle.avatarSize, height: ChatListStyle.avatarSize)
                    .background(ChatListStyle.requestIconBackground, in: Circle())
                    .msgrVerifiedAvatar(verified == true)
                    // MSGR-33.7-IOS: the row is one VoiceOver element, so its label reads the dot (below).
                    .msgrScreenshotWarning(
                        contact.allowsScreenshots,
                        avatarSize: ChatListStyle.avatarSize,
                        identifierPrefix: traceID
                    )
                Text(contact.displayName)
                    .font(ChatListStyle.nameFont)
                    .foregroundStyle(ChatListStyle.name)
                Spacer(minLength: 0)
            }
            .frame(minHeight: ChatListStyle.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(traceID: traceID))
        .accessibilityLabel(
            "\(mark). Contact name, \(contact.displayName)"
                + (contact.allowsScreenshots ? ", \(MsgrScreenshotWarningDot.label)" : "")
        )
        .accessibilityValue(verificationValue)
        .accessibilityIdentifier("find-contacts-row")
    }

    private func actionButton(
        _ title: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ChatListStyle.bodySemiBoldFont)
                .foregroundStyle(ChatListStyle.selectedChipText)
                .frame(maxWidth: .infinity, minHeight: ChatListStyle.minHitTarget)
                .msgrPressFill(ChatListStyle.selectedChipFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier(identifier)
    }
}
