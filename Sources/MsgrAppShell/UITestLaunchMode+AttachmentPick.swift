#if DEBUG
    import Foundation
    import MsgrConversationFeature

    extension UITestLaunchMode {
        /// `-msgr-ui-test-attachment-pick` (MSGR-25.4-IOS): Add attachment's File picks a small fixture text document
        /// instead of presenting the out-of-process importer, so AppearanceWalkthroughUITests can reach the real
        /// attachment preview sheet. Only ever read in a UI-test launch.
        static let attachmentPickArgument = "-msgr-ui-test-attachment-pick"

        /// The fixture document's name, as the preview sheet shows it.
        static let attachmentPickFileName = "walkthrough-notes.txt"

        /// The static seams feature modules read in a UI-test launch, installed once from `ShellView.init`: the
        /// reduced-motion overrides and the attachment pick. Because every UI-test launch runs this (and the
        /// reduced-motion override the typing-indicator and message-motion suites rely on), this file is deliberately
        /// NOT in scripts/ci/ui-policy.json's Appearance rule (MSGR-11.190-IOS): a change here runs the whole UI suite
        /// (`unmapped-or-shared`), never only MsgrUITests/Appearance*.
        @MainActor
        static func installStaticOverrides(arguments: [String] = ProcessInfo.processInfo.arguments) {
            installReduceMotionOverride(arguments: arguments)
            installAttachmentPick(arguments: arguments)
        }

        /// Installs `AttachmentMenuUITestPick.file` when the launch asks for it; every other launch leaves it nil.
        @MainActor
        static func installAttachmentPick(arguments: [String] = ProcessInfo.processInfo.arguments) {
            guard isActive(arguments: arguments), arguments.contains(attachmentPickArgument) else {
                AttachmentMenuUITestPick.file = nil
                return
            }
            let data = Data("msgr appearance walkthrough\n".utf8)
            AttachmentMenuUITestPick.file = AttachmentDraft(
                content: .data(data),
                contentType: "text/plain",
                fileName: attachmentPickFileName,
                byteCount: Int64(data.count)
            )
        }
    }
#endif
