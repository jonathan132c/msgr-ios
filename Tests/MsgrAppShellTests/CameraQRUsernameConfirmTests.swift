import Foundation
@testable import MsgrAppShell
import MsgrCameraFeature
import MsgrChatsFeature
import MsgrCore
import XCTest

/// MSGR-11.218-IOS (a MSGR-31.12-IOS review nit): a username chip's tap looks up nothing and creates nothing — it only
/// asks "Add …?". The lookup that may create the direct conversation (`openContact`) runs once, on Add.
@MainActor
final class CameraQRUsernameConfirmTests: XCTestCase {
    private static let usernameLink = "https://msgr.example/u/mara.42"

    /// The tap: no lookup, no conversation — only "Add <label>?" for that username.
    func testAUsernameChipTapLooksUpAndCreatesNothing() async {
        let lookups = RecordingLookups(.notFound)
        let actions = CameraQRDoubles.actions(openContact: lookups.open)
        let chip = await actions.classifier.chip(for: Self.usernameLink)

        let destination = await actions.destination(for: chip)

        XCTAssertEqual(lookups.usernames, [], "a username chip's tap looked the username up before Add")
        guard case let .confirmContact(username, label)? = destination else {
            return XCTFail("a username chip did not ask before adding")
        }
        XCTAssertEqual(username.value, "mara.42")
        XCTAssertEqual(label, chip.label)
    }

    /// Add: exactly one lookup, and "no one has that username" / "couldn't look it up" stay distinct results.
    func testAddLooksTheUsernameUpOnceAndKeepsTheResults() async throws {
        let username = try XCTUnwrap(Username("mara.42"))
        let notFound = RecordingLookups(.notFound)
        let failed = RecordingLookups(.failed)

        let missing = await CameraQRDoubles.actions(openContact: notFound.open).confirmContact(username)
        let broken = await CameraQRDoubles.actions(openContact: failed.open).confirmContact(username)

        XCTAssertEqual(notFound.usernames, ["mara.42"])
        guard case let .result(missingResult)? = missing, case let .result(brokenResult)? = broken else {
            return XCTFail("Add showed no result")
        }
        XCTAssertEqual(missingResult, .usernameNotFound)
        XCTAssertEqual(brokenResult, .usernameFailed)
    }

    // MARK: In flight (nit 3)

    /// From the tap until the answer the opener is `isOpening`; a second tap meanwhile starts no second lookup; the
    /// answer becomes the destination and ends `isOpening`.
    func testATapIsOpeningUntilAnsweredAndASecondTapStartsNothing() async {
        let safety = GatedSafetyScanning()
        let actions = CameraQRDoubles.actions(safetyNumbers: safety)
        let chip = await actions.classifier.chip(for: Self.safetyCode)
        let opener = CameraQROpener()

        opener.open(chip, with: actions)
        XCTAssertTrue(opener.isOpening, "a tap did not show it is being answered")
        await safety.untilAsked()
        opener.open(chip, with: actions)
        safety.answer(.noMatch)
        await opener.task?.value

        XCTAssertEqual(safety.asks, 1, "a second tap while opening started a second comparison")
        XCTAssertFalse(opener.isOpening, "the answer did not end the opening state")
        XCTAssertEqual(opener.destination?.id, "result-camera-qr-safety-mismatch")
    }

    /// Add on "Add …?" is opening too, then the lookup's answer replaces the confirmation; a `.text` chip opens
    /// nothing.
    func testAddIsOpeningUntilTheLookupAnswersAndATextChipOpensNothing() async throws {
        let lookups = RecordingLookups(.notFound)
        let actions = CameraQRDoubles.actions(openContact: lookups.open)
        let opener = CameraQROpener()
        opener.open(.text("https://example.com/x"), with: actions)
        await opener.task?.value
        XCTAssertNil(opener.destination)
        XCTAssertFalse(opener.isOpening)

        let chip = await actions.classifier.chip(for: Self.usernameLink)
        opener.open(chip, with: actions)
        await opener.task?.value
        XCTAssertEqual(opener.destination?.id, "confirm-mara.42")
        XCTAssertEqual(lookups.usernames, [])
        let username = try XCTUnwrap(Username("mara.42"))
        opener.confirmContact(username, with: actions)
        XCTAssertTrue(opener.isOpening, "Add did not show it is being answered")
        await opener.task?.value

        XCTAssertEqual(lookups.usernames, ["mara.42"])
        XCTAssertEqual(opener.destination?.id, "result-camera-qr-username-not-found")
        XCTAssertFalse(opener.isOpening)
    }

    /// Add, then Close before the lookup answers: the late answer shows nothing over the camera.
    func testAnAnswerArrivingAfterTheSheetWasClosedShowsNothing() async throws {
        let lookup = GatedLookup()
        let actions = CameraQRDoubles.actions(openContact: lookup.open)
        let opener = CameraQROpener()
        let chip = await actions.classifier.chip(for: Self.usernameLink)
        opener.open(chip, with: actions)
        await opener.task?.value
        XCTAssertEqual(opener.destination?.id, "confirm-mara.42")

        try opener.confirmContact(XCTUnwrap(Username("mara.42")), with: actions)
        await lookup.untilAsked()
        opener.destination = nil
        lookup.answer(.notFound)
        await opener.task?.value

        XCTAssertNil(opener.destination, "a closed sheet came back with the late answer")
        XCTAssertFalse(opener.isOpening)
    }

    private static let safetyCode = SafetyNumberQRPayload.encode(
        Data([0x08, 0x02, 0x12, 0x22, 0x0A, 0x20] + Array(repeating: 0x12, count: 32))
    )
}

/// A safety number comparison that answers only when told, counting the asks.
final class GatedSafetyScanning: SafetyNumberScanning, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var pending: CheckedContinuation<CameraSafetyNumberResult, Never>?
    private var askedWaiters: [CheckedContinuation<Void, Never>] = []

    var asks: Int {
        lock.withLock { count }
    }

    func match(scanned _: Data) async -> CameraSafetyNumberResult {
        await withCheckedContinuation { continuation in
            let waiters = lock.withLock {
                count += 1
                pending = continuation
                defer { askedWaiters = [] }
                return askedWaiters
            }
            waiters.forEach { $0.resume() }
        }
    }

    /// Returns once a comparison is waiting for its answer.
    func untilAsked() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock {
                if pending != nil {
                    return true
                }
                askedWaiters.append(continuation)
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Answers the waiting comparison.
    func answer(_ result: CameraSafetyNumberResult) {
        let waiting = lock.withLock {
            defer { pending = nil }
            return pending
        }
        waiting?.resume(returning: result)
    }
}

/// `openContact` that answers only when told.
@MainActor
final class GatedLookup {
    private var pending: CheckedContinuation<UsernameLookupOutcome, Never>?
    private var askedWaiters: [CheckedContinuation<Void, Never>] = []

    var open: @MainActor (Username) async -> UsernameLookupOutcome {
        { [self] _ in
            await withCheckedContinuation { continuation in
                pending = continuation
                let waiters = askedWaiters
                askedWaiters = []
                waiters.forEach { $0.resume() }
            }
        }
    }

    /// Returns once a lookup is waiting for its answer.
    func untilAsked() async {
        if pending != nil {
            return
        }
        await withCheckedContinuation { askedWaiters.append($0) }
    }

    /// Answers the waiting lookup.
    func answer(_ outcome: UsernameLookupOutcome) {
        let waiting = pending
        pending = nil
        waiting?.resume(returning: outcome)
    }
}

/// `openContact` answering `outcome`, recording each username it was asked to open.
@MainActor
final class RecordingLookups {
    private let outcome: UsernameLookupOutcome
    private(set) var usernames: [String] = []

    init(_ outcome: UsernameLookupOutcome) {
        self.outcome = outcome
    }

    var open: @MainActor (Username) async -> UsernameLookupOutcome {
        { [self] username in
            usernames.append(username.value)
            return outcome
        }
    }
}
