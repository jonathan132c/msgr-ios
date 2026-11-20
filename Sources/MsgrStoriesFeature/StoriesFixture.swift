#if DEBUG
    import Foundation
    import MsgrCore
    import MsgrStorage

    /// The exact Stories.dc.html rows. All ages, expiry and receipt use this same injected clock.
    public enum StoriesFixture {
        public static let now: Int64 = 1_767_312_000_000
        public static let mara = "00000000-0000-4000-8000-000000000011"
        public static let group = "5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"

        public static func seed(into database: MsgrDatabase) throws(MsgrStorageError) {
            let conversations = ConversationStore(database: database)
            let stories = StoryStore(database: database, now: { now })
            let people = [
                Person(aci: mara, name: "Mara Okafor", tint: 0, ages: [2 * 3_600_000, 3 * 3_600_000, 86_340_000]),
                Person(
                    aci: "00000000-0000-4000-8000-000000000012",
                    name: "Jonas Reyes",
                    tint: 4,
                    ages: [7 * 3_600_000]
                ),
                Person(
                    aci: "00000000-0000-4000-8000-000000000013", name: "Dad", tint: 3, ages: [9 * 3_600_000],
                    viewed: true
                ),
                Person(
                    aci: "00000000-0000-4000-8000-000000000014", name: "Priya Lal", tint: 1,
                    ages: [20 * 3_600_000, 21 * 3_600_000], viewed: true
                ),
            ]
            for person in people {
                try conversations.insertConversation(NewConversation(
                    id: handle(person.name, tint: person.tint), kind: .direct, title: person.name,
                    recipientAci: person.aci
                ))
                for age in person.ages {
                    try insert(into: stories, author: person.aci, age: age, viewed: person.viewed)
                }
            }
            let author = "00000000-0000-4000-8000-000000000015"
            _ = try GroupStore(database: database).save(GroupRecord(
                id: group, key: nil, revision: 1, name: "Tenants Union",
                members: [GroupMember(aci: author, role: .member)]
            ), conversationID: handle("Tenants Union", tint: 2))
            try insert(into: stories, author: author, age: 4 * 3_600_000, groupId: group)
        }

        /// One seeded direct author: their stories' ages before `now`, all viewed or all unviewed.
        private struct Person {
            let aci: String
            let name: String
            let tint: Int
            let ages: [Int64]
            var viewed = false
        }

        private static func insert(
            into stories: StoryStore, author: String, age: Int64, viewed: Bool = false, groupId: String? = nil
        ) throws(MsgrStorageError) {
            let timestamp = now - age
            let reason = try stories.receive(
                NewStory(
                    timestamp: timestamp,
                    groupId: groupId,
                    body: "fixture",
                    background: "#3E6B14",
                    font: "display"
                ),
                authorAci: author,
                guid: UUID().uuidString,
                receivedAt: now
            )
            guard reason == nil else { throw .writeFailed }
            if viewed {
                try stories.markViewed(authorAci: author, timestamp: timestamp)
            }
        }

        /// Opaque local handles chosen to produce the artboard's existing avatar tint palette.
        private static func handle(_ name: String, tint: Int) -> String {
            for suffix in 0 ..< 1000 {
                let id = "stories-fixture-\(name)-\(suffix)"
                if AvatarMonogram.tintIndex(for: id, count: 5) == tint {
                    return id
                }
            }
            preconditionFailure("fixture tint has no handle")
        }
    }
#endif
