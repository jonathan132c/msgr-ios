import Foundation
import MsgrStorage

/// MSGR-23.16-IOS: the Send to card's custom lists. Lists are read ONLY through `StoryComposeSeams.lists`, created
/// ONLY through the New custom list editor (`StoryListEditorModel`, saving through `StoryComposeSeams.createList`).
public extension StoryComposerModel {
    /// Reads the stored custom lists; an unreadable store lists none (My story stays available). A selected list that
    /// is no longer stored falls back to My story (the group rule).
    func loadLists() async {
        let loaded = await (try? seams.lists()) ?? []
        lists = loaded
        if case let .list(id) = audience, !loaded.contains(where: { $0.id == id }) {
            audience = .myStory
        }
    }

    /// New custom list: opens the editor (name field + people picker) over the same seams.
    func beginNewList() {
        guard listEditor == nil, !isPosting else { return }
        listEditor = StoryListEditorModel(seams: seams) { [weak self] created in
            await self?.listCreated(created)
        }
    }

    /// The editor saved `created`: re-read the stored lists, select the new one and close the editor.
    internal func listCreated(_ created: StoryListAudience) async {
        await loadLists()
        if !lists.contains(where: { $0.id == created.id }) {
            lists.append(created)
        }
        audience = .list(id: created.id)
        listEditor = nil
    }

    /// Cancel in the editor: nothing is stored and the selection is unchanged.
    func cancelNewList() {
        listEditor = nil
    }
}
