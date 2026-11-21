import Foundation
import MsgrStorage
import Observation

/// The New custom list editor (MSGR-23.16-IOS): a name field and a multi-select list of people — the MSGR-6.5-IOS
/// people picker's interaction (one selection, opaque handles, nothing reaches the network) over the story composer's
/// data-only seams, since this module cannot import the conversation feature's group-bound picker.
///
/// Invariants: Save is possible only with a non-blank name, at least one person picked and no save in flight; a failed
/// save keeps the name and the picks and says "Couldn't save this list."; only `StoryComposeSeams.createList` stores a
/// list, and only a successful save hands it to `onSaved`.
@MainActor
@Observable
public final class StoryListEditorModel: Identifiable {
    public nonisolated let id = UUID()
    public var name = ""
    public private(set) var people: [StoryListPerson] = []
    /// The picked people's handles.
    public private(set) var selected: Set<String> = []
    public private(set) var isLoading = true
    public private(set) var isSaving = false
    public private(set) var saveFailed = false
    @ObservationIgnored private let seams: StoryComposeSeams
    @ObservationIgnored private let onSaved: @MainActor (StoryListAudience) async -> Void

    public init(seams: StoryComposeSeams, onSaved: @escaping @MainActor (StoryListAudience) async -> Void) {
        self.seams = seams
        self.onSaved = onSaved
    }

    public var canSave: Bool {
        !isSaving && !selected.isEmpty && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Reads the people a list can hold through `StoryComposeSeams.listPeople`; an unreadable store offers none.
    public func load() async {
        people = await (try? seams.listPeople()) ?? []
        selected.formIntersection(people.map(\.id))
        isLoading = false
    }

    /// Picks or unpicks one offered person (an unknown handle is ignored).
    public func toggle(_ personID: String) {
        guard people.contains(where: { $0.id == personID }) else { return }
        if selected.contains(personID) {
            selected.remove(personID)
        } else {
            selected.insert(personID)
        }
    }

    /// Stores the list (trimmed name, the picks in the offered order) and hands it to `onSaved`.
    public func save() async {
        guard canSave else { return }
        isSaving = true
        saveFailed = false
        let picks = people.map(\.id).filter { selected.contains($0) }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let created = try await seams.createList(trimmed, picks)
            isSaving = false
            await onSaved(created)
        } catch {
            isSaving = false
            saveFailed = true
        }
    }
}
