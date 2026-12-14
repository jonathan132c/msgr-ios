import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-33.16-IOS AC5: the shell builds the SAME reporter the protocol tests drive. `makeScreenshotLockReporter` over
/// the shared database and a credential reports a locked chat to its peer through the production sender; without a
/// credential there is none (and a UI-test launch builds none — it never reaches a network). ShellView activates it
/// with the other foreground services and stops it in the background — pinned on the source, because the shell's body
/// cannot be hosted here and a reporter nobody activates would silently do nothing.
@MainActor
final class ScreenshotLockWiringTests: XCTestCase {
    private var authorKeys: ShellFixture?
    private static let mara = StoriesFixture.mara

    override func tearDown() async throws {
        authorKeys?.remove()
    }

    private func shell() throws -> StoryViewerShell {
        try StoryViewerShell { database in
            _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.mara)
        }
    }

    /// Serves real prekeys as Mara's bundle on `shell`'s relay.
    private func serveMaraKeys(on shell: StoryViewerShell) async throws {
        let keys = try ShellFixture()
        authorKeys = keys
        keys.server.on("PUT /v1/keys", RouteResponse(status: 204, body: Data()))
        let store = MsgrSignalProtocolStore(database: keys.database, keychain: keys.keychain)
        try await PreKeyManager(store: store, client: keys.server.client).generateInitialBatch()
        let upload = try MsgrWire.makeDecoder().decode(
            PreKeyUpload.self, from: XCTUnwrap(keys.server.requests("PUT /v1/keys").last?.httpBody)
        )
        let bundle = PreKeyBundle(identityKey: upload.identityKey, devices: [
            PreKeyBundle.Device(
                deviceId: 1,
                registrationId: 4711,
                signedPreKey: upload.signedPreKey,
                preKey: upload.oneTimePreKeys.first,
                pqPreKey: upload.pqOneTimePreKeys.first ?? upload.pqLastResortPreKey
            ),
        ])
        let body = try MsgrWire.makeEncoder().encode(bundle)
        shell.fixture.server.on("GET /v1/keys/\(Self.mara)/*", RouteResponse(status: 200, body: body))
    }

    func testThereIsNoReporterWithoutACredential() throws {
        let shell = try shell()
        defer { shell.remove() }

        XCTAssertNil(shell.environment.makeScreenshotLockReporter(credential: nil))
        XCTAssertNotNil(
            shell.environment.makeScreenshotLockReporter(
                credential: shell.fixture.credential, client: shell.fixture.server.client
            )
        )
    }

    func testTheShellsReporterTellsALockedPeerOnceThroughTheProductionSender() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        let route = "PUT /v1/messages/\(Self.mara)"
        shell.fixture.server.on(route, RouteResponse(status: 200, body: Data("{}".utf8)))
        let messages = MessageStore(database: shell.fixture.database)
        try messages.applyScreenshotPolicy(
            peerAci: Self.mara, on: true, timestamp: 1, guid: "mara-policy", receivedAt: 1
        )
        let preferences = PreferencesStore(database: shell.fixture.database)
        var current = try preferences.read()
        current.blockScreenshots = false
        try preferences.write(current)
        let reporter = try XCTUnwrap(shell.environment.makeScreenshotLockReporter(
            credential: shell.fixture.credential, client: shell.fixture.server.client
        ))

        await reporter.pass()
        await reporter.pass()

        let puts = shell.fixture.server.requests(route)
        XCTAssertEqual(puts.count, 1, "exactly one report, to the one locked peer")
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: XCTUnwrap(puts.first?.httpBody))
        XCTAssertEqual(batch.messages.map(\.destinationDeviceId), [1])
        XCTAssertEqual(try messages.pendingScreenshotLockReports(), [])
    }

    func testTheShellActivatesTheReporterWithItsForegroundServicesAndStopsItInTheBackground() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/MsgrAppShell/ShellView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)

        XCTAssertTrue(
            text.contains("{ activateScreenshotLockReporter() }"),
            "activateServices does not start the lock reporter"
        )
        XCTAssertTrue(text.contains("await reporter.activate()"))
        XCTAssertTrue(text.contains("await reporter.deactivate()"), "the background does not stop the lock reporter")
        XCTAssertEqual(
            text.components(separatedBy: "makeScreenshotLockReporter(credential: credential)").count - 1, 2,
            "both construction paths (init and buildRegistration) build the reporter"
        )
    }
}
