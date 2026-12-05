import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCameraFeature
import MsgrChatsFeature
import MsgrConversationFeature
import MsgrCore
import XCTest

/// MSGR-31.12-IOS: the camera's classifier reads codes with the existing parsers only, in the ticket's order, and a
/// non-msgr code (AC3) shows its text with Copy while nothing is opened and no request is made.
@MainActor
final class CameraQRClassifierTests: XCTestCase {
    private static let linkCode = LinkingQRPayload.text(
        address: "abc", publicKey: Data([LinkingQRPayload.publicKeyType] + Array(repeating: 0x7B, count: 32))
    )
    private static let groupLink = "https://msgr.example/g/0123456789abcdef0123456789abcdef"
    private static let usernameLink = "https://msgr.example/u/mara.42"
    private static let scannable = Data([0x08, 0x02, 0x12, 0x22, 0x0A, 0x20] + Array(repeating: 0x12, count: 32))
    private static let url = "https://example.com/x"

    override func setUp() {
        FailingURLProtocol.reset()
        URLProtocol.registerClass(FailingURLProtocol.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(FailingURLProtocol.self)
        #if DEBUG
            MessageLinkOpening.uiTestRecorder = nil
        #endif
    }

    // MARK: Order

    /// Each msgr code gets its chip — "Link this desktop", "Verify safety number", "Join <group>", "Add <name>".
    func testEachMsgrCodeGetsItsChip() async {
        let classifier = CameraQRClassifier(base: CameraQRDoubles.base, naming: RecordingNaming())

        let link = await classifier.chip(for: Self.linkCode)
        let safety = await classifier.chip(for: SafetyNumberQRPayload.encode(Self.scannable))
        let group = await classifier.chip(for: Self.groupLink)
        let username = await classifier.chip(for: Self.usernameLink)

        XCTAssertEqual(link, CameraQRChip(kind: .deviceLink, label: "Link this desktop", code: Self.linkCode))
        XCTAssertEqual(safety.kind, .safetyNumber)
        XCTAssertEqual(safety.label, "Verify safety number")
        XCTAssertEqual(group, CameraQRChip(kind: .groupInvite, label: "Join Tenants Union", code: Self.groupLink))
        XCTAssertEqual(username, CameraQRChip(kind: .username, label: "Add Mara Okafor", code: Self.usernameLink))
    }

    /// Without a local name, a username chip reads the username and a group chip "Join group" — no lookup is made.
    func testUnnamedCodesFallBackWithoutALookup() async {
        let classifier = CameraQRClassifier(base: CameraQRDoubles.base, naming: NoCameraQRNaming())

        let username = await classifier.chip(for: Self.usernameLink)
        let group = await classifier.chip(for: Self.groupLink)

        XCTAssertEqual(username.label, "Add mara.42")
        XCTAssertEqual(group.label, "Join group")
        XCTAssertTrue(FailingURLProtocol.requests.isEmpty)
    }

    /// Lookalikes are plain text: base64 that is not a fingerprint, links on another host, other paths.
    func testLookalikesArePlainText() async {
        let classifier = CameraQRClassifier(base: CameraQRDoubles.base, naming: RecordingNaming())
        let lookalikes = [
            "abcd",
            "https://evil.example/g/0123456789abcdef0123456789abcdef",
            "https://evil.example/u/mara.42",
            "http://msgr.example/u/mara.42",
            "https://msgr.example/x/mara.42",
            "msgr://link?address=abc",
            "",
        ]
        for text in lookalikes {
            let chip = await classifier.chip(for: text)
            XCTAssertEqual(chip, .text(text), text)
        }
    }

    /// A safety number chip runs the comparison on the code's own bytes and shows its result; a username that no one
    /// has says so once Add is tapped (MSGR-11.218-IOS: the chip's tap only asks).
    func testSafetyNumberAndUsernameTapsShowTheirResults() async {
        let safety = StubSafetyScanning(.match(name: "Mara Okafor"))
        let actions = CameraQRDoubles.actions(openContact: { _ in .notFound }, safetyNumbers: safety)

        let safetyChip = await actions.classifier.chip(for: SafetyNumberQRPayload.encode(Self.scannable))
        let compared = await actions.destination(for: safetyChip)
        let usernameChip = await actions.classifier.chip(for: Self.usernameLink)
        guard case let .confirmContact(username, _)? = await actions.destination(for: usernameChip) else {
            return XCTFail("a username chip did not ask first")
        }
        let looked = await actions.confirmContact(username)

        XCTAssertEqual(safety.scanned, [Self.scannable])
        guard case let .result(result)? = compared else { return XCTFail("no safety number result") }
        XCTAssertEqual(result, .safetyNumber(.match(name: "Mara Okafor")))
        XCTAssertEqual(result.title, "Safety numbers match")
        guard case let .result(notFound)? = looked else { return XCTFail("no username result") }
        XCTAssertEqual(notFound, .usernameNotFound)
    }

    /// A comparison that could not run (unreadable store, past the scan limit) never reads as a mismatch.
    func testAComparisonThatCouldNotRunIsNotAMismatch() async {
        let actions = CameraQRDoubles.actions(safetyNumbers: StubSafetyScanning(.unavailable))

        let chip = await actions.classifier.chip(for: SafetyNumberQRPayload.encode(Self.scannable))
        let destination = await actions.destination(for: chip)

        guard case let .result(result)? = destination else { return XCTFail("no safety number result") }
        XCTAssertEqual(result.identifier, "camera-qr-safety-unavailable")
        XCTAssertEqual(result.title, "Couldn't check the safety number")
        XCTAssertNotEqual(result, .safetyNumber(.noMatch))
    }

    // MARK: AC3

    /// A non-msgr https QR code: the chip shows the text with Copy only, its classification asks nothing of anyone,
    /// and no request is made through the failing URL protocol.
    func testANonMsgrURLShowsItsTextWithCopyAndMakesNoRequest() async {
        let naming = RecordingNaming()
        let classifier = CameraQRClassifier(base: CameraQRDoubles.base, naming: naming)

        let chip = await classifier.chip(for: Self.url)

        XCTAssertEqual(chip.kind, .text)
        XCTAssertEqual(chip.label, Self.url, "the chip does not show the code's text")
        XCTAssertFalse(chip.opens, "a non-msgr code's chip is a button that opens it")
        XCTAssertEqual(naming.calls, [], "a non-msgr code was looked up")
        XCTAssertEqual(FailingURLProtocol.requests, [], "a non-msgr code made a network request")
    }

    /// AC3: tapping through the whole action path — destination, then Copy — opens no URL (the app's one link-opening
    /// hand-off, spied) and makes no request; Copy puts exactly the text on the pasteboard, local-only, expiring.
    func testANonMsgrURLOpensNothingAndCopyOnlyCopies() async {
        let opened = OpenedURLs()
        #if DEBUG
            MessageLinkOpening.uiTestRecorder = { opened.urls.append($0) }
        #endif
        let failing = FailingURLProtocol.client()
        let pasteboard = RecordingPasteboard()
        let joining = StubJoining(.joined)
        let safety = StubSafetyScanning(.noMatch)
        let actions = CameraQRDoubles.actions(
            openContact: { username in
                await ChatListLookup(resolver: LiveUsernameResolver(manager: UsernameManager(client: failing)))
                    .open(username)
            },
            groupInvites: joining,
            safetyNumbers: safety,
            pasteboard: pasteboard
        )
        let chip = await actions.classifier.chip(for: Self.url)

        let destination = await actions.destination(for: chip)
        actions.copy(chip.code)

        XCTAssertNil(destination, "a non-msgr code led somewhere")
        XCTAssertEqual(opened.urls, [], "a URL was opened")
        XCTAssertEqual(FailingURLProtocol.requests, [], "a network request was made")
        XCTAssertEqual(joining.joins, [])
        XCTAssertEqual(safety.scanned, [])
        XCTAssertEqual(
            pasteboard.copies,
            [RecordingPasteboard.Copy(text: Self.url, expiresAfter: 60, localOnly: true)]
        )
    }

    /// The failing protocol is live: a request through it IS recorded and failed, so the empty assertions above pin
    /// something.
    func testTheFailingProtocolSeesARequest() async throws {
        let username = try XCTUnwrap(Username("mara.42"))

        let resolution = await LiveUsernameResolver(manager: UsernameManager(client: FailingURLProtocol.client()))
            .aci(for: username)

        XCTAssertEqual(resolution, .failed)
        XCTAssertFalse(FailingURLProtocol.requests.isEmpty, "the failing protocol saw no request")
    }
}

/// The URLs the app's link hand-off was asked to open.
@MainActor
private final class OpenedURLs {
    var urls: [URL] = []
}

/// New message's username lookup without the chat list's store: `.found` is reported as opened (the test never
/// reaches it — a `.text` code is never looked up).
private struct ChatListLookup {
    let resolver: LiveUsernameResolver

    func open(_ username: Username) async -> UsernameLookupOutcome {
        switch await resolver.aci(for: username) {
        case let .found(aci): .opened(conversationID: aci)
        case .notFound: .notFound
        case .failed: .failed
        }
    }
}
