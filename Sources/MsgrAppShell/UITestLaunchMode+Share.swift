#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrProtocol
    import MsgrStorage

    extension UITestLaunchMode {
        /// `-msgr-ui-test-share text|image` (MSGR-28.4-IOS): the throwaway store starts with one pending share for the
        /// seeded conversation, written exactly as the share extension's `ShareOutbox` writes it — `text` a shared
        /// link, `image` the fixture photo sealed into the throwaway attachment store with its key in the row — so the
        /// app's production drain (`ShareInbox`) places it. Only a UI-test launch that asks for it drains shares at
        /// all, so every other UI test's launch is untouched.
        static let shareArgument = "-msgr-ui-test-share"

        /// The link the `text` fixture shares.
        static let sharedLinkFixture = "https://example.org/shared-from-safari"

        static func shareFixture(arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
            guard isActive(arguments: arguments), let index = arguments.firstIndex(of: shareArgument),
                  arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }

        /// Seeds the requested pending share into a freshly created seeded store.
        static func seedShares(
            into database: MsgrDatabase,
            attachmentStore: EncryptedAttachmentStore,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) throws(MsgrStorageError) {
            let shares = PendingShareStore(database: database)
            switch shareFixture(arguments: arguments) {
            case "text":
                try shares.insert([.url(sharedLinkFixture)], conversationID: ConversationFixture.conversationID)
            case "image":
                let photo = UITestFixtureMedia.photo()
                guard let file = try? attachmentStore.storeOutgoing(plaintext: photo) else { throw .writeFailed }
                try shares.insert(
                    [.image(file: file, contentType: "image/jpeg", byteCount: Int64(photo.count))],
                    conversationID: ConversationFixture.conversationID
                )
            default:
                return
            }
        }
    }
#endif
