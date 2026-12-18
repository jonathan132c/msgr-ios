import Foundation
import MsgrStorage

public extension StoryViewerModel {
    /// The current row, with its screenshot flag as of the store's latest emission (MSGR-11.277-IOS).
    var row: Row? {
        guard rows.indices.contains(rowIndex) else { return nil }
        let snapshot = rows[rowIndex]
        guard let live = liveScreenshotsAllowed[snapshot.id] else { return snapshot }
        return snapshot.withScreenshotsAllowed(live)
    }

    /// Applies the Stories list's latest flags to the rows this viewer already holds: unknown ids are ignored and the
    /// own row (`StoryStore.ownRowID`) is never flagged. `rows` stays the open-time order snapshot: nothing
    /// reorders or reloads, only the header dot follows the store.
    internal func applyScreenshotFlags(_ flags: [String: Bool]) {
        var applied: [String: Bool] = [:]
        for snapshot in rows where snapshot.id != StoryStore.ownRowID {
            if let allowed = flags[snapshot.id] {
                applied[snapshot.id] = allowed
            }
        }
        if applied != liveScreenshotsAllowed {
            liveScreenshotsAllowed = applied
        }
    }

    /// One row of the snapshotted tab order. MSGR-23.24-IOS: `picture` is the poster's profile-picture JPEG, or nil
    /// when the header tile draws the initials. Only the own row carries one (`StoriesModel.openOwnViewer`): a
    /// received row's `StoryListRow` holds no avatar, so its tile keeps the initials.
    struct Row: Equatable, Sendable {
        public let id: String
        public let name: String
        public let initials: String
        public let tintIndex: Int
        public let picture: Data?
        /// MSGR-33.7-IOS: the poster allows screenshots (a direct row's stored flag); the header tile draws the
        /// warning dot. False for a group row and the own row. Snapshotted at open, then kept live by
        /// `StoryViewerModel.applyScreenshotFlags` (MSGR-11.277-IOS), which never changes the row order.
        public let screenshotsAllowed: Bool

        public init(
            id: String,
            name: String,
            initials: String,
            tintIndex: Int,
            picture: Data? = nil,
            screenshotsAllowed: Bool = false
        ) {
            self.screenshotsAllowed = screenshotsAllowed
            self.id = id
            self.name = name
            self.initials = initials
            self.tintIndex = tintIndex
            self.picture = picture
        }

        /// This row with only its screenshot flag replaced.
        func withScreenshotsAllowed(_ allowed: Bool) -> Row {
            Row(
                id: id, name: name, initials: initials, tintIndex: tintIndex, picture: picture,
                screenshotsAllowed: allowed
            )
        }
    }
}
