import Foundation
import MsgrCore
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-11.37-IOS, the MSGR-7.3-IOS review's follow-ups on the Linked devices model: a scanned code links only after
/// "Link this device?" is accepted (nit 1), the post-link poll budget is wall-clock time (nit 2), and the loading,
/// empty and retry states the screen draws (nits 6, 7 and 8) — every one on injected doubles, never a real clock.
@MainActor
final class LinkedDevicesFollowUpTests: XCTestCase {
    private static let newDeviceKey = Data([0x05] + Array(repeating: 0x7B, count: 32))

    private static var code: String {
        LinkingQRPayload.text(address: "abc", publicKey: newDeviceKey)
    }

    private static func device(_ id: Int) -> LinkedDeviceInfo {
        LinkedDeviceInfo(
            id: id,
            name: "Device \(id)",
            linkedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastActive: Date(timeIntervalSince1970: 1_700_000_100)
        )
    }

    private func makeModel(
        listing: any DeviceListing,
        linking: any DeviceLinking = ScriptedLinking(),
        sleeper: RecordingSleeper = RecordingSleeper(),
        clock: ManualNow = ManualNow()
    ) -> LinkedDevicesModel {
        LinkedDevicesModel(
            listing: listing,
            linking: linking,
            sleep: { try await sleeper.sleep($0) },
            now: { clock.now }
        )
    }

    // MARK: - Nit 1: confirm before the identity key leaves

    func testAScannedCodeOnlyRaisesTheConfirmationAndSendsNothingUntilItIsAccepted() async {
        let linking = ScriptedLinking()
        let sleeper = RecordingSleeper()
        let model = makeModel(
            listing: ScriptedListing([Self.device(1)], then: [[Self.device(1), Self.device(2)]]),
            linking: linking,
            sleeper: sleeper
        )
        await model.load()

        model.scanned(Self.code)

        XCTAssertFalse(model.isScanning)
        XCTAssertEqual(model.pendingLink?.address, "abc", "the confirmation holds the parsed code")
        XCTAssertEqual(linking.linked, [], "the identity key left before the confirmation")
        XCTAssertFalse(model.isLinking)
        XCTAssertTrue(sleeper.slept.isEmpty)

        await model.confirmLink()

        XCTAssertNil(model.pendingLink)
        XCTAssertEqual(linking.linked.map(\.address), ["abc"])
        XCTAssertEqual(model.notice, .linked(name: "Device 2"))
    }

    func testACancelledLinkConfirmationSendsNothing() async {
        let linking = ScriptedLinking()
        let sleeper = RecordingSleeper()
        let model = makeModel(listing: ScriptedListing([Self.device(1)]), linking: linking, sleeper: sleeper)
        await model.load()

        model.scanned(Self.code)
        model.cancelLink()
        await model.confirmLink()

        XCTAssertNil(model.pendingLink)
        XCTAssertEqual(linking.linked, [], "a cancelled confirmation reached the linker")
        XCTAssertTrue(sleeper.slept.isEmpty)
        XCTAssertNil(model.notice)
    }

    /// The dialog's dismissal clears `pendingLink` before its button's task runs; the presented code still links.
    func testConfirmingAfterTheLinkDialogDismissedStillLinksThePresentedCode() async throws {
        let linking = ScriptedLinking()
        let model = makeModel(
            listing: ScriptedListing([Self.device(1)], then: [[Self.device(1), Self.device(2)]]),
            linking: linking
        )
        await model.load()

        model.scanned(Self.code)
        let presented = try XCTUnwrap(model.pendingLink)
        model.cancelLink()
        await model.confirmLink(presented)

        XCTAssertEqual(linking.linked.map(\.address), ["abc"])
    }

    func testTheLinkConfirmationCopyIsStatic() {
        XCTAssertEqual(LinkedDevicesPresenter.linkConfirmTitle, "Link this device?")
        XCTAssertEqual(
            LinkedDevicesPresenter.linkConfirmMessage,
            "It will be able to read and send messages as you. Only link a device you own."
        )
        XCTAssertEqual(LinkedDevicesPresenter.linkConfirmButton, "Link")
        XCTAssertEqual(LinkedDevicesPresenter.linkCancelButton, "Cancel")
    }

    // MARK: - Nit 2: the poll budget is wall-clock time

    /// Each `GET /devices` takes 10 s, so the 60 s budget is spent after 6 polls on the wall clock, not after 30
    /// sleeps (which would have taken 6 minutes).
    func testASlowDeviceListSpendsTheSixtySecondBudgetOnTheWallClock() async {
        let clock = ManualNow()
        let listing = SlowListing([Self.device(1)], clock: clock, secondsPerRead: 10)
        let sleeper = RecordingSleeper()
        let model = makeModel(listing: listing, sleeper: sleeper, clock: clock)
        await model.load()
        XCTAssertEqual(listing.reads, 1)

        model.scanned(Self.code)
        await model.confirmLink()

        XCTAssertEqual(model.notice, .didNotFinish)
        XCTAssertEqual(sleeper.slept.count, 6, "the poll counted sleeps, not elapsed time")
        XCTAssertEqual(listing.reads, 7, "the load plus 6 polls")
        XCTAssertFalse(model.isLinking)
    }

    // MARK: - Nits 6, 7 and 8: empty, loading and retry

    func testTheFirstLoadShowsLoadingAndAFailureOffersRetry() async {
        let arrived = expectation(description: "GET /devices is in flight")
        let listing = GatedListing { arrived.fulfill() }
        let model = makeModel(listing: listing)
        XCTAssertFalse(model.showsLoading)
        XCTAssertFalse(model.shouldOfferRetry, "retry offered before anything failed")

        let load = Task { await model.load() }
        await fulfillment(of: [arrived], timeout: 10)

        XCTAssertTrue(model.showsLoading, "the first load is not shown")
        XCTAssertFalse(model.shouldOfferRetry)
        listing.answer(.failure(ListingOffline()))
        await load.value

        XCTAssertFalse(model.showsLoading)
        XCTAssertEqual(model.notice, .couldNotLoad)
        XCTAssertTrue(model.shouldOfferRetry, "a failed first load cannot be retried on screen")
        XCTAssertFalse(model.showsEmptyState, "an unloaded list is not empty")
    }

    func testRetryingAFailedFirstLoadLoadsAndClearsTheRetry() async {
        let model = makeModel(listing: ScriptedListing([Self.device(1), Self.device(2)], failFirst: 1))
        await model.load()
        XCTAssertTrue(model.shouldOfferRetry)

        await model.load()

        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.shouldOfferRetry)
        XCTAssertFalse(model.showsLoading)
        XCTAssertEqual(model.linkedDevices.map(\.id), [2])
    }

    func testOnlyThisPhoneShowsTheEmptyState() async {
        let alone = makeModel(listing: ScriptedListing([Self.device(1)]))
        XCTAssertFalse(alone.showsEmptyState, "empty before the list loaded")
        await alone.load()
        XCTAssertTrue(alone.showsEmptyState)

        let linked = makeModel(listing: ScriptedListing([Self.device(1), Self.device(2)]))
        await linked.load()
        XCTAssertFalse(linked.showsEmptyState)
    }

    func testTheEmptyLoadingLinkingAndRetryCopyIsStatic() {
        XCTAssertEqual(
            LinkedDevicesPresenter.emptyText,
            "No other devices are linked. Tap Link new device to use msgr on a computer or tablet."
        )
        XCTAssertEqual(LinkedDevicesPresenter.loadingText, "Loading your devices…")
        XCTAssertEqual(LinkedDevicesPresenter.linkingText, "Waiting for the other device to finish linking…")
        XCTAssertEqual(LinkedDevicesPresenter.retryButton, "Try again")
        XCTAssertEqual(LinkedDevicesPresenter.scanCancelButton, "Cancel")
    }
}
