import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCallFeature
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-11.249-IOS: the regular-width call's own tile draws the account's profile-name initials. The presenter reads
/// the name when a call is presented and the model carries the monogram; the production presenter's read is the same
/// local profile Settings saves — pinned on the SIGNAL (what `makeCalls` is built with), not only on the handler.
@MainActor
final class CallOwnInitialsTests: XCTestCase {
    func testThePresentedCallCarriesMyInitialsFromMyProfileNameOrTheFallback() async throws {
        for (name, expected) in [("Jonas Berg", "JB"), (nil, "Y")] as [(String?, String)] {
            let presentation = makePresentation(ownProfileName: { name })
            addTeardownBlock { await presentation.stop() }

            try await presentation.startVoiceCall(conversationID: "mara-okafor")
            try await waitUntilPresented(presentation)

            XCTAssertEqual(presentation.screen?.selfInitials, expected, "name: \(name ?? "nil")")
            await presentation.stop()
        }
    }

    /// A name saved AFTER the presenter was built is the one a later call reads; without a saved name there is none.
    func testTheProductionPresenterReadsTheSavedLocalProfileName() throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        let presentation = environment.makeCalls(credential: fixture.credential)
        defer { CallPresentation.current = nil }

        XCTAssertNil(presentation.ownProfileName(), "a name without a saved profile")

        let profiles = ProfileStore(database: fixture.database)
        try profiles.ensureLocalProfileKey()
        try profiles.saveLocalProfile(name: ProfileName("Jonas Berg"), about: .empty, avatar: nil, now: 1)
        XCTAssertEqual(presentation.ownProfileName(), "Jonas Berg")
        XCTAssertEqual(CallPresenter.ownInitials(profileName: presentation.ownProfileName()), "JB")
    }

    private func makePresentation(ownProfileName: @escaping @Sendable () -> String?) -> CallPresentation {
        let coordinator = CallCoordinator(
            signaling: SilentSignaling(),
            peers: ScriptablePeers(),
            configuration: { video in
                PeerConnectionConfiguration(iceServers: [], iceTransportPolicy: .relay, video: video)
            },
            camera: GrantedCamera(),
            ringback: UnavailableCallRingback()
        )
        return CallPresentation(
            coordinator: coordinator,
            resolvePeer: { _ in "5c1d7c4e-2b7a-4f1e-9a43-3c0b6a1d8e21" },
            describePeer: { _ in CallPresentation.Peer(name: "Mara Okafor", tintIndex: 3) },
            ownProfileName: ownProfileName
        )
    }

    /// Waits, bounded at 5 s, on the presentation's own state (never a fixed sleep before asserting).
    private func waitUntilPresented(_ presentation: CallPresentation) async throws {
        let deadline = Date().addingTimeInterval(5)
        while presentation.screen == nil {
            guard Date() < deadline else {
                return XCTFail("timed out waiting for the call screen")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
