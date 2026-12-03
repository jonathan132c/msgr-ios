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
    struct IntentConversationDonor: ConversationDonating {
        func donate(_ donation: ConversationDonation) async {
            Task.detached(priority: .utility) {
                let interaction = INInteraction(intent: Self.intent(for: donation), response: nil)
                interaction.direction = .outgoing
                try? await interaction.donate()
            }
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
