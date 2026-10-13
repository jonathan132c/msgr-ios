import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-4.9-IOS: the Username screen's model. A refused nickname never reaches the manager (AC2), a reservation shows
/// `nickname` + `.NN` in the field (AC1), confirming stores the name and updates the Privacy row, Copy is local-only
/// for 60 s, the share link is `<base>/u/<username>`, and the Nobody warning follows Who can see my number (AC5).
@MainActor
final class UsernameModelTests: XCTestCase {
    private static let base = URL(string: "https://msgr.example")

    private var visibility: NumberVisibility = .nobody
    private var changes: [Username?] = []

    private func makeModel(
        manager: any UsernameManaging = ScriptedUsernameManager(),
        store: InMemoryUsernameStore = InMemoryUsernameStore(),
        pasteboard: RecordingPasteboard = RecordingPasteboard(),
        initial: Username? = nil
    ) throws -> UsernameModel {
        try UsernameModel(
            manager: manager,
            store: store,
            pasteboard: pasteboard,
            linkBase: XCTUnwrap(Self.base),
            initial: initial,
            numberVisibility: { [unowned self] in visibility },
            onUsernameChanged: { [unowned self] in changes.append($0) }
        )
    }

    private func username(_ raw: String) throws -> Username {
        try XCTUnwrap(Username(raw))
    }

    // MARK: - AC2

    func testTooShortAndLeadingDigitNicknamesAreRefusedBeforeAnyRequest() async throws {
        for refused in ["ab", "9abc"] {
            let manager = ScriptedUsernameManager()
            let model = try makeModel(manager: manager)
            model.nicknameEntry = refused

            await model.submitNickname()

            XCTAssertEqual(model.failure, .invalidNickname, refused)
            XCTAssertEqual(
                model.failure?.message,
                "Use 3 to 32 letters, numbers or _, not starting with a number.",
                refused
            )
            XCTAssertEqual(manager.totalCalls, 0, "\(refused) reached the manager")
            XCTAssertNil(model.pending)
        }
    }

    func testEditingTheFieldClearsTheError() async throws {
        let model = try makeModel()
        model.nicknameEntry = "ab"
        await model.submitNickname()
        XCTAssertNotNil(model.failure)

        model.nicknameEntry = "abc"

        XCTAssertNil(model.failure)
    }

    // MARK: - AC1

    func testReservingRowanShowsRowanWithTheSuffixOverTheRealManager() async throws {
        let (client, host) = StubURLProtocol.makeClient(
            responding: StubResponse(status: 200, body: Data(#"{"username":"rowan.42","reservationToken":"t"}"#.utf8)),
            credential: DeviceCredential(aci: "A", deviceId: 1, password: "p")
        )
        let model = try makeModel(manager: UsernameManager(client: client))
        model.nicknameEntry = "Rowan"

        await model.submitNickname()

        XCTAssertEqual(model.nicknameEntry, "rowan")
        XCTAssertEqual(model.suffix, ".42")
        XCTAssertEqual(model.pending?.reservationToken, "t")
        XCTAssertNil(model.failure)
        let request = try XCTUnwrap(StubURLProtocol.requests(host: host).first)
        XCTAssertEqual(request.httpBody.flatMap { String(data: $0, encoding: .utf8) }, #"{"nickname":"rowan"}"#)
    }

    func testEditingTheNicknameDropsThePendingReservation() async throws {
        let rowan = try username("rowan.42")
        let manager = ScriptedUsernameManager(reserve: [.success(UsernameReservation(
            username: rowan,
            reservationToken: "t"
        ))])
        let model = try makeModel(manager: manager)
        model.nicknameEntry = "rowan"
        await model.submitNickname()
        XCTAssertNotNil(model.pending)

        model.nicknameEntry = "rowanx"

        XCTAssertNil(model.pending)
        XCTAssertEqual(model.suffix, "")
    }

    // MARK: - Confirm

    func testConfirmingStoresTheUsernameAndUpdatesThePrivacyRow() async throws {
        let rowan = try username("rowan.42")
        let manager = ScriptedUsernameManager(
            reserve: [.success(UsernameReservation(username: rowan, reservationToken: "t"))],
            confirm: [.success(rowan)]
        )
        let store = InMemoryUsernameStore()
        let model = try makeModel(manager: manager, store: store)
        model.nicknameEntry = "rowan"
        await model.submitNickname()

        await model.confirmPending()

        XCTAssertEqual(model.confirmed, rowan)
        XCTAssertNil(model.pending)
        XCTAssertEqual(model.suffix, ".42")
        XCTAssertEqual(store.saved, [rowan])
        XCTAssertEqual(changes, [rowan])
        XCTAssertNil(model.failure)
    }

    /// AC3 at the model: the manager's one automatic re-reserve hands back a different number, which is what is kept.
    func testTheUsernameTheRetryEndedOnIsTheOneKept() async throws {
        let rowan42 = try username("rowan.42")
        let rowan43 = try username("rowan.43")
        let manager = ScriptedUsernameManager(
            reserve: [.success(UsernameReservation(username: rowan42, reservationToken: "t1"))],
            confirm: [.success(rowan43)]
        )
        let store = InMemoryUsernameStore()
        let model = try makeModel(manager: manager, store: store)
        model.nicknameEntry = "rowan"
        await model.submitNickname()

        await model.confirmPending()

        XCTAssertEqual(model.confirmed, rowan43)
        XCTAssertEqual(model.suffix, ".43")
        XCTAssertEqual(store.current, rowan43)
    }

    func testServerRefusalsShowTheTicketsMessages() async throws {
        let cases: [(UsernameFailure, String)] = [
            (.nameNotAllowed, "That name can't be used"),
            (.noFreeDiscriminator, "No free number for that name, try another"),
            (.request(.unauthorized), "Could not reach the server. Try again."),
        ]
        for (failure, message) in cases {
            let model = try makeModel(manager: ScriptedUsernameManager(reserve: [.failure(failure)]))
            model.nicknameEntry = "rowan"

            await model.submitNickname()

            XCTAssertEqual(model.failure?.message, message)
            XCTAssertNil(model.pending)
        }
    }

    func testAnExpiredConfirmDropsTheReservation() async throws {
        let rowan = try username("rowan.42")
        let manager = ScriptedUsernameManager(
            reserve: [.success(UsernameReservation(username: rowan, reservationToken: "t"))],
            confirm: [.failure(.reservationExpired)]
        )
        let store = InMemoryUsernameStore()
        let model = try makeModel(manager: manager, store: store)
        model.nicknameEntry = "rowan"
        await model.submitNickname()

        await model.confirmPending()

        XCTAssertEqual(model.failure, .expired)
        XCTAssertNil(model.pending)
        XCTAssertNil(model.confirmed)
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertTrue(changes.isEmpty)
    }

    // MARK: - Delete

    func testDeletingClearsTheStoreAndThePrivacyRow() async throws {
        let rowan = try username("rowan.42")
        let manager = ScriptedUsernameManager()
        let store = InMemoryUsernameStore(rowan)
        let model = try makeModel(manager: manager, store: store, initial: rowan)

        await model.deleteUsername()

        XCTAssertEqual(manager.deleteCalls, 1)
        XCTAssertNil(model.confirmed)
        XCTAssertEqual(model.nicknameEntry, "")
        XCTAssertNil(model.shareLink)
        XCTAssertEqual(store.saved, [nil])
        XCTAssertEqual(changes, [nil])
    }

    func testAFailedDeleteKeepsTheUsername() async throws {
        let rowan = try username("rowan.42")
        let store = InMemoryUsernameStore(rowan)
        let model = try makeModel(
            manager: ScriptedUsernameManager(delete: .failure(.request(.unauthorized))),
            store: store,
            initial: rowan
        )

        await model.deleteUsername()

        XCTAssertEqual(model.confirmed, rowan)
        XCTAssertEqual(model.failure, .couldNotDelete)
        XCTAssertTrue(store.saved.isEmpty)
        XCTAssertTrue(changes.isEmpty)
    }

    // MARK: - Link, Copy, warning (AC5)

    func testTheShareLinkIsTheBaseURLSlashUSlashTheUsername() throws {
        let model = try makeModel(initial: username("rowan.42"))

        XCTAssertEqual(model.shareLink?.absoluteString, "https://msgr.example/u/rowan.42")
        XCTAssertNil(try makeModel().shareLink, "no username, no link")
    }

    func testCopyPutsTheLinkOnThePasteboardForSixtySecondsLocalOnly() throws {
        let pasteboard = RecordingPasteboard()
        let model = try makeModel(pasteboard: pasteboard, initial: username("rowan.42"))

        model.copyLink()

        XCTAssertEqual(pasteboard.copies, [
            RecordingPasteboard.Copy(link: "https://msgr.example/u/rowan.42", expiresAfter: 60, localOnly: true),
        ])
    }

    func testTheNobodyWarningShowsOnlyWhileTheNumberIsHidden() throws {
        let model = try makeModel(initial: username("rowan.42"))

        visibility = .nobody
        XCTAssertTrue(model.showsNobodyWarning)
        visibility = .myContacts
        XCTAssertFalse(model.showsNobodyWarning)
        visibility = .everyone
        XCTAssertFalse(model.showsNobodyWarning)
    }

    func testFailureMessagesNeverCarryTheName() async throws {
        let model = try makeModel(manager: ScriptedUsernameManager(reserve: [.failure(.nameNotAllowed)]))
        model.nicknameEntry = "zebrastripe"

        await model.submitNickname()

        XCTAssertFalse(model.failure?.message.contains("zebrastripe") ?? true)
    }
}
