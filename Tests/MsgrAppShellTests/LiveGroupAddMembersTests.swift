@testable import MsgrAppShell
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrProtocol
import XCTest

/// MSGR-6.5-IOS AC7: the shell maps GroupManager's failures to the screen's payload-free `GroupActionError` so a 403
/// reads "Only admins can add members now", never the generic failure (red before `.notAllowed` existed: a 403
/// collapsed into `.failed`); Contacts access maps to the tab's state; handles hide the aci both ways.
final class LiveGroupAddMembersTests: XCTestCase {
    func testA403IsNotTheGenericFailure() {
        XCTAssertNotEqual(LiveConversationMessaging.actionError(GroupFailure.forbidden), .failed)
        XCTAssertEqual(LiveConversationMessaging.actionError(GroupFailure.forbidden), .notAllowed)
    }

    func testOtherFailuresKeepTheirMeaning() {
        XCTAssertEqual(LiveConversationMessaging.actionError(GroupFailure.revisionConflict), .conflict)
        XCTAssertEqual(LiveConversationMessaging.actionError(GroupFailure.network), .failed)
        XCTAssertEqual(LiveConversationMessaging.actionError(GroupFailure.storage), .failed)
        XCTAssertEqual(LiveConversationMessaging.actionError(URLError(.notConnectedToInternet)), .failed)
    }

    func testContactsAccessMapsToTheTabsState() {
        let mara = AddMemberCandidate(id: "h", name: "Mara Okafor")
        XCTAssertEqual(LiveConversationMessaging.contacts(for: .notDetermined, matched: []), .notDetermined)
        XCTAssertEqual(LiveConversationMessaging.contacts(for: .denied, matched: [mara]), .denied)
        XCTAssertEqual(LiveConversationMessaging.contacts(for: .restricted, matched: []), .denied)
        XCTAssertEqual(LiveConversationMessaging.contacts(for: .limited, matched: []), .limitedNoMatches)
        XCTAssertEqual(LiveConversationMessaging.contacts(for: .limited, matched: [mara]), .matched([mara]))
        XCTAssertEqual(LiveConversationMessaging.contacts(for: .authorized, matched: []), .matched([]))
    }

    func testAHandleIsStablePerAciAndNeverTheAci() {
        var handles = AddMemberHandles()
        let aci = "1C9D2E3F-4A5B-4C6D-8E7F-0A1B2C3D4E5F"
        let first = handles.handle(for: aci)
        XCTAssertEqual(handles.handle(for: aci.lowercased()), first, "the same person got two handles")
        XCTAssertNotEqual(first.lowercased(), aci.lowercased())
        XCTAssertEqual(handles.aci(for: first), aci.lowercased())
        XCTAssertNil(handles.aci(for: "made-up"))
        XCTAssertNotEqual(handles.handle(for: UUID().uuidString), first)
    }
}
