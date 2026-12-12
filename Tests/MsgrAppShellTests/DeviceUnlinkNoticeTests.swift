import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrRegistration
import MsgrStorage
import XCTest

/// MSGR-32.8-IOS AC1: when an unlink notice arrives on a linked iPad with a seeded store, the database file, the
/// Keychain items and the attachment directory are gone and the link screen is shown. The notice is the server's 4403
/// close on the live-delivery socket, carried through the real `MessageSocket`, `DeliveryCoordinator` and
/// `DeliveryModel` to the ONE `DeviceUnlink`.
@MainActor
final class DeviceUnlinkNoticeTests: XCTestCase {
    /// A connector whose every connection ends at once with `code` (the server's close).
    private final class ClosingConnector: WebSocketConnecting, @unchecked Sendable {
        private let code: Int
        init(code: Int) {
            self.code = code
        }

        func connect(_: URLRequest) async throws -> any WebSocketConnection {
            ClosingConnection(code: code)
        }
    }

    private struct ClosingConnection: WebSocketConnection {
        let code: Int
        func receive() async -> WebSocketFrame {
            .closed(code: code)
        }

        func send(text _: String) async throws {}
        func sendPing() async throws {}
        func cancel(code _: Int) {}
    }

    /// A production `DeliveryModel` whose socket the server closes with `code`.
    private func delivery(
        closingWith code: Int,
        over shell: ShellFixture
    ) throws -> DeliveryModel {
        let page = try MsgrWire.makeEncoder().encode(IncomingEnvelopeList(messages: [], more: false))
        shell.server.on("GET /v1/messages", RouteResponse(status: 200, body: page))
        let client = shell.server.client
        let request = try client.webSocketRequest()
        let store = MsgrSignalProtocolStore(database: shell.database, keychain: shell.keychain)
        let messages = MessageStore(database: shell.database)
        let credential = shell.credential
        return DeliveryModel(
            client: client,
            makeParts: { hooks in
                let processor = EnvelopeProcessor(
                    store: store, messages: messages,
                    sender: MessageSender(store: store, messages: messages, client: client),
                    localAci: credential.aci, localDeviceId: credential.deviceId
                )
                let coordinator = DeliveryCoordinator(
                    processor: processor, messages: messages, client: client,
                    makeSocket: { onEvent in
                        MessageSocket(
                            request: request, connector: ClosingConnector(code: code), sleep: { _ in },
                            jitter: ReconnectBackoff.noJitter, pingInterval: nil, onEvent: onEvent
                        )
                    },
                    onNewText: hooks.onNewText, onReplaced: hooks.onReplaced, onUnlinked: hooks.onUnlinked
                )
                return DeliveryModel.Parts(coordinator: coordinator, messages: messages)
            },
            notifier: nil
        )
    }

    func testTheUnlinkNoticeErasesTheDeviceAndThenShowsTheLinkScreen() async throws {
        let rig = try UnlinkRig()
        let shell = try ShellFixture()
        defer { shell.remove() }
        let model = try delivery(closingWith: MessageSocket.unlinkedCloseCode, over: shell)
        model.unlink = rig.unlink
        let log = rig.log
        rig.unlink.stopServices = { [weak model] in
            log.add("stop")
            await model?.signOut(clearingPushToken: false)
        }
        let presented = expectation(description: "the link screen was asked for")
        rig.onPresent = { presented.fulfill() }
        XCTAssertEqual(rig.fixture.survivors().isEmpty, false, "the seeded store is there before the notice")

        model.foreground()
        await fulfillment(of: [presented], timeout: 20)

        // AC1: the database file, the Keychain items under the access groups and the attachment directory are gone.
        XCTAssertEqual(rig.fixture.survivors(), [])
        for url in MsgrDatabase.fileURLs(at: rig.fixture.databaseURL) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), url.lastPathComponent)
        }
        let attachments = SharedContainer.attachmentsURL(in: rig.fixture.root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachments.path))
        XCTAssertEqual(rig.log.events, ["stop", "wipe", "present"])
        XCTAssertEqual(rig.survivorsWhenPresented, [], "the link screen came after the last deletion")
        XCTAssertEqual(rig.presented, 1)
        XCTAssertEqual(model.state, .unlinked)
        XCTAssertEqual(rig.server.requests.count, 0, "a notice is a certainty: no probe, no request")
        XCTAssertTrue(rig.unlink.isFinished)
    }

    /// The link screen it shows: the launch state over the erased Keychain is `needsRegistration`, which an iPad routes
    /// to the link screen and never to registration.
    func testTheErasedDeviceLaunchesToTheLinkScreen() async throws {
        let rig = try UnlinkRig()

        await rig.unlink.noticeArrived()

        XCTAssertEqual(CredentialStore(keychain: rig.fixture.keychain).launchState(), .needsRegistration)
        XCTAssertEqual(UnregisteredEntry.destination(for: .pad), .deviceLink)
    }

    // MARK: - R1: 4409 and the ordinary ends never erase

    func testSignedInElsewhere4409NeverErases() async throws {
        let rig = try UnlinkRig()
        let shell = try ShellFixture()
        defer { shell.remove() }
        let model = try delivery(closingWith: MessageSocket.replacedCloseCode, over: shell)
        model.unlink = rig.unlink

        model.foreground()
        let shown = expectation(description: "the signed-in-elsewhere state")
        let watcher = Task {
            while model.state != .signedInElsewhere {
                await Task.yield()
            }
            shown.fulfill()
        }
        await fulfillment(of: [shown], timeout: 20)
        watcher.cancel()

        XCTAssertEqual(model.state, .signedInElsewhere)
        XCTAssertEqual(rig.log.events, [], "a banner, never an erase")
        XCTAssertFalse(rig.fixture.survivors().isEmpty)
    }

    func testNoticesOnAPhoneOrThePrimaryDeviceIdAreIgnored() async throws {
        for (mode, deviceId) in [(AccountMode.phone, 1), (.phone, 2), (.pad, 1)] {
            let rig = try UnlinkRig(mode: mode, deviceId: deviceId)
            let before = rig.fixture.survivors()

            let outcome = await rig.unlink.noticeArrived()

            XCTAssertEqual(outcome, .ignored, "\(mode) \(deviceId)")
            XCTAssertEqual(rig.fixture.survivors(), before)
            XCTAssertEqual(rig.log.events, [])
        }
    }
}
