import Foundation

public extension StoryViewerModel {
    /// One row of the snapshotted tab order. MSGR-23.24-IOS: `picture` is the poster's profile-picture JPEG, or nil
    /// when the header tile draws the initials. Only the own row carries one (`StoriesModel.openOwnViewer`): a
    /// received row's `StoryListRow` holds no avatar, so its tile keeps the initials.
    struct Row: Equatable, Sendable {
        public let id: String
        public let name: String
        public let initials: String
        public let tintIndex: Int
        public let picture: Data?

        public init(id: String, name: String, initials: String, tintIndex: Int, picture: Data? = nil) {
            self.id = id
            self.name = name
            self.initials = initials
            self.tintIndex = tintIndex
            self.picture = picture
        }
    }
}
