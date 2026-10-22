#if DEBUG
    import Foundation
    import MsgrStorage

    /// MSGR-5.13-IOS fixture data (DEBUG only): an incoming text whose card arrived inside its (here: simulated)
    /// envelope, applied through `MessageStore.apply` like a received one, and the metadata the UI-test stub fetcher
    /// answers Generate preview with. Nothing here reaches a network.
    public extension ConversationFixture {
        /// The link the received card and the UI test's draft use.
        static let linkPreviewURL = "https://news.example/agreements/okafor?ref=msgr"
        static let linkPreviewIncomingText = "Signed copy is up: \(linkPreviewURL)"
        static let linkPreviewTitle = "Okafor & Co sign the draft agreement"
        static let linkPreviewDescription = "Both parties approved the final terms on Wednesday."
        /// The text the UI test types: a sentence with the link in the middle.
        static let linkPreviewDraftText = "Here it is \(linkPreviewURL) for tonight"

        /// The title the UI-test stub fetcher answers (distinct from the received card's, so a test tells them apart).
        static let linkPreviewDraftTitle = "What changed in the Okafor agreement"
        static let linkPreviewDraftDescription = "A summary of the final terms."

        /// The metadata the UI-test stub fetcher returns for any link (the thumbnail's bytes come from the caller).
        static func linkPreviewDraft(url: URL, image: Data?) -> LinkPreviewDraft {
            LinkPreviewDraft(
                url: url,
                title: linkPreviewDraftTitle,
                description: linkPreviewDraftDescription,
                image: image
            )
        }

        /// Adds, after the seeded conversation, Mara's `linkPreviewIncomingText` at 14:11 with its card (no thumbnail)
        /// applied in the message's own transaction. Returns its message id.
        @discardableResult
        static func seedLinkPreview(messages: MessageStore, calendar: Calendar) throws(MsgrStorageError) -> String {
            var components = DateComponents(year: 2026, month: 10, day: 7, hour: 14, minute: 11)
            components.calendar = calendar
            components.timeZone = calendar.timeZone
            let timestamp = Int64(((components.date ?? Date()).timeIntervalSince1970 * 1000).rounded())
            let outcome = try messages.apply(
                .text(
                    timestamp: timestamp,
                    body: linkPreviewIncomingText,
                    quote: nil,
                    linkPreview: NewLinkPreview(
                        url: linkPreviewURL,
                        title: linkPreviewTitle,
                        description: linkPreviewDescription,
                        thumbnail: nil
                    )
                ),
                guid: "fixture-link-preview",
                sourceAci: peerAci,
                sourceDeviceId: 1,
                receivedAt: timestamp
            )
            guard case let .storedText(messageID, _) = outcome else { throw .writeFailed }
            return messageID
        }
    }
#endif
