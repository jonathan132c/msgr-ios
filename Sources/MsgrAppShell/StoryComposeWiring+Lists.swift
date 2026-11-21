import Foundation
import MsgrStorage
import MsgrStoriesFeature

/// MSGR-23.16-IOS: the custom-list editor's people and Save, behind the data-only `StoryComposeSeams`. The editor gets
/// opaque handles only — minted per aci in memory, the MSGR-6.5-IOS `AddMemberHandles` pattern — and handles are
/// resolved back to acis only here, when a list is saved through `StoryListStore.createList` (the one producer of the
/// `storyLists` stored format). A handle this composer never offered refuses the save; nothing is stored. Nothing logs.
actor StoryListPeople {
    private let makeLists: @Sendable () throws -> StoryListStore
    private let ownAci: String
    private var byAci: [String: String] = [:]
    private var byHandle: [String: String] = [:]

    init(ownAci: String, makeLists: @escaping @Sendable () throws -> StoryListStore) {
        self.ownAci = ownAci
        self.makeLists = makeLists
    }

    /// The people a list can hold (accepted, unblocked direct chats), each with its opaque handle.
    func people() throws -> [StoryListPerson] {
        try makeLists().peers(excludingAci: ownAci).map { peer in
            StoryListPerson(id: handle(for: peer.aci), name: peer.name)
        }
    }

    /// Stores `name` holding the people behind `handles`.
    func createList(name: String, handles: [String]) throws -> StoryListAudience {
        let acis = try handles.map { handle in
            guard let aci = byHandle[handle] else { throw StoryPostFailure.unavailable }
            return aci
        }
        return try makeLists().createList(name: name, acis: acis)
    }

    private func handle(for aci: String) -> String {
        if let existing = byAci[aci] {
            return existing
        }
        let minted = UUID().uuidString.lowercased()
        byAci[aci] = minted
        byHandle[minted] = aci
        return minted
    }
}
