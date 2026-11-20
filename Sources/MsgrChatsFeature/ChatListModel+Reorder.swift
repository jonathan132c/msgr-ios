import Foundation
import MsgrStorage

// MARK: - Reorder failures (MSGR-11.50-IOS)

/// Kept outside the class body so the model stays within SwiftLint's type_body_length (moved out of
/// ChatListModel.swift, unchanged, for its file length when MSGR-22.4-IOS added typing).
public extension ChatListModel {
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
