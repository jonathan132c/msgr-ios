import Foundation
@testable import MsgrAppShell
import MsgrCameraFeature
import XCTest

/// MSGR-31.2-IOS (AC6): the flash and grid choices persist per device — the production defaults store and the DEBUG
/// UI-test file store a relaunch reads back — and a fresh device starts at Auto with the grid off.
@MainActor
final class CameraMemoTests: XCTestCase {
    private var directory: URL?
    private var suiteName: String?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CameraMemoTests-\(UUID().uuidString)", isDirectory: true)
        self.directory = directory
        suiteName = "CameraMemoTests-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        if let suiteName {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
    }

    func testTheDefaultsStoreRoundTripsAndStartsAtAutoWithNoGrid() {
        let memo = DefaultsCameraMemo(suiteName: suiteName)
        XCTAssertEqual(memo.read(), .defaults)

        memo.write(CameraSettings(flash: .off, showsGrid: true))

        XCTAssertEqual(DefaultsCameraMemo(suiteName: suiteName).read(), CameraSettings(flash: .off, showsGrid: true))
    }

    /// What `MsgrLaunch.relaunch` sees: a new store over the same pinned directory reads the saved choices.
    func testTheFileStoreSurvivesARelaunch() throws {
        let directory = try XCTUnwrap(directory)
        XCTAssertEqual(FileCameraMemo(directory: directory).read(), .defaults)

        FileCameraMemo(directory: directory).write(CameraSettings(flash: .off, showsGrid: true))

        XCTAssertEqual(FileCameraMemo(directory: directory).read(), CameraSettings(flash: .off, showsGrid: true))
    }

    /// A UI-test launch never touches the real defaults: a pinned store gets the file memo, an unpinned one none.
    func testAUITestLaunchUsesThePinnedFileOrNothing() {
        let unpinned = CameraWiring.settingsStore(arguments: ["-msgr-ui-test-keychain", "registered"])
        XCTAssertNil(unpinned)
        let pinned = CameraWiring.settingsStore(
            arguments: ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-store", "camera-memo"]
        )
        XCTAssertTrue(pinned is FileCameraMemo)
        XCTAssertTrue(CameraWiring.settingsStore(arguments: []) is DefaultsCameraMemo)
    }

    /// The camera fixture argument selects the scripted device only in a UI-test launch.
    func testTheCameraFixtureNeedsAUITestLaunch() {
        XCTAssertNil(UITestCameraFixture.requested(arguments: ["-msgr-ui-test-camera", "fixture"]))
        let launch = ["-msgr-ui-test-keychain", "registered", "-msgr-ui-test-camera"]
        XCTAssertNotNil(UITestCameraFixture.requested(arguments: launch + ["fixture"]))
        XCTAssertNotNil(UITestCameraFixture.requested(arguments: launch + ["denied"]))
        XCTAssertNil(UITestCameraFixture.requested(arguments: launch + ["bogus"]))
    }
}
