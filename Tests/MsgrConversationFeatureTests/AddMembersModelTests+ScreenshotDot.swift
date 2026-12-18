@testable import MsgrConversationFeature
import XCTest

/// MSGR-33.7-IOS: Add members' rows and chips follow the candidates' observed "allows screenshots" flag while the
/// screen stays open — no second read of the lists.
extension AddMembersModelTests {
    func testTheDotFollowsTheStoredFlagOnRowsAndChipsWhileTheScreenIsOpen() async {
        let groups = ScriptedAddGroups(contacts: .notDetermined)
        let (flags, flag) = AsyncStream<Set<String>>.makeStream()
        groups.screenshotSnapshots = { _ in flags }
        let (model, _) = await makeModel(groups)
        model.toggle("mara")
        let ids = model.verificationCandidateIDs
        let observing = Task { await model.observeScreenshotFlags(for: ids) }
        defer { observing.cancel() }
        XCTAssertFalse(model.rows.contains(where: \.screenshotsAllowed), "nothing observed yet")

        flag.yield(["mara"])
        await waitUntil("Mara's dot appears") { model.rows.contains { $0.id == "mara" && $0.screenshotsAllowed } }
        XCTAssertEqual(model.rows.filter(\.screenshotsAllowed).map(\.id), ["mara"])
        XCTAssertEqual(model.selectedPeople.map { model.allowsScreenshots($0) }, [true], "the chip too")
        flag.yield([])
        await waitUntil("the dot goes") { !model.rows.contains(where: \.screenshotsAllowed) }
        XCTAssertEqual(model.selectedPeople.map { model.allowsScreenshots($0) }, [false])
        XCTAssertEqual(groups.calls, ["candidates"], "every change arrived without reading the lists again")
    }

    /// Review round 1: each row and chip Button sets its own label, which replaces the avatar dot's element, so the
    /// flag is read in that label — and only for a flagged person.
    func testRowAndChipLabelsReadAllowsScreenshotsOnlyForAFlaggedPerson() {
        XCTAssertEqual(
            AddMembersPresenter.rowAccessibilityLabel(
                name: "Mara Okafor", line: "Messaged today", verified: true, allowsScreenshots: true
            ),
            "Safety number verified. Contact name, Mara Okafor, Messaged today. Allows screenshots"
        )
        XCTAssertEqual(
            AddMembersPresenter.rowAccessibilityLabel(
                name: "Mara Okafor", line: "Messaged today", verified: false, allowsScreenshots: false
            ),
            "No verification mark. Contact name, Mara Okafor, Messaged today"
        )
        XCTAssertEqual(
            AddMembersPresenter.removeLabel(name: "Mara Okafor", allowsScreenshots: true),
            "Remove Mara, Allows screenshots"
        )
        XCTAssertEqual(AddMembersPresenter.removeLabel(name: "Mara Okafor", allowsScreenshots: false), "Remove Mara")
    }

    func testACandidatesReadFlagStandsUntilTheObservationAnswers() async {
        let groups = ScriptedAddGroups(contacts: .notDetermined)
        let (model, _) = await makeModel(groups)
        let flagged = AddMemberCandidate(id: "mara", name: "Mara Okafor", screenshotsAllowed: true)
        XCTAssertTrue(model.allowsScreenshots(flagged))
        await model.observeScreenshotFlags(for: model.verificationCandidateIDs)
        XCTAssertTrue(model.allowsScreenshots(flagged), "a seam that publishes nothing keeps the flag as read")
    }
}
