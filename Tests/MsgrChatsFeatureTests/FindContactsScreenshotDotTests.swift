import Foundation
@testable import MsgrChatsFeature
import XCTest

/// MSGR-33.7-IOS: Find contacts' avatars follow the matches' observed "allows screenshots" flag while the results
/// stay open — a change redraws the dot with no second discovery.
@MainActor
final class FindContactsScreenshotDotTests: XCTestCase {
    private static let mara = DiscoveredContact(
        aci: "8C4A2E6B-1F3D-4A5B-9C7D-0E1F2A3B4C5D", displayName: "Mara", contactName: "Mara"
    )
    private static let ada = DiscoveredContact(
        aci: "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d", displayName: "ada", contactName: "ada"
    )

    private func makeModel(_ discovery: FakeContactDiscovery) -> FindContactsModel {
        FindContactsModel(discovering: discovery, openSettings: {}, open: { _, _ in nil })
    }

    func testTheDotFollowsTheStoredFlagWhileTheResultsShow() async {
        let discovery = FakeContactDiscovery(.authorized, found: [Self.mara, Self.ada])
        let (flags, flag) = AsyncThrowingStream<Set<String>, any Error>.makeStream()
        discovery.screenshotFlags = flags
        let model = makeModel(discovery)
        await model.start()
        let observing = Task { await model.observeScreenshotFlags() }
        defer { observing.cancel() }
        XCTAssertFalse(model.allowsScreenshots(Self.mara), "nothing observed yet")

        flag.yield([Self.mara.aci.lowercased()])
        await waitUntil("Mara's dot appears") { model.allowsScreenshots(Self.mara) }
        XCTAssertFalse(model.allowsScreenshots(Self.ada))
        flag.yield([Self.ada.aci])
        await waitUntil("the dot moves to Ada") { !model.allowsScreenshots(Self.mara) }
        XCTAssertTrue(model.allowsScreenshots(Self.ada))
        XCTAssertEqual(discovery.discoveries, 1, "every change arrived without looking contacts up again")
    }

    /// Review round 1: the row's Button label replaces the dot's element, so the flag must be read in that label.
    func testTheRowLabelReadsAllowsScreenshotsOnlyWhileTheDotShows() async {
        let discovery = FakeContactDiscovery(.authorized, found: [Self.mara, Self.ada])
        let (flags, flag) = AsyncThrowingStream<Set<String>, any Error>.makeStream()
        discovery.screenshotFlags = flags
        let model = makeModel(discovery)
        await model.start()
        let observing = Task { await model.observeScreenshotFlags() }
        defer { observing.cancel() }

        flag.yield([Self.mara.aci.lowercased()])
        await waitUntil("Mara's dot appears") { model.allowsScreenshots(Self.mara) }
        XCTAssertEqual(
            model.rowAccessibilityLabel(Self.mara),
            "No verification mark. Contact name, Mara. Allows screenshots"
        )
        XCTAssertEqual(model.rowAccessibilityLabel(Self.ada), "No verification mark. Contact name, ada")
    }

    func testAFailedObservationShowsNoDot() async {
        let discovery = FakeContactDiscovery(.authorized, found: [Self.mara])
        let (flags, flag) = AsyncThrowingStream<Set<String>, any Error>.makeStream()
        discovery.screenshotFlags = flags
        let model = makeModel(discovery)
        await model.start()
        let observing = Task { await model.observeScreenshotFlags() }
        flag.yield([Self.mara.aci.lowercased()])
        await waitUntil("Mara's dot appears") { model.allowsScreenshots(Self.mara) }
        flag.finish(throwing: URLError(.cannotOpenFile))
        await observing.value
        XCTAssertFalse(model.allowsScreenshots(Self.mara), "unreadable is no dot, never the last value")
    }

    func testNothingIsObservedBeforeResults() async {
        let discovery = FakeContactDiscovery(.notDetermined, found: [Self.mara])
        let (flags, flag) = AsyncThrowingStream<Set<String>, any Error>.makeStream()
        discovery.screenshotFlags = flags
        flag.yield([Self.mara.aci.lowercased()])
        let model = makeModel(discovery)
        await model.start()
        await model.observeScreenshotFlags()
        XCTAssertFalse(model.allowsScreenshots(Self.mara))
    }
}
