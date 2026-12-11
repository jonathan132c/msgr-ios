import Foundation
import MsgrStorage

// MARK: - Reorder failures (MSGR-11.50-IOS)

/// Kept outside the class body so the model stays within SwiftLint's type_body_length (moved out of
/// ChatListModel.swift, unchanged, for its file length when MSGR-22.4-IOS added typing).
public extension ChatListModel {
    /// Moves one folder up (`by: -1`) or down (`by: 1`): the reorder handle's accessibility actions (MSGR-4.18-IOS),
    /// for anyone who cannot drag. A move past either end does nothing. (Moved here, unchanged, from
    /// ChatListModel.swift for its type_body_length when MSGR-32.12-IOS added the sidebar counts.)
    func moveFolder(id: String, by step: Int) throws(MsgrStorageError) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let target = index + step
        guard folders.indices.contains(target), target != index else { return }
        try moveFolders(fromOffsets: IndexSet(integer: index), toOffset: step > 0 ? target + 1 : target)
    }

    /// The Chat folders screen's drag (`onMove`): `moveFolders`, with a refusal (a stale folder list, bad offsets, an
    /// unopenable store) recorded in `folderReorderFailed` for the screen to show rather than swallowed. Nothing is
    /// written and `folders` is unchanged when it fails.
    func attemptMoveFolders(fromOffsets source: IndexSet, toOffset destination: Int) {
        recordReorder { () throws(MsgrStorageError) in
            try moveFolders(fromOffsets: source, toOffset: destination)
        }
    }

    /// The reorder handle's Move up / Move down actions: `moveFolder`, recording a refusal like `attemptMoveFolders`.
    func attemptMoveFolder(id: String, by step: Int) {
        recordReorder { () throws(MsgrStorageError) in
            try moveFolder(id: id, by: step)
        }
    }

    /// Hides the reorder failure (the screen went away).
    func dismissFolderReorderFailure() {
        folderReorderFailed = false
    }

    private func recordReorder(_ move: () throws(MsgrStorageError) -> Void) {
        do throws(MsgrStorageError) {
            try move()
            folderReorderFailed = false
        } catch {
            folderReorderFailed = true
        }
    }
}
