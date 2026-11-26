#if DEBUG
    import Foundation

    /// DEBUG builds only (MSGR-25.4-IOS): XCUITest cannot drive the out-of-process file importer, so a UI-test launch
    /// with `-msgr-ui-test-attachment-pick` installs a document here and Add attachment's File action picks it at once
    /// — through the same `ConversationModel.pickAttachment` → `AttachmentPreviewSheet` path a real pick takes. A
    /// static seam like `TypingIndicatorMotion.uiTestReducesMotion`, because the conversation is hosted in its own
    /// UIKit hosting controller (`SecureContainer`). nil in every other launch, and compiled out of Release.
    @MainActor
    public enum AttachmentMenuUITestPick {
        /// The document File picks instead of presenting the importer; nil presents the importer.
        public static var file: AttachmentDraft?
    }
#endif
