import Foundation
@testable import MsgrConversationFeature
import MsgrStorage
import XCTest

/// MSGR-6.5-IOS: Add members' model over a scripted seam — one selection across both tabs (AC4), local search with no
/// request (AC5), the button's states (AC3), one add for the whole selection (AC6), and a 403 vs an offline failure
/// that both keep the selection (AC7). MSGR-6.6-IOS also pins local username search and username preservation.
@MainActor
final class AddMembersModelTests: XCTestCase {
    private func makeModel(
        _ groups: ScriptedAddGroups = ScriptedAddGroups()
    ) async -> (AddMembersModel, ScriptedAddGroups) {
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
        return (model, groups)
    }

    func testRecentChatsAreNewestFirstWithTheirLinesAndPriyaDisabled() async {
        let (model, _) = await makeModel()

        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.rows.map(\.name), ["Mara Okafor", "Dad", "Jonas Reyes", "Priya Lal", "Sofia Okafor"])
        XCTAssertEqual(model.rows.map(\.line), [
            "Messaged today", "Messaged today", "Messaged yesterday", "Already in this group", "Messaged last week",
        ])
        let priya = model.rows[3]
        XCTAssertTrue(priya.isMember)
        XCTAssertTrue(priya.isChecked, "a member is not drawn checked")
        model.toggle("priya")
        XCTAssertEqual(model.selection, [], "a member could be picked")
        XCTAssertEqual(model.subtitle, "Tenants Union · 248 members")
    }

    func testSelectionIsSharedAcrossTabs() async {
        let (model, _) = await makeModel()

        model.toggle("jonas")
        model.tab = .contacts
        XCTAssertEqual(model.rows.first { $0.name == "Jonas Reyes" }?.isChecked, true, "Contacts lost Recent's pick")
        XCTAssertEqual(model.rows.first { $0.name == "Mara Okafor" }?.isChecked, false)
        XCTAssertEqual(model.rows.map(\.line).first, "In your contacts")

        model.toggle("jonas")
        model.tab = .recent
        XCTAssertEqual(model.rows.first { $0.name == "Jonas Reyes" }?.isChecked, false, "unpicking in Contacts")
        XCTAssertEqual(model.selection, [])
    }

    func testTheButtonAndChipsFollowTheSelection() async {
        let (model, _) = await makeModel()
        XCTAssertEqual(model.addLabel, "Select people to add")
        XCTAssertFalse(model.canAdd)
        model.requestAdd()
        XCTAssertFalse(model.isConfirming, "an empty selection opened the sheet")

        model.toggle("mara")
        XCTAssertEqual(model.addLabel, "Add 1 person")
        model.toggle("jonas")
        XCTAssertEqual(model.addLabel, "Add 2 people")
        XCTAssertTrue(model.canAdd)
        XCTAssertEqual(
            model.selectedPeople.map { AddMembersPresenter.removeLabel(name: $0.name) },
            ["Remove Mara", "Remove Jonas"]
        )
        model.requestAdd()
        XCTAssertTrue(model.isConfirming)
        XCTAssertEqual(model.confirmTitle, "Add Mara and Jonas to Tenants Union?")
        model.cancelConfirm()
        XCTAssertFalse(model.isConfirming)
        XCTAssertEqual(model.selection, ["mara", "jonas"], "Cancel dropped the selection")
    }
}

extension AddMembersModelTests {
    func testSearchMatchesARecentPeersUsernameWhenItsNameDoesNotMatch() async throws {
        let (model, _) = await makeModel()
        let jonas = try XCTUnwrap(model.recents.first { $0.id == "jonas" })
        XCTAssertEqual(jonas.username, "jreyes.42")
        XCTAssertFalse(jonas.name.localizedCaseInsensitiveContains("jreyes"), "the name would mask the regression")

        for query in ["jreyes", "JREYES", " \nJrEyEs\t", ".42"] {
            model.query = query
            XCTAssertEqual(model.rows.map(\.id), [jonas.id], "username query: \(query)")
            XCTAssertEqual(model.rows.map(\.name), ["Jonas Reyes"])
            XCTAssertNil(model.emptyText)
        }
    }

    func testSearchFiltersBothListsLocallyAndRecordsZeroRequests() async throws {
        let (model, groups) = await makeModel()
        let callsAfterLoad = groups.calls
        let recorder = try RequestRecorder.start()
        defer { recorder.stop() }

        for tab in [AddMembersModel.Tab.recent, .contacts] {
            model.tab = tab
            for (query, expected) in [
                ("j", ["jonas"]),
                ("jo", ["jonas"]),
                ("jon", ["jonas"]),
                ("jreyes", ["jonas"]),
                ("JREYES", ["jonas"]),
                (" \njreyes\t", ["jonas"]),
                ("MARA", ["mara"]),
                ("zed", []),
            ] {
                model.query = query
                XCTAssertEqual(model.rows.map(\.id), expected, "query: \(query)")
                XCTAssertEqual(groups.calls, callsAfterLoad, "searching reached the seam")
                XCTAssertEqual(recorder.count, 0, "searching made a network request")
            }
            XCTAssertEqual(model.emptyText, "No one matches \"zed\"")

            let everyone = tab == .recent ? AddMembersPeople.recents : AddMembersPeople.contacts
            XCTAssertNil(everyone.first { $0.id == "mara" }?.username, "name matching must work without a username")
            for query in ["", " \n\t"] {
                model.query = query
                XCTAssertEqual(model.rows.map(\.id), everyone.map(\.id), "blank search hid candidates")
                XCTAssertNil(model.emptyText)
            }
        }

        XCTAssertEqual(groups.calls, callsAfterLoad, "searching reached the seam")
        XCTAssertEqual(recorder.count, 0, "searching made a network request")
        // The recorder is live: a deliberate request IS seen, so the zero above is not a dead recorder's.
        _ = try? await URLSession.shared.data(from: XCTUnwrap(URL(string: "https://recorder-liveness.invalid/")))
        XCTAssertEqual(recorder.count, 1, "the recorder did not see a deliberate request")
        XCTAssertEqual(groups.calls, callsAfterLoad, "searching reached the seam after the first await")
    }

    func testAddingKeepsUsernameSearchAndMemberFlagsInBothTabs() async throws {
        let (model, _) = await makeModel()
        let recent = try XCTUnwrap(model.recents.first { $0.id == "jonas" })
        guard case let .matched(contacts) = model.contacts else {
            return XCTFail("fixture contacts did not load")
        }
        let contact = try XCTUnwrap(contacts.first { $0.id == recent.id })
        model.query = "jreyes"
        model.toggle(recent.id)
        for tab in [AddMembersModel.Tab.recent, .contacts] {
            model.tab = tab
            let row = try XCTUnwrap(model.rows.first)
            XCTAssertEqual(row.id, recent.id)
            XCTAssertTrue(row.isChecked, "username search lost the shared selection")
            XCTAssertFalse(row.isMember)
        }

        let adding = try XCTUnwrap(model.confirm())
        await adding.value
        XCTAssertEqual(model.added, ["Jonas Reyes"])
        XCTAssertEqual(model.selectedPeople.first?.username, "jreyes.42")
        model.addMore()
        XCTAssertEqual(model.selection, [])
        XCTAssertEqual(model.memberCount, 249)
        model.query = "JREYES"
        for tab in [AddMembersModel.Tab.recent, .contacts] {
            model.tab = tab
            XCTAssertEqual(model.rows.map(\.id), [recent.id], "flagging membership lost the username")
            let row = try XCTUnwrap(model.rows.first)
            XCTAssertEqual(row.name, recent.name)
            XCTAssertEqual(row.line, AddMembersPresenter.alreadyMember)
            XCTAssertTrue(row.isMember)
            XCTAssertTrue(row.isChecked)
        }
        guard case let .matched(joinedContacts) = model.contacts else {
            return XCTFail("flagging membership lost Contacts")
        }
        let joinedRecent = try XCTUnwrap(model.recents.first { $0.id == recent.id })
        let joinedContact = try XCTUnwrap(joinedContacts.first { $0.id == contact.id })
        for (joined, original) in [(joinedRecent, recent), (joinedContact, contact)] {
            XCTAssertEqual(joined.id, original.id)
            XCTAssertEqual(joined.name, original.name)
            XCTAssertEqual(joined.username, original.username)
            XCTAssertEqual(joined.lastMessagedAt, original.lastMessagedAt)
            XCTAssertTrue(joined.isMember)
        }
        model.toggle(recent.id)
        XCTAssertEqual(model.selection, [], "the added member could be selected again")
    }
}

extension AddMembersModelTests {
    func testTheSubtitleCountsThePeopleJustAdded() async {
        let (model, _) = await makeModel()
        model.toggle("mara")
        model.toggle("jonas")

        await model.confirm()?.value
        model.addMore()

        XCTAssertEqual(model.subtitle, "Tenants Union · 250 members", "Add more people kept the old member count")
    }

    func testTheDoneStateNamesWhoTheSeamSaysTheRowNamed() async {
        let groups = ScriptedAddGroups()
        groups.rowNames = ["mara": "Mara O."]
        let (model, _) = await makeModel(groups)
        model.toggle("mara")
        await model.confirm()?.value
        XCTAssertEqual(model.added, ["Mara O."], "the done state used the screen's name, not the written row's")
    }

    func testGrantedContactsAreLookedUpAfterRecentChatsShow() async {
        let groups = ScriptedAddGroups(contacts: .searching, granted: .matched(AddMembersPeople.contacts))
        let (model, _) = await makeModel(groups)

        XCTAssertEqual(groups.calls, ["candidates", "contacts"])
        model.tab = .contacts
        XCTAssertFalse(model.showsFindContacts)
        XCTAssertEqual(model.rows.count, 4)
    }

    func testOneLookupPerScreenEvenWhenLoadReentersOrMorePeopleAreAdded() async {
        let groups = ScriptedAddGroups(contacts: .searching, granted: .matched(AddMembersPeople.contacts))
        groups.holdNextLookup()
        let now = AddMembersPeople.now
        let model = AddMembersModel(
            conversationID: "group",
            groupName: "Tenants Union",
            memberCount: 248,
            groups: groups,
            now: { now },
            calendar: AddMembersPeople.utc
        )

        let first = Task { await model.load() }
        await groups.lookupArrived()
        await model.load()
        XCTAssertEqual(groups.lookups, 1, "a load while a lookup was in flight started a second one")
        groups.releaseLookup()
        await first.value
        model.tab = .contacts
        model.toggle("amir")
        await model.confirm()?.value
        model.addMore()

        XCTAssertEqual(groups.lookups, 1, "Add more people looked the contacts up again")
        XCTAssertEqual(model.rows.first { $0.id == "amir" }?.isMember, true, "the person just added is not a member")
        XCTAssertEqual(model.rows.first { $0.id == "amir" }?.line, AddMembersPresenter.alreadyMember)
    }

    func testAContactsLookupThatLandsAfterAnAddStillShowsThePersonAsAMember() async {
        let groups = ScriptedAddGroups(contacts: .searching, granted: .matched(AddMembersPeople.contacts))
        groups.holdNextLookup()
        let now = AddMembersPeople.now
        let model = AddMembersModel(
            conversationID: "group",
            groupName: "Tenants Union",
            memberCount: 248,
            groups: groups,
            now: { now },
            calendar: AddMembersPeople.utc
        )

        let loading = Task { await model.load() }
        await groups.lookupArrived()
        model.toggle("mara")
        await model.confirm()?.value
        model.addMore()
        groups.releaseLookup()
        await loading.value
        model.tab = .contacts

        XCTAssertEqual(model.rows.first { $0.id == "mara" }?.isMember, true, "the slow lookup undid the add")
        model.toggle("mara")
        XCTAssertFalse(model.isSelected("mara"), "a person just added could be picked again")
    }

    func testASpentLookupBudgetSaysSoAndOffersNoTryAgain() async {
        let groups = ScriptedAddGroups(contacts: .searching, granted: .rateLimited)
        let (model, _) = await makeModel(groups)
        model.tab = .contacts

        XCTAssertTrue(model.showsFindContacts)
        XCTAssertEqual(
            AddMembersPresenter.findContactsText(model.contacts),
            "msgr has looked up many numbers today. Try again later."
        )
        await model.continueWithContacts()
        XCTAssertEqual(groups.lookups, 1, "a lookup that cannot succeed until later was retried")
    }

    func testAFailedContactsLookupOffersTryAgain() async {
        let groups = ScriptedAddGroups(contacts: .unavailable, granted: .matched(AddMembersPeople.contacts))
        let (model, _) = await makeModel(groups)
        model.tab = .contacts

        XCTAssertTrue(model.showsFindContacts)
        XCTAssertEqual(AddMembersPresenter.findContactsText(model.contacts), AddMembersPresenter.contactsUnavailable)
        XCTAssertNotEqual(model.contacts, .limitedNoMatches, "a failed lookup read as no matches")
        await model.continueWithContacts()
        XCTAssertEqual(groups.calls.filter { $0 == "contacts" }.count, 1, "Try again did not look up again")
        XCTAssertFalse(model.showsFindContacts)
        XCTAssertEqual(model.rows.count, 4)
    }

    func testConfirmIsOneAddForTheWholeSelectionThenTheDoneState() async {
        let (model, groups) = await makeModel()
        model.toggle("mara")
        model.toggle("jonas")
        model.requestAdd()

        await model.confirm()?.value

        XCTAssertEqual(groups.calls.filter { $0.hasPrefix("add") }, ["add mara,jonas group"])
        XCTAssertEqual(model.added, ["Mara Okafor", "Jonas Reyes"])
        XCTAssertEqual(AddMembersPresenter.doneTitle(count: 2), "2 people added")
        XCTAssertEqual(
            AddMembersPresenter.doneBody(names: ["Mara Okafor", "Jonas Reyes"]),
            "The group now shows \"You added Mara and Jonas\"."
        )
        XCTAssertNil(model.failure)

        model.addMore()
        XCTAssertNil(model.added)
        XCTAssertEqual(model.selection, [])
    }

    func testA403ShowsOnlyAdminsCopyAndKeepsTheSelection() async {
        let groups = ScriptedAddGroups()
        groups.failAdd(with: GroupActionError.notAllowed)
        let (model, _) = await makeModel(groups)
        model.toggle("mara")
        model.toggle("jonas")

        await model.confirm()?.value

        XCTAssertEqual(model.failure, .notAllowed)
        XCTAssertEqual(model.failureText, "Only admins can add members now")
        XCTAssertEqual(model.selection, ["mara", "jonas"], "a 403 dropped the selection")
        XCTAssertNil(model.added)
    }

    func testAnOfflineFailureKeepsTheSelectionAndRetrySucceeds() async {
        let groups = ScriptedAddGroups()
        groups.failAdd(with: GroupActionError.failed)
        let (model, _) = await makeModel(groups)
        model.toggle("mara")

        await model.confirm()?.value
        XCTAssertEqual(model.failure, .failed)
        XCTAssertEqual(model.failureText, AddMembersPresenter.failed)
        XCTAssertNotEqual(model.failureText, AddMembersPresenter.notAllowed, "offline read as a 403")
        XCTAssertEqual(model.selection, ["mara"])

        await model.confirm()?.value
        XCTAssertNil(model.failure)
        XCTAssertEqual(model.added, ["Mara Okafor"])
        XCTAssertEqual(groups.calls.filter { $0.hasPrefix("add") }.count, 2)
    }

    func testContactsArePromptedForOnlyFromContinue() async {
        let groups = ScriptedAddGroups(contacts: .notDetermined, granted: .matched(AddMembersPeople.contacts))
        let (model, _) = await makeModel(groups)
        model.tab = .contacts

        XCTAssertTrue(model.showsFindContacts)
        XCTAssertFalse(groups.calls.contains("contacts"), "opening the screen prompted for Contacts")
        await model.continueWithContacts()
        XCTAssertEqual(groups.calls.filter { $0 == "contacts" }.count, 1)
        XCTAssertFalse(model.showsFindContacts)
        XCTAssertEqual(model.rows.count, 4)
    }

    func testDeniedContactsShowFindContactsWithSettings() async {
        let (model, groups) = await makeModel(ScriptedAddGroups(contacts: .denied, granted: .denied))
        model.tab = .contacts

        XCTAssertTrue(model.showsFindContacts)
        XCTAssertEqual(AddMembersPresenter.findContactsText(model.contacts), AddMembersPresenter.contactsDenied)
        XCTAssertNil(model.emptyText)
        await model.continueWithContacts()
        XCTAssertFalse(groups.calls.contains("contacts"), "a denied permission was asked again")
        await model.openSettings().value
        XCTAssertTrue(groups.calls.contains("settings"))
    }
}
