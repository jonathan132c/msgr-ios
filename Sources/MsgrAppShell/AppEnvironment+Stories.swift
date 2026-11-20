import Foundation
import MsgrCore
import MsgrStorage
import MsgrStoriesFeature

extension AppEnvironment {
    /// A single clock is used by fixture seeding, launch purge, list rendering, receipt, and the expiry timer.
    static func storyNow() -> Int64 {
        #if DEBUG
            if UITestLaunchMode.storiesRequested {
                return StoriesFixture.now
            }
        #endif
        return Int64(Date().timeIntervalSince1970 * 1000)
    }

    @MainActor
    func makeStories() -> StoriesModel {
        let database = database
        let files = attachmentFiles
        return StoriesModel(makeStore: {
            try StoryStore(database: database.database(), attachmentFiles: files, now: Self.storyNow)
        }, now: Self.storyNow, loadOwnInitials: {
            #if DEBUG
                if UITestLaunchMode.storiesRequested {
                    return "RO"
                }
            #endif
            guard let profile = try? ProfileStore(database: database.database()).localProfile(),
                  let name = profile.name else { return nil }
            return AvatarMonogram.initials(for: name)
        }, observe: { store in
            #if DEBUG
                if UITestLaunchMode.storiesState != nil {
                    return UITestStoriesSource.shared.updates(store)
                }
            #endif
            return store.updates()
        })
    }

    @MainActor
    func makeStoryExpiryJob(stories: StoriesModel? = nil) -> StoryExpiryJob {
        let database = database
        let files = attachmentFiles
        return StoryExpiryJob(makeStore: {
            try StoryStore(database: database.database(), attachmentFiles: files, now: Self.storyNow)
        }, now: Self.storyNow, onSweep: { [weak stories] in stories?.refreshTime() })
    }
}
