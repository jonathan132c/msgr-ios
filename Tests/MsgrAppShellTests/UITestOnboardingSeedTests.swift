#if DEBUG
    import Foundation
    import MsgrAPI
    @testable import MsgrAppShell
    import MsgrCore
    import MsgrStorage
    import XCTest

    /// MSGR-4.19-IOS: every seeded UI-test store is onboarded by default (so every other registered-launch suite still
    /// lands on the tabs); `-msgr-ui-test-onboarding pending` leaves it to onboard and `pending-with-username` stores
    /// only a username. The UI-test username stub reports `taken` unavailable and reserves anything else.
    final class UITestOnboardingSeedTests: XCTestCase {
        private var fixture: ShellFixture?

        override func tearDown() async throws {
            fixture?.remove()
            fixture = nil
        }

        func testEveryLaunchWithoutTheArgumentIsOnboarded() throws {
            let fixture = try ShellFixture()
            self.fixture = fixture
            try UITestLaunchMode.seedOnboarding(
                into: fixture.database,
                arguments: ["-msgr-ui-test-keychain", "registered"]
            )

            XCTAssertEqual(OnboardingStatus.read(from: fixture.launch), .notNeeded)
            XCTAssertNil(try PreferencesStore(database: fixture.database).readUsername())
        }

        func testPendingLeavesOnboardingToShow() throws {
            let fixture = try ShellFixture()
            self.fixture = fixture
            try UITestLaunchMode.seedOnboarding(
                into: fixture.database,
                arguments: ["-msgr-ui-test-onboarding", "pending"]
            )

            XCTAssertEqual(OnboardingStatus.read(from: fixture.launch), .needed)
        }

        func testPendingWithUsernameStoresOnlyTheUsername() throws {
            let fixture = try ShellFixture()
            self.fixture = fixture
            try UITestLaunchMode.seedOnboarding(
                into: fixture.database,
                arguments: ["-msgr-ui-test-onboarding", "pending-with-username"]
            )
            let preferences = PreferencesStore(database: fixture.database)

            XCTAssertEqual(try preferences.readUsername()?.value, UITestLaunchMode.seededUsername)
            XCTAssertFalse(try preferences.readOnboardingComplete(), "the username alone must route past onboarding")
            XCTAssertEqual(OnboardingStatus.read(from: fixture.launch), .notNeeded)
        }

        func testTheUsernameStubIsAvailableBothWays() async throws {
            let stub = UITestLaunchMode.UsernameService()
            let taken = try XCTUnwrap(Nickname(UITestLaunchMode.UsernameService.unavailableNickname))
            do {
                _ = try await stub.reserve(taken)
                XCTFail("the unavailable nickname reserved")
            } catch {
                XCTAssertEqual(error, .noFreeDiscriminator)
            }
            let reservation = try await stub.reserve(XCTUnwrap(Nickname("mara")))
            XCTAssertEqual(reservation.username.value, "mara.42")
        }
    }
#endif
