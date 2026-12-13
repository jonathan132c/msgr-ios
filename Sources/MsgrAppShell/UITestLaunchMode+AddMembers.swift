#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrStorage

    /// DEBUG builds only: Add members' UI-test launch (MSGR-6.5-IOS) on top of `-msgr-ui-test-chats group`. Compiled
    /// out of Release; a UI-test launch never reaches a server, so the add itself is `FixtureGroupManaging`'s scripted
    /// one, while Recent chats is read from the seeded throwaway store by the same
    /// `ConversationStore.recentDirectPeers`
    /// the live seam uses.
    ///
    /// - `-msgr-ui-test-add-members members|admins`: the group's `addMembers` permission (and seeds the artboard's 1:1
    ///   chats: Mara, Dad, Jonas, Priya — already in the group — Sofia, and a blocked chat that must never show).
    /// - `-msgr-ui-test-group-role admin|member`: this account's role (default admin); MSGR-33.4-IOS: also honoured
    ///   without `-msgr-ui-test-add-members`, so Group info's admin-only Disband group row can be checked both ways.
    /// - `-msgr-ui-test-group-disband-hold <seconds>` (MSGR-11.232-IOS): Disband group stays in flight that long before
    ///   it succeeds, so Group info can be checked while the disband runs (default: it succeeds at once).
    /// - `-msgr-ui-test-add-outcome success|forbidden|offline`: how Add to group ends (default success).
    /// - `-msgr-ui-test-contacts fixture|denied` (MSGR-2.9-IOS's argument): Contacts starts not determined and Continue
    ///   grants the artboard's contacts, or is denied; without it the contacts are already matched.
    extension UITestLaunchMode {
        static let addMembersArgument = "-msgr-ui-test-add-members"
        static let groupRoleArgument = "-msgr-ui-test-group-role"
        static let addOutcomeArgument = "-msgr-ui-test-add-outcome"
        static let disbandHoldArgument = "-msgr-ui-test-group-disband-hold"

        /// The `addMembers` permission the launch asks for, or nil (no Add members launch).
        static func addMembersPermission(arguments: [String] = ProcessInfo.processInfo.arguments) -> GroupAccess? {
            value(addMembersArgument, arguments).flatMap(GroupAccess.init(rawValue:))
        }

        /// The group seam of a non-conversation fixture: none outside `group`; the in-memory artboard group there.
        static func groupManaging(_ fixture: ChatsFixture?, database: LaunchDatabase) -> any GroupManaging {
            fixture == .group ? groupManaging(database: database) : NoopGroupManaging()
        }

        /// A non-conversation fixture's clock: the group fixture's own "now" for an Add members launch (so "Messaged
        /// today" never races midnight), the real clock otherwise.
        static func groupClock(
            _ fixture: ChatsFixture?,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> (now: @Sendable () -> Date, calendar: Calendar) {
            guard fixture == .group, addMembersPermission(arguments: arguments) != nil else {
                return ({ Date() }, .autoupdatingCurrent)
            }
            let now = addMembersNow()
            return ({ now }, fixtureCalendar)
        }

        /// The group fixture's seam: the artboard group with the launch's permission and role, Add members scripted.
        static func groupManaging(
            database: LaunchDatabase,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> FixtureGroupManaging {
            var info = GroupInfoFixture.info
            // MSGR-33.7-IOS: `-msgr-ui-test-screenshot-warning` reads the roster from the seeded store.
            if let members = screenshotWarningMembers(database: database, arguments: arguments) {
                info.members = members
            }
            info.isAdmin = value(groupRoleArgument, arguments) != "member"
            let disbandHold = value(disbandHoldArgument, arguments).flatMap(Int.init).map { Duration.seconds($0) }
            guard let permission = addMembersPermission(arguments: arguments) else {
                return FixtureGroupManaging(info: info, disbandHold: disbandHold)
            }
            info.permissions.addMembers = permission
            let contacts: AddMemberContacts = switch value(contactsArgument, arguments) {
            case "fixture": .notDetermined
            case "denied": .denied
            default: .matched(AddMembersFixture.artboardContacts)
            }
            let timestamp = Int64((addMembersNow().timeIntervalSince1970 * 1000).rounded())
            let fixture = AddMembersFixture(
                recents: { try recentCandidates(database: database) },
                contacts: contacts,
                outcome: value(addOutcomeArgument, arguments).flatMap(AddMembersFixture.Outcome.init(rawValue:))
                    ?? .success,
                recordAdded: { text in
                    try GroupStore(database: database.database())
                        .insertSystemRow(groupID: GroupInfoFixture.groupID, text: text, timestamp: timestamp)
                }
            )
            return FixtureGroupManaging(info: info, addMembers: fixture, disbandHold: disbandHold)
        }

        /// The Add members launch's clock: the group fixture's own "now", so "Messaged today" never races midnight.
        static func addMembersNow() -> Date {
            ConversationFixture.artboardNow(calendar: fixtureCalendar)
        }

        /// Seeds the artboard's 1:1 chats when the launch asks for Add members.
        static func seedAddMembersPeople(into database: MsgrDatabase, arguments: [String]) throws(MsgrStorageError) {
            guard chatsFixture(arguments: arguments) == .group, addMembersPermission(arguments: arguments) != nil
            else { return }
            try AddMembersFixture.seedPeople(
                conversations: ConversationStore(database: database),
                now: addMembersNow(),
                calendar: fixtureCalendar
            )
        }

        /// Recent chats from the seeded store, each person's handle being their conversation id.
        private static func recentCandidates(database: LaunchDatabase) throws -> [AddMemberCandidate] {
            try ConversationStore(database: database.database())
                .recentDirectPeers(excludingAci: GroupInfoFixture.ownAci)
                .map { peer in
                    AddMemberCandidate(
                        id: peer.conversationID,
                        name: peer.title ?? ConversationPresenter.unknownName,
                        lastMessagedAt: peer.lastMessageAt
                    )
                }
        }

        private static func value(_ argument: String, _ arguments: [String]) -> String? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return nil
            }
            return arguments[index + 1]
        }
    }
#endif
