import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage
import MsgrStoriesFeature
import SwiftUI

extension AppEnvironment {
    /// A single clock is used by fixture seeding, launch purge, list rendering, receipt, and the expiry timer.
    /// The story viewer's timer, expiry re-check and subtitle ages read it too (MSGR-23.12-IOS); a UI test steps it
    /// through `UITestStoryClock`.
    static func storyNow() -> Int64 {
        #if DEBUG
            if UITestLaunchMode.storiesRequested {
                return StoriesFixture.now + UITestStoryClock.elapsed
            }
        #endif
        return Int64(Date().timeIntervalSince1970 * 1000)
    }

    /// MSGR-23.24-IOS: the account's profile-picture JPEG for the own story viewer's tile — what Settings saved into
    /// `local_profile.avatar` — or nil with no profile row, no picture or an unreadable store (the tile then draws the
    /// initials). The shell reads it so `MsgrStoriesFeature` never touches `ProfileStore`.
    static func ownStoryAvatar(in database: LaunchDatabase) -> Data? {
        try? ProfileStore(database: database.database()).localProfile()?.avatar
    }

    /// The Stories tab, its viewer and its story composer (MSGR-23.14-IOS; photo / video, MSGR-23.9-IOS); `credential`
    /// authenticates the viewer's photo / video downloads, its replies and the composer's posts and uploads. A DEBUG
    /// UI-test launch with `-msgr-ui-test-story-media` replaces the composer's PhotosPicker (`UITestStoryPickedMedia`).
    @MainActor
    func makeStories(credential: DeviceCredential? = nil) -> StoriesModel {
        let database = database
        let files = attachmentFiles
        let stories = StoriesModel(
            makeStore: {
                try StoryStore(database: database.database(), attachmentFiles: files, now: Self.storyNow)
            },
            now: Self.storyNow,
            loadOwnInitials: {
                #if DEBUG
                    if UITestLaunchMode.storiesRequested {
                        return "RO"
                    }
                #endif
                guard let profile = try? ProfileStore(database: database.database()).localProfile(),
                      let name = profile.name else { return nil }
                return AvatarMonogram.initials(for: name)
            },
            loadOwnAvatar: {
                #if DEBUG
                    if UITestLaunchMode.storiesRequested {
                        return UITestStoryOwnAvatar.picture()
                    }
                #endif
                return Self.ownStoryAvatar(in: database)
            },
            observe: { store in
                #if DEBUG
                    if UITestLaunchMode.storiesState != nil {
                        return UITestStoriesSource.shared.updates(store)
                    }
                #endif
                return store.updates()
            },
            viewerSeams: makeStoryViewerSeams(credential: credential),
            composerSeams: makeStoryComposeSeams(credential: credential)
        )
        #if DEBUG
            if UITestLaunchMode.storiesRequested {
                stories.viewerAccessory = { AnyView(UITestStoryViewerProbe(model: $0)) }
            }
            stories.composerMediaSource = UITestStoryPickedMedia.source(mode: UITestStoryPickedMedia.mode())
        #endif
        return stories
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
