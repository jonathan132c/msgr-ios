import Foundation
import MsgrChatsFeature
import MsgrStorage
import XCTest

/// MSGR-6.3-IOS: New group goes through the `GroupCreating` seam only (this module never links MsgrProtocol), with the
/// trimmed name and the Admin approval choice; a blank name or a failed creation opens nothing.
@MainActor
final class ChatListGroupCreationTests: XCTestCase {
    private func model(_ creator: RecordingCreator?) -> ChatListModel {
        ChatListModel(
            makeStore: { () throws(MsgrStorageError) -> ConversationStore in throw .couldNotOpenDatabase },
            groupCreator: creator
        )
    }

    func testNewGroupCreatesThroughTheSeamWithTheTrimmedName() async {
        let creator = RecordingCreator()
        let model = model(creator)
        XCTAssertTrue(model.canCreateGroups)

        let created = await model.createGroup(name: "  Tenants Union ", inviteApproval: true)

        XCTAssertEqual(created, "group-conversation")
        XCTAssertEqual(creator.calls, ["Tenants Union true"])
    }

    func testABlankNameOrAFailureOpensNothing() async {
        let creator = RecordingCreator(fails: true)
        let model = model(creator)
        let blank = await model.createGroup(name: "   ", inviteApproval: false)
        XCTAssertNil(blank)
        XCTAssertEqual(creator.calls, [], "a blank name reached the seam")
        let failed = await model.createGroup(name: "Tenants Union", inviteApproval: false)
        XCTAssertNil(failed)
        XCTAssertFalse(self.model(nil).canCreateGroups)
    }
}

/// A `GroupCreating` that records each call and returns a fixed id (or throws).
private final class RecordingCreator: GroupCreating, @unchecked Sendable {
    struct Failed: Error {}

    private let lock = NSLock()
    private var recorded: [String] = []
    let fails: Bool

    init(fails: Bool = false) {
        self.fails = fails
    }

    var calls: [String] {
        lock.withLock { recorded }
    }

    func createGroup(name: String, inviteApproval: Bool) async throws -> String {
        lock.withLock { recorded.append("\(name) \(inviteApproval)") }
        if fails {
            throw Failed()
        }
        return "group-conversation"
    }
}
