@testable import MsgrAppShell
@testable import MsgrChatsFeature
import MsgrDesign
@testable import MsgrStoriesFeature
import SwiftUI
import XCTest

/// MSGR-27.8-IOS AC4 (shell, chats and stories): the source audit found no flat destructive FILL in these modules
/// beyond the Delete folder confirmation; their warn uses are semantic indicators (a missed call) and destructive or
/// failure text on normal backgrounds, which stay the solid flat `warn`.
final class ShellWarnFillAuditTests: XCTestCase {
    func testIndicatorsAndDestructiveTextStayTheFlatWarn() {
        let flat: [(String, Color)] = [
            ("missed call", CallHistoryStyle.missed),
            ("call history error", CallHistoryStyle.errorText),
            ("onboarding error", OnboardingStyle.errorForeground),
            ("restore failure", RegistrationRestoreStyle.failureForeground),
            ("story composer warning", StoryComposerStyle.warn),
            ("Delete <folder> row glyph", ChatListStyle.foldersDelete),
            ("folder menu Delete folder", ChatListStyle.folderMenuDelete),
            ("chat list error", ChatListStyle.errorText),
        ]
        for (name, color) in flat {
            XCTAssertEqual(color, MsgrColor.warn, name)
        }
    }

    func testTheDeleteFolderConfirmationIsTheWarnFadeUnderWhite() {
        XCTAssertEqual(ChatListStyle.foldersConfirmFill, MsgrColor.warnFade)
        XCTAssertEqual(ChatListStyle.foldersConfirmText, MsgrColor.onWarn)
    }
}
