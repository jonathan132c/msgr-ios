import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-11.263-IOS: `GroupManager.commit` sends the best-effort own-device `screenshotPolicy` sync AFTER the group key
/// distribution, so a slow `GET /devices` (the sync's own-device lookup) never delays the key a new member needs. A
/// failed distribution still sends the sync and still throws.
final class GroupScreenshotCommitOrderTests: XCTestCase {
    private static let devices = "GET /v1/devices"

    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Alice (device 1) is the only device of her account, so the sync has no copy to send.
    private func scriptAlice(_ setup: AddMembersScenario) {
        let alice = setup.group.alice.party
        alice.server.on(setup.group.patchGroup, .json(200, #"{"revision":2}"#))
        alice.server.on(
            Self.devices, .json(200, #"{"devices":[{"deviceId":1,"name":null,"created":1,"lastSeen":2}]}"#)
        )
    }

    func testKeyDistributionDoesNotWaitOnTheOwnDeviceSync() async throws {
        let setup = try await AddMembersScenario.make(in: XCTUnwrap(directory))
        let group = setup.group
        let alice = group.alice.party
        scriptAlice(setup)
        let lookup = expectation(description: "the own-device lookup is parked")
        alice.server.hold(Self.devices) { lookup.fulfill() }

        let update = Task {
            try await group.manager.update(
                groupID: group.id,
                GroupChange(addMembers: [setup.mara.aci], blockScreenshotters: true)
            )
        }
        await fulfillment(of: [lookup], timeout: 10)
        let keyed = try alice.batches(to: setup.mara.aci).count
        alice.server.release(Self.devices)
        _ = try await update.value

        XCTAssertEqual(keyed, 1, "the group key waited on the best-effort own-device sync")
        XCTAssertEqual(try group.alice.groups.group(id: group.id)?.blockScreenshotters, true)
    }

    /// A no-regression guard: a key that cannot be delivered still throws `.distributionFailed`, after the sync.
    func testAFailedKeyDistributionStillSendsTheOwnDeviceSync() async throws {
        let setup = try await AddMembersScenario.make(in: XCTUnwrap(directory))
        let group = setup.group
        let alice = group.alice.party
        scriptAlice(setup)
        // No bundle or PUT route is stubbed for this member: the key send to them fails.
        let unreachable = try MessagingFixture.party("dave", in: XCTUnwrap(directory))

        do {
            _ = try await group.manager.update(
                groupID: group.id,
                GroupChange(addMembers: [unreachable.aci], blockScreenshotters: true)
            )
            XCTFail("the undelivered key was not reported")
        } catch {
            guard case .distributionFailed = error else { return XCTFail("\(error)") }
        }

        XCTAssertEqual(alice.server.requests(Self.devices).count, 1, "the failed distribution skipped the sync")
        XCTAssertEqual(try group.alice.groups.group(id: group.id)?.blockScreenshotters, true)
    }
}
