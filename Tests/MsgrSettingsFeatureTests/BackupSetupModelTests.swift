import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-9.3-IOS AC4–AC6 at the model layer: the acknowledgment gates Turn on backups, step 3 needs four randomly drawn
/// groups, Copy is local-only for 60 s, Password manager and Print are invoked, and only a successful enrollment
/// reports `pendingFirstBackup` — never `on`, never on a failed confirmation or registration.
@MainActor
final class BackupSetupModelTests: XCTestCase {
    private final class RecordingEnroller: BackupEnrolling, @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [(RecoveryKey, BackupTier)] = []
        let fails: Bool

        init(fails: Bool = false) {
            self.fails = fails
        }

        var enrolled: [BackupTier] {
            lock.withLock { calls.map(\.1) }
        }

        var keys: [RecoveryKey] {
            lock.withLock { calls.map(\.0) }
        }

        func enroll(_ key: RecoveryKey, tier: BackupTier) async throws(BackupEnrollError) {
            lock.withLock { calls.append((key, tier)) }
            if fails {
                throw .failed
            }
        }
    }

    private final class RecordingPasteboard: RecoveryKeyPasteboard, @unchecked Sendable {
        private let lock = NSLock()
        private var copies: [PasteboardCopy] = []

        var all: [PasteboardCopy] {
            lock.withLock { copies }
        }

        func copy(_ text: String, expiresAfter: TimeInterval, localOnly: Bool) {
            let recorded = PasteboardCopy(text: text, expiresAfter: expiresAfter, localOnly: localOnly)
            lock.withLock { copies.append(recorded) }
        }
    }

    private final class RecordingPrinter: RecoveryKeyPrinting, @unchecked Sendable {
        private(set) var pages: [String] = []
        private(set) var cancellations = 0

        func cancelPrinting() {
            cancellations += 1
        }

        func printPage(_ text: String) {
            pages.append(text)
        }
    }

    private static let key: RecoveryKey = {
        guard let key = RecoveryKey(bytes: Data((0 ..< 40).map { UInt8($0) })) else {
            preconditionFailure("40 bytes")
        }
        return key
    }()

    private static let groups = [1, 4, 9, 14]

    private var enroller = RecordingEnroller()
    private var pasteboard = RecordingPasteboard()
    private var printer = RecordingPrinter()
    private var reported: [BackupState] = []

    private func makeModel(
        enroller: RecordingEnroller? = nil,
        makeKey: (() throws -> RecoveryKey)? = nil
    ) -> BackupSetupModel {
        if let enroller {
            self.enroller = enroller
        }
        return BackupSetupModel(
            enroller: self.enroller,
            pasteboard: pasteboard,
            printer: printer,
            makeKey: makeKey ?? { Self.key },
            pickGroups: { Self.groups },
            onStateChanged: { [weak self] state in self?.reported.append(state) }
        )
    }

    /// Steps 1 → 2 → (acknowledged) → 3.
    private func modelAtConfirmation(enroller: RecordingEnroller? = nil) -> BackupSetupModel {
        let model = makeModel(enroller: enroller)
        model.beginSaveKey()
        model.acknowledged = true
        model.continueToConfirmation()
        return model
    }

    private func typeCorrectGroups(into model: BackupSetupModel) {
        model.confirmationEntries = Self.groups.map { Self.key.groups[$0].uppercased() }
    }

    // MARK: Step 2 gating (AC4)

    func testTurnOnBackupsStaysDisabledUntilTheAcknowledgmentIsChecked() {
        let model = makeModel()
        XCTAssertEqual(model.step, .explain)
        XCTAssertFalse(model.turnOnEnabled, "no key yet")
        model.beginSaveKey()
        XCTAssertEqual(model.step, .saveKey)
        XCTAssertEqual(model.recoveryKey, Self.key)
        XCTAssertFalse(model.turnOnEnabled)
        model.continueToConfirmation()
        XCTAssertEqual(model.step, .saveKey, "an unacknowledged Turn on backups does nothing")

        model.acknowledged = true
        XCTAssertTrue(model.turnOnEnabled)
        model.acknowledged = false
        XCTAssertFalse(model.turnOnEnabled, "unchecking disables it again")
        model.acknowledged = true
        model.continueToConfirmation()
        XCTAssertEqual(model.step, .confirm)
        XCTAssertEqual(model.confirmationIndexes, Self.groups)
        XCTAssertEqual(model.confirmationEntries, ["", "", "", ""])
        XCTAssertTrue(reported.isEmpty)
        XCTAssertTrue(enroller.enrolled.isEmpty)
    }

    func testAKeyThatCannotBeMadeStaysOnStepOne() {
        let model = makeModel(makeKey: { throw RecoveryKey.GenerationError.randomUnavailable })
        model.beginSaveKey()
        XCTAssertEqual(model.step, .explain)
        XCTAssertNil(model.recoveryKey)
        XCTAssertEqual(model.failure, .keyUnavailable)
    }

    func testTheDefaultPickerDrawsFourDistinctGroupsFromTheGenerator() {
        var generator = SplitMix(seed: 7)
        let first = BackupSetupModel.randomGroups(using: &generator)
        XCTAssertEqual(first.count, 4)
        XCTAssertEqual(Set(first).count, 4)
        XCTAssertTrue(first.allSatisfy { (0 ..< 16).contains($0) })
        var draws: Set<[Int]> = []
        for _ in 0 ..< 20 {
            draws.insert(BackupSetupModel.randomGroups())
        }
        XCTAssertGreaterThan(draws.count, 1, "the groups are drawn at random, not fixed")
    }

    // MARK: Step 3 (AC4, AC6)

    func testFourMatchingGroupsTypedInAnyCaseEnrollAndReportPendingFirstBackup() async {
        let model = modelAtConfirmation()
        model.tier = .paid
        typeCorrectGroups(into: model)
        XCTAssertTrue(model.isConfirmed)
        XCTAssertTrue(model.canSubmitConfirmation)

        let succeeded = await model.confirm()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(model.step, .done)
        XCTAssertEqual(enroller.enrolled, [.paid])
        XCTAssertEqual(enroller.keys, [Self.key])
        XCTAssertEqual(reported, [.pendingFirstBackup], "configuration readiness, never On")
        XCTAssertNil(model.recoveryKey, "the key is dropped once set up")
        XCTAssertNil(model.failure)
    }

    func testThreeRightGroupsAndOneWrongDoNotTurnAnythingOn() async {
        let model = modelAtConfirmation()
        typeCorrectGroups(into: model)
        model.confirmationEntries[3] = "zzzz"
        XCTAssertFalse(model.isConfirmed)

        let succeeded = await model.confirm()

        XCTAssertFalse(succeeded)
        XCTAssertEqual(model.step, .confirm)
        XCTAssertEqual(model.failure, .confirmationMismatch)
        XCTAssertTrue(enroller.enrolled.isEmpty, "a failed confirmation never registers")
        XCTAssertTrue(reported.isEmpty, "a failed confirmation never reports backups enabled")
        XCTAssertNotNil(model.recoveryKey)
    }

    func testTheRightGroupsAtTheWrongIndexesAreRefused() async {
        let model = modelAtConfirmation()
        model.confirmationEntries = [0, 5, 10, 15].map { Self.key.groups[$0] }
        XCTAssertFalse(model.isConfirmed)
        await model.confirm()
        XCTAssertEqual(model.failure, .confirmationMismatch)
        XCTAssertTrue(reported.isEmpty)
    }

    func testAFailedRegistrationDoesNotReportBackupsEnabled() async {
        let model = modelAtConfirmation(enroller: RecordingEnroller(fails: true))
        typeCorrectGroups(into: model)

        let succeeded = await model.confirm()

        XCTAssertFalse(succeeded)
        XCTAssertEqual(enroller.enrolled.count, 1)
        XCTAssertEqual(model.step, .confirm)
        XCTAssertEqual(model.failure, .couldNotTurnOn)
        XCTAssertTrue(reported.isEmpty, "a failed registration never reports backups enabled")
        XCTAssertNotNil(model.recoveryKey, "the user can retry with the same key")
    }

    func testBackFromStepThreeKeepsTheKeyAndTheAcknowledgment() {
        let model = modelAtConfirmation()
        model.backToKey()
        XCTAssertEqual(model.step, .saveKey)
        XCTAssertEqual(model.recoveryKey, Self.key)
        XCTAssertTrue(model.turnOnEnabled)
    }

    // MARK: Key actions (AC5)

    func testCopyPutsTheKeyOnThePasteboardLocalOnlyFor60Seconds() {
        let model = makeModel()
        model.copyKey()
        XCTAssertTrue(pasteboard.all.isEmpty, "nothing to copy before the key exists")
        model.beginSaveKey()
        model.copyKey()
        XCTAssertEqual(
            pasteboard.all,
            [PasteboardCopy(text: Self.key.grouped, expiresAfter: 60, localOnly: true)]
        )
        XCTAssertEqual(BackupSetupModel.copyExpiry, 60)
    }

    func testPasswordManagerOpensSharingAndPrintSendsTheKeyToThePrinter() throws {
        let model = makeModel()
        model.beginSaveKey()
        XCTAssertFalse(model.isSharing)
        model.shareToPasswordManager()
        XCTAssertTrue(model.isSharing)

        model.printKey()
        let page = try XCTUnwrap(printer.pages.first)
        XCTAssertEqual(printer.pages.count, 1)
        XCTAssertTrue(page.contains("aaas ea2e awda qcaj"))
        XCTAssertTrue(page.contains("enuc kjth"))
    }

    func testLosingSensitiveScreenOwnershipRevokesPrintingAndSharing() {
        let model = makeModel()
        model.beginSaveKey()
        model.shareToPasswordManager()
        model.printKey()
        XCTAssertEqual(printer.pages.count, 1)
        model.cancelPendingExports()
        XCTAssertEqual(printer.cancellations, 1)
        XCTAssertFalse(model.isSharing)
    }

    func testDiscardingDropsTheKeyAndTheTypedGroups() {
        let model = modelAtConfirmation()
        typeCorrectGroups(into: model)
        model.discardKey()
        XCTAssertNil(model.recoveryKey)
        XCTAssertEqual(model.confirmationEntries, ["", "", "", ""])
        XCTAssertFalse(model.isConfirmed)
    }
}

/// One recorded Copy recovery key: the text and the options it was put on the pasteboard with.
private struct PasteboardCopy: Equatable {
    let text: String
    let expiresAfter: TimeInterval
    let localOnly: Bool
}

/// A seeded generator, so the default picker's draw is reproducible.
private struct SplitMix: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
