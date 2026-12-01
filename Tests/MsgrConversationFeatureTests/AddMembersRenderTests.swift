#if canImport(AppKit)
    import AppKit
    import Foundation
    @testable import MsgrConversationFeature
    import MsgrDesign
    import SwiftUI
    import XCTest

    /// MSGR-6.5-IOS: Add members hosted in an AppKit window on macOS (the simulator UI tests drive it end to end).
    /// MSGR-6.8-IOS: each case asserts the element its state is meant to draw — picking draws the chips and relabels
    /// the button, the sheet and the done state cover the screen with their copy, Contacts' Find contacts replaces the
    /// rows, the search hides who does not match, and a 403 draws its line — read by identifier from the rendered
    /// production view's accessibility tree (`AddMembersRender`). Never byte inequality of two renders: an unrelated
    /// styling change keeps two renders unequal while the chip, label or error line is missing
    /// (scripts/add-members-render-proof.sh, docs/msgr-6-8-ios-render-proof.md).
    @MainActor
    final class AddMembersRenderTests: XCTestCase {
        private var renders: [AddMembersRender] = []

        override func tearDown() async throws {
            renders.forEach { $0.close() }
            renders = []
        }

        private func render(_ model: AddMembersModel) throws -> AddMembersRender {
            let render = try AddMembersRender(model)
            renders.append(render)
            return render
        }

        private func model(_ groups: ScriptedAddGroups = ScriptedAddGroups()) async -> AddMembersModel {
            let now = AddMembersPeople.now
            let model = AddMembersModel(
                conversationID: "group",
                groupName: "Tenants Union",
                memberCount: 248,
                groups: groups,
                now: { now },
                calendar: AddMembersPeople.utc
            )
            await model.load()
            return model
        }

        func testIdleDrawsNoChipsAndTheSelectPeopleLabel() async throws {
            let idle = try await render(model())

            let label = await idle.text("add-members-add")
            XCTAssertEqual(label, AddMembersPresenter.selectPeople, "the idle Add button's label")
            XCTAssertNil(idle.element("add-members-chips"), "nothing is picked, yet a chip row drew")
            XCTAssertNil(idle.element("add-members-confirm"), "the confirmation sheet drew before Add")
        }

        func testPickingDrawsEachChipAndRelabelsTheButton() async throws {
            let model = await model()
            model.toggle("mara")
            model.toggle("jonas")
            let picked = try render(model)

            let mara = await picked.text("add-members-chip-mara")
            XCTAssertEqual(mara, "Remove Mara", "picking Mara drew no Mara chip")
            let jonas = await picked.text("add-members-chip-jonas")
            XCTAssertEqual(jonas, "Remove Jonas", "picking Jonas drew no Jonas chip")
            XCTAssertNotNil(picked.element("add-members-chips"), "the chips drew outside their row")
            let label = await picked.text("add-members-add")
            XCTAssertEqual(label, "Add 2 people", "picking two people did not relabel the Add button")
            XCTAssertEqual(label, AddMembersPresenter.addLabel(count: 2))
            XCTAssertNil(picked.element("add-members-confirm"), "the confirmation sheet drew before Add")
        }

        func testAddDrawsTheConfirmationSheet() async throws {
            let model = await model()
            model.toggle("mara")
            model.toggle("jonas")
            model.requestAdd()
            let confirming = try render(model)

            let sheet = await confirming.waitFor("add-members-confirm")
            XCTAssertNotNil(sheet, "the confirmation sheet did not draw")
            let title = await confirming.text("add-members-confirm-title")
            XCTAssertEqual(title, "Add Mara and Jonas to Tenants Union?", "the sheet's title")
            XCTAssertEqual(title, model.confirmTitle)
            let add = await confirming.text("add-members-confirm-add")
            XCTAssertEqual(add, AddMembersPresenter.confirmAdd, "the sheet's Add to group button")
        }

        func testASuccessfulAddDrawsTheDoneState() async throws {
            let model = await model()
            model.toggle("mara")
            model.toggle("jonas")
            model.requestAdd()
            await model.confirm()?.value
            let done = try render(model)

            let title = await done.text("add-members-done-title")
            XCTAssertEqual(title, "2 people added", "the done state's title")
            let body = await done.text("add-members-done-body")
            XCTAssertEqual(body, "The group now shows \"You added Mara and Jonas\".", "the done state's line")
            XCTAssertNotNil(done.element("add-members-done"), "the done state drew outside its cover")
            XCTAssertNil(done.element("add-members-confirm"), "the confirmation sheet stayed over the done state")
        }

        func testContactsWithoutAccessDrawsFindContactsInsteadOfRows() async throws {
            let model = await model(ScriptedAddGroups(contacts: .denied, granted: .denied))
            model.tab = .contacts
            let contacts = try render(model)

            let header = await contacts.text("add-members-find-contacts")
            XCTAssertEqual(header, AddMembersPresenter.findContacts, "Contacts drew no Find contacts")
            let explanation = await contacts.text("add-members-find-contacts-text")
            XCTAssertEqual(explanation, AddMembersPresenter.contactsDenied, "Find contacts' denied explanation")
            let settings = await contacts.text("add-members-contacts-settings")
            XCTAssertEqual(settings, AddMembersPresenter.openSettings, "denied Contacts offers no Open Settings")
            XCTAssertNotNil(contacts.element("add-members-footnote"), "the Contacts footnote did not draw")
            XCTAssertNil(contacts.element("add-members-row-mara"), "Contacts drew Recent chats' rows")
        }

        func testSearchDrawsOnlyTheMatchingRows() async throws {
            let model = await model()
            model.query = "jon"
            let search = try render(model)

            let jonas = await search.waitFor("add-members-row-jonas")
            XCTAssertNotNil(jonas, "the search hid the matching row")
            XCTAssertNil(search.element("add-members-row-mara"), "the search drew a row that does not match")
            XCTAssertNil(search.element("add-members-row-dad"), "the search drew a row that does not match")
        }

        func testGrantingContactsClearsVerificationUntilTheReplacementSnapshot() async throws {
            let groups = ScriptedAddGroups(contacts: .notDetermined)
            let (snapshots, replacement) = AsyncStream<Set<String>>.makeStream()
            defer { replacement.finish() }
            let observingContacts = expectation(description: "Observing the expanded candidate set")
            groups.verificationSnapshots = { ids in
                if ids.contains("amir") {
                    observingContacts.fulfill()
                    return snapshots
                }
                return AsyncStream { continuation in
                    continuation.yield(["mara"])
                    continuation.finish()
                }
            }
            let model = await model(groups)
            let screen = try render(model)
            await waitUntil("Mara has the verified seal in Recent chats") {
                model.rows.first { $0.id == "mara" }?.isVerified == true
            }

            await model.continueWithContacts()
            model.tab = .contacts
            XCTAssertEqual(model.rows.first { $0.id == "mara" }?.isVerified, false, "Grant retained Mara's old seal")
            await fulfillment(of: [observingContacts], timeout: 10)
            let amir = await screen.waitFor("add-members-row-amir")
            XCTAssertNotNil(amir, "The Contacts rows did not render")
            let mara = try XCTUnwrap(screen.element("add-members-row-mara"))
            XCTAssertEqual(
                mara.accessibilityLabel?(), "No verification mark. Contact name, Mara Okafor, In your contacts"
            )
            XCTAssertEqual(AddMembersRender.stringValue(of: mara), "not selected")

            replacement.yield(["amir"])
            await waitUntil("Only Amir has the verified seal after the replacement snapshot") {
                model.rows.filter(\.isVerified).map(\.id) == ["amir"]
            }
        }

        func testAForbiddenAddDrawsItsLineAndKeepsTheSelection() async throws {
            let groups = ScriptedAddGroups()
            groups.failAdd(with: GroupActionError.notAllowed)
            let model = await model(groups)
            model.toggle("mara")
            model.requestAdd()
            await model.confirm()?.value
            let refused = try render(model)

            let failure = await refused.text("add-members-failure")
            XCTAssertEqual(failure, "Only admins can add members now", "the 403 line did not draw")
            XCTAssertEqual(failure, AddMembersPresenter.notAllowed)
            let chip = await refused.text("add-members-chip-mara")
            XCTAssertEqual(chip, "Remove Mara", "the refused add dropped the selection's chip")
            XCTAssertNil(refused.element("add-members-retry"), "a 403 offered Retry (only other failures may)")
            let label = await refused.text("add-members-add")
            XCTAssertEqual(label, AddMembersPresenter.addLabel(count: 1), "the refused add relabelled the button")
        }
    }
#endif
