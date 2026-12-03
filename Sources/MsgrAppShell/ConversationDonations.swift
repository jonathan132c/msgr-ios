import Foundation
#if canImport(Intents)
    import Intents
#endif

/// What an accepted send tells the system about its conversation (MSGR-28.1-IOS): the opaque conversation id — the
/// same id the share extension resolves and `ShareFlow.send(to:)` writes under — and the title the chat list and the
/// share picker show. Never an aci, a phone number or any message content.
struct ConversationDonation: Equatable, Sendable {
    let conversationID: String
    /// The conversation's stored title, trimmed; nil when it has none.
    let title: String?
}

/// The seam an accepted send donates through (MSGR-28.1-IOS), so iOS can offer the conversation in the share sheet's
/// direct-share suggestion row. The live donor is `IntentConversationDonor`; tests inject a recording fake.
protocol ConversationDonating: Sendable {
    func donate(_ donation: ConversationDonation) async

    /// MSGR-11.209-IOS: withdraws every donation of `conversationID`, so a blocked or reported conversation no longer
    /// offers its title in the system's suggestions. Called by `LiveConversationMessaging` only after Block or Report
    /// succeeded. Declined: there is no conversation-delete flow to call it from — `MessageStore.deleteForMe` removes
    /// messages, not the conversation — so a future delete flow should call this seam too.
    func removeDonations(conversationID: String) async
}

#if canImport(Intents)
    /// The live donor (MSGR-28.1-IOS): one outgoing `INInteraction` of an `INSendMessageIntent` per accepted send.
    ///
    /// Invariants:
    /// - The intent carries ONLY `conversationIdentifier` (the opaque conversation id) and, when the conversation has a
    ///   title, `speakableGroupName` — no recipients (so no aci, number or contact handle), no sender, no content, no
    ///   attachments, no service name.
    /// - The donation is handed to the system and not awaited, and a failed one is dropped: it never fails or delays
    ///   the send it follows. Nothing here logs.
    /// - MSGR-11.209-IOS: every interaction is grouped under its conversation id (`groupIdentifier`), so
    ///   `removeDonations` deletes exactly that conversation's donations. Donations made before this change carry no
    ///   group and cannot be targeted; they age out of the suggestions on their own (`deleteAll` would also wipe every
    ///   legitimate suggestion).
    struct IntentConversationDonor: ConversationDonating {
        func donate(_ donation: ConversationDonation) async {
            Task.detached(priority: .utility) {
                try? await Self.interaction(for: donation).donate()
            }
        }

        /// Handed off like `donate`: never awaited, a failure dropped, nothing logged.
        func removeDonations(conversationID: String) async {
            Task.detached(priority: .utility) {
                try? await INInteraction.delete(with: conversationID)
            }
        }

        /// The outgoing interaction a donation hands to the system, grouped under its conversation id.
        static func interaction(for donation: ConversationDonation) -> INInteraction {
            let interaction = INInteraction(intent: intent(for: donation), response: nil)
            interaction.direction = .outgoing
            interaction.groupIdentifier = donation.conversationID
            return interaction
        }

        /// The intent a donation describes; the share extension reads `conversationIdentifier` back on a tap.
        static func intent(for donation: ConversationDonation) -> INSendMessageIntent {
            INSendMessageIntent(
                recipients: nil,
                outgoingMessageType: .outgoingMessageText,
                content: nil,
                speakableGroupName: donation.title.map { INSpeakableString(spokenPhrase: $0) },
                conversationIdentifier: donation.conversationID,
                serviceName: nil,
                sender: nil,
                attachments: nil
            )
        }
    }
#endif
