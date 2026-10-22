#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrCore
    import MsgrProtocol
    import MsgrStorage

    /// DEBUG builds only (MSGR-5.13-IOS): `-msgr-ui-test-link-preview fixture|failing` gives the UI-test launch a
    /// scripted Generate preview — `fixture` answers `ConversationFixture.linkPreviewDraft` with the fixture photo as
    /// its thumbnail, `failing` refuses — that never reaches a network, behind the same stored "Generate link previews"
    /// switch as the live pipeline (off or unreadable: refused without a fetch). A sent card is stored with its text in
    /// one transaction, the thumbnail sealed into the launch's throwaway attachment store, exactly as the send path
    /// stores its own copy.
    extension UITestConversationMessaging {
        static let linkPreviewArgument = "-msgr-ui-test-link-preview"

        /// `fixture` or `failing`, or nil without the argument.
        static var linkPreviewMode: String? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: linkPreviewArgument), arguments.indices.contains(index + 1)
            else { return nil }
            return arguments[index + 1]
        }

        func linkPreviewsEnabled() async -> Bool {
            guard Self.linkPreviewMode != nil, let opened = try? database.database() else { return false }
            return (try? PreferencesStore(database: opened).read().linkPreviews) ?? false
        }

        func generateLinkPreview(conversationID _: String, url: URL) async throws -> LinkPreviewDraft {
            guard await linkPreviewsEnabled() else { throw LinkPreviewRefusal.disabled }
            guard Self.linkPreviewMode == "fixture" else { throw LinkPreviewRefusal.unavailable }
            return ConversationFixture.linkPreviewDraft(url: url, image: UITestFixtureMedia.photo())
        }

        /// The card stored with a sent text: only when its url is one of the body's links (the send path's rule).
        func storedLinkPreview(_ draft: LinkPreviewDraft?, body: String) -> NewLinkPreview? {
            guard let draft, LinkPreviewRules.previewURLMatchesBody(url: draft.url.absoluteString, body: body) else {
                return nil
            }
            let thumbnail = draft.image.flatMap { image in
                (try? attachmentStore?.storeOutgoing(plaintext: image)).map { file in
                    NewAttachment(
                        remoteID: nil,
                        contentType: "image/jpeg",
                        size: Int64(image.count),
                        digest: Data(count: 32),
                        localFile: file,
                        state: .stored
                    )
                }
            }
            return NewLinkPreview(
                url: draft.url.absoluteString,
                title: draft.title,
                description: draft.description,
                thumbnail: thumbnail
            )
        }
    }
#endif
