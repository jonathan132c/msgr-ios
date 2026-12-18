#if DEBUG
    import Foundation
    import MsgrStorage

    /// DEBUG builds only: the Add members artboard (design/msgr/AddMembers.dc.html, MSGR-6.5-IOS) as scripted data for
    /// `FixtureGroupManaging` — the people of Recent chats and Contacts (each person under one handle in both lists;
    /// Priya Lal already in the group), what Find contacts' Continue grants, the add's scripted outcome and where a
    /// successful add writes its system row. A UI-test launch never reaches a server, so this is the whole add there.
    public struct AddMembersFixture: Sendable {
        /// How the scripted add ends.
        public enum Outcome: String, Sendable {
            case success
            /// A 403: "Only admins can add members now".
            case forbidden
            /// Offline: Retry.
            case offline
        }

        public static let maraID = "add-mara"
        public static let dadID = "add-dad"
        public static let jonasID = "add-jonas"
        public static let priyaID = "add-priya"
        public static let sofiaID = "add-sofia"

        /// One seeded 1:1 chat: its handle (the conversation id), the person's name and the last message's time.
        public struct Person: Sendable {
            public let id: String
            public let name: String
            public let at: Date
        }

        /// The artboard's Recent chats, newest first, relative to `now`: Mara and Dad today, Jonas yesterday, Priya two
        /// days ago, Sofia eight days ago.
        public static func artboardRecents(now: Date, calendar: Calendar) -> [Person] {
            let today = calendar.startOfDay(for: now)
            func day(_ offset: Int, hour: Int) -> Date {
                let date = calendar.date(byAdding: .day, value: offset, to: today) ?? today
                return calendar.date(byAdding: .hour, value: hour, to: date) ?? date
            }
            return [
                Person(id: maraID, name: "Mara Okafor", at: min(now, day(0, hour: 9))),
                Person(id: dadID, name: "Dad", at: min(now, day(0, hour: 8))),
                Person(id: jonasID, name: "Jonas Reyes", at: day(-1, hour: 18)),
                Person(id: priyaID, name: "Priya Lal", at: day(-2, hour: 12)),
                Person(id: sofiaID, name: "Sofia Okafor", at: day(-8, hour: 12)),
            ]
        }

        /// The artboard's Contacts: Amir, Bea, Chen, plus Jonas, Mara and Priya under their Recent chats handles.
        public static let artboardContacts: [AddMemberCandidate] = [
            AddMemberCandidate(id: "add-amir", name: "Amir Nasser"),
            AddMemberCandidate(id: "add-bea", name: "Bea Hart"),
            AddMemberCandidate(id: "add-chen", name: "Chen Kao"),
            AddMemberCandidate(id: jonasID, name: "Jonas Reyes"),
            AddMemberCandidate(id: maraID, name: "Mara Okafor"),
            AddMemberCandidate(id: priyaID, name: "Priya Lal"),
        ]

        /// Writes the artboard's Recent chats as accepted 1:1 conversations (ids = the handles, one message each at its
        /// `artboardRecents` time), plus a BLOCKED chat messaged after all of them that Recent chats must never list.
        public static func seedPeople(
            conversations: ConversationStore,
            now: Date,
            calendar: Calendar
        ) throws(MsgrStorageError) {
            let people = artboardRecents(now: now, calendar: calendar)
            for (index, person) in people.enumerated() {
                try conversations.insertConversation(NewConversation(
                    id: person.id,
                    kind: .direct,
                    title: person.name,
                    recipientAci: String(format: "00000000-0000-4000-8000-0000000006%02d", index),
                    timerSeconds: 0
                ))
                try conversations.insertMessage(NewMessage(
                    id: "\(person.id)-last",
                    conversationID: person.id,
                    timestamp: Int64((person.at.timeIntervalSince1970 * 1000).rounded()),
                    body: "Hi"
                ))
            }
            try conversations.insertConversation(NewConversation(
                id: blockedID,
                kind: .direct,
                title: "Blocked Person",
                recipientAci: "00000000-0000-4000-8000-000000000699",
                timerSeconds: 0
            ))
            try conversations.insertMessage(NewMessage(
                id: "\(blockedID)-last",
                conversationID: blockedID,
                timestamp: Int64((now.timeIntervalSince1970 * 1000).rounded()),
                body: "Hi"
            ))
            try conversations.setBlocked(true, conversationID: blockedID)
        }

        /// The blocked chat `seedPeople` writes: never offered.
        public static let blockedID = "add-blocked"

        /// Recent chats (the shell's UI-test launch reads them from the seeded store); `isMember` is applied after.
        public var recents: @Sendable () throws -> [AddMemberCandidate]
        /// The Contacts tab before Find contacts.
        public var contacts: AddMemberContacts
        /// What Find contacts' Continue grants.
        public var grantedContacts: AddMemberContacts
        public var outcome: Outcome
        /// Handles already in the group.
        public var memberIDs: Set<String>
        /// Writes the group's "You added …" row after a successful add.
        public var recordAdded: @Sendable (String) throws -> Void

        public init(
            recents: @escaping @Sendable () throws -> [AddMemberCandidate] = {
                let calendar = Calendar(identifier: .gregorian)
                let now = Date()
                return AddMembersFixture.artboardRecents(now: now, calendar: calendar).map {
                    AddMemberCandidate(
                        id: $0.id,
                        name: $0.name,
                        lastMessagedAt: Int64(($0.at.timeIntervalSince1970 * 1000).rounded())
                    )
                }
            },
            contacts: AddMemberContacts = .matched(AddMembersFixture.artboardContacts),
            grantedContacts: AddMemberContacts = .matched(AddMembersFixture.artboardContacts),
            outcome: Outcome = .success,
            memberIDs: Set<String> = [AddMembersFixture.priyaID],
            recordAdded: @escaping @Sendable (String) throws -> Void = { _ in }
        ) {
            self.recents = recents
            self.contacts = contacts
            self.grantedContacts = grantedContacts
            self.outcome = outcome
            self.memberIDs = memberIDs
            self.recordAdded = recordAdded
        }
    }

    /// Add members over the scripted fixture.
    public extension FixtureGroupManaging {
        func addMemberCandidates(conversationID _: String) async throws -> AddMemberCandidates {
            try AddMemberCandidates(
                recents: addFixture.recents().map { flagged($0) },
                contacts: flagged(grantedContacts ?? addFixture.contacts)
            )
        }

        func requestContactsAccess(conversationID _: String) async -> AddMemberContacts {
            if grantedContacts == nil, addFixture.contacts == .notDetermined {
                grantedContacts = addFixture.grantedContacts
            }
            return flagged(grantedContacts ?? addFixture.contacts)
        }

        func openContactsSettings() async {}

        func addMembers(_ memberIDs: [String], conversationID _: String) async throws -> [String] {
            switch addFixture.outcome {
            case .forbidden: throw GroupActionError.notAllowed
            case .offline: throw GroupActionError.failed
            case .success: break
            }
            let candidates = try await addMemberCandidates(conversationID: "")
            var known: [String: String] = [:]
            for person in candidates.recents + Self.people(candidates.contacts) where known[person.id] == nil {
                known[person.id] = person.name
            }
            let names = memberIDs.map { known[$0] ?? ConversationPresenter.unknownName }
            addedIDs.formUnion(memberIDs)
            info.memberCount += memberIDs.count
            try addFixture.recordAdded(AddMembersPresenter.systemRow(names: names))
            return names
        }

        private func flagged(_ candidate: AddMemberCandidate) -> AddMemberCandidate {
            AddMemberCandidate(
                id: candidate.id,
                name: candidate.name,
                username: candidate.username,
                lastMessagedAt: candidate.lastMessagedAt,
                isMember: addFixture.memberIDs.contains(candidate.id) || addedIDs.contains(candidate.id),
                screenshotsAllowed: candidate.screenshotsAllowed
            )
        }

        private func flagged(_ contacts: AddMemberContacts) -> AddMemberContacts {
            if case let .matched(found) = contacts {
                return .matched(found.map { flagged($0) })
            }
            return contacts
        }

        private static func people(_ contacts: AddMemberContacts) -> [AddMemberCandidate] {
            if case let .matched(found) = contacts {
                return found
            }
            return []
        }
    }
#endif
