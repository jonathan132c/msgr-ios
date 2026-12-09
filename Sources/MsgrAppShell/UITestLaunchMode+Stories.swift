#if DEBUG
    import CoreGraphics
    import Foundation
    import ImageIO
    import MsgrCore
    import MsgrStorage
    import MsgrStoriesFeature
    import UniformTypeIdentifiers

    extension UITestLaunchMode {
        static var storiesRequested: Bool {
            isActive() && ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-stories")
        }

        /// MSGR-23.12-IOS: also seed `StoriesFixture.seedMedia`'s link, photo and video stories.
        static let storiesMediaArgument = "-msgr-ui-test-stories-media"

        /// MSGR-23.12-IOS: turn Block screenshots off in the throwaway store, so the viewer's colours can be sampled
        /// from a screenshot; the protection proof launches without it.
        static let storiesScreenshotsOffArgument = "-msgr-ui-test-stories-screenshots-off"

        /// `-msgr-ui-test-stories` seeds the Stories artboard (MSGR-23.3-IOS); `-msgr-ui-test-stories-media` adds
        /// Sam Ito's link, photo and video stories (MSGR-23.12-IOS).
        static func seedStories(into database: MsgrDatabase, arguments: [String]) throws(MsgrStorageError) {
            guard isActive(arguments: arguments), arguments.contains("-msgr-ui-test-stories") else { return }
            if arguments.contains(storiesMediaArgument) {
                try StoriesFixture.seedMedia(into: database)
            } else {
                try StoriesFixture.seed(into: database)
            }
            if arguments.contains(storiesScreenshotsOffArgument) {
                let store = PreferencesStore(database: database)
                var preferences = try store.read()
                preferences.blockScreenshots = false
                try store.write(preferences)
            }
        }

        static var storiesState: String? {
            let arguments = ProcessInfo.processInfo.arguments
            guard storiesRequested, let index = arguments.firstIndex(of: "-msgr-ui-test-stories-state"),
                  arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
    }

    /// DEBUG builds only (MSGR-23.14-IOS): the composer's Post in a UI-test launch, recorded instead of sent — a
    /// UI-test
    /// launch never reaches the network. `-msgr-ui-test-story-post fail` scripts every post to fail (the composer
    /// keeps its content and says "Couldn't post"); anything else, or nothing, succeeds and records the payload as
    /// `<body>|<background>|<font>|<link or none>|<audience>` for the Stories probe to show, the audience being
    /// `my-story`, `group:<group id>` (MSGR-23.15-IOS) or `list:<list id>:<aci,aci>` (MSGR-23.16-IOS). A photo / video
    /// post (MSGR-23.9-IOS) records `<photo|video>|<content type>|<duration ms or none>|<caption or none>|<audience>`.
    enum UITestStoryPosts {
        static let argument = "-msgr-ui-test-story-post"
        static let nothingPosted = "none"
        private static let lock = NSLock()
        private nonisolated(unsafe) static var last = nothingPosted

        static var lastPosted: String {
            lock.withLock { last }
        }

        static func fails(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return false
            }
            return arguments[index + 1] == "fail"
        }

        static func post(
            _ payload: StoryComposePayload,
            listRecipients: [String]? = nil,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) throws(StoryPostFailure) {
            guard !fails(arguments: arguments) else { throw .unavailable }
            let target = audience(payload.audience, listRecipients: listRecipients)
            let recorded: [String] = if let media = payload.media {
                [
                    media.kind == .photo ? "photo" : "video", media.contentType,
                    media.durationMilliseconds.map(String.init) ?? nothingPosted,
                    payload.caption ?? nothingPosted, target,
                ]
            } else {
                [payload.body, payload.background, payload.font, payload.link ?? nothingPosted, target]
            }
            lock.withLock { last = recorded.joined(separator: "|") }
        }

        /// `my-story`, `group:<id>`, or — MSGR-23.16-IOS — `list:<id>:<aci,aci>`, the acis the post would reach as
        /// resolved by the production list path (`StoryPostSender`'s stored members filtered by
        /// `MessageStore.storyAudience(limitedTo:excludingAci:)`).
        static func audience(_ audience: StoryAudience, listRecipients: [String]? = nil) -> String {
            switch audience {
            case .myStory: "my-story"
            case let .group(id): "group:\(id)"
            case let .list(id): "list:\(id):\((listRecipients ?? []).joined(separator: ","))"
            }
        }
    }

    /// DEBUG builds only (MSGR-23.9-IOS): `-msgr-ui-test-story-media photo|video|video-30|video-too-long` makes the
    /// composer's pick button pick fixture media instead of presenting the out-of-process PhotosPicker — a generated
    /// JPEG, or a placeholder movie file declared 12 s, exactly 30 s or 31 s long — so the UI tests reach every media
    /// state deterministically. Without the argument the real picker shows.
    enum UITestStoryPickedMedia {
        static let argument = "-msgr-ui-test-story-media"

        static func mode(arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
            guard UITestLaunchMode.isActive(arguments: arguments), let index = arguments.firstIndex(of: argument),
                  arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }

        /// The composer's stand-in picker for `mode`, or nil (no argument, unknown mode).
        static func source(mode: String?) -> (@MainActor (StoryComposerTab) -> StoryMedia?)? {
            let length: Int64
            switch mode {
            case "photo":
                return { _ in
                    StoryMedia(kind: .photo, content: .data(UITestFixtureMedia.photo()), contentType: "image/jpeg")
                }
            case "video": length = 12000
            case "video-30": length = StoryRules.maxVideoMilliseconds
            case "video-too-long": length = StoryRules.maxVideoMilliseconds + 1000
            default: return nil
            }
            return { _ in
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("msgr-ui-test-story-\(UUID().uuidString).mov")
                FileManager.default.createFile(atPath: url.path, contents: Data())
                return StoryMedia(
                    kind: .video, content: .file(url), contentType: "video/quicktime", durationMilliseconds: length
                )
            }
        }
    }

    /// DEBUG builds only (MSGR-23.24-IOS): `-msgr-ui-test-stories-own-avatar` gives the Stories launch's account a
    /// profile picture — a generated solid red JPEG — for the own story viewer's tile, whose pixels the UI test reads.
    /// Without the argument the account has none, so the tile draws the initials. (The UI-test store seeds no
    /// `local_profile` row; the Stories launch's initials are the same kind of stand-in, `"RO"`.)
    enum UITestStoryOwnAvatar {
        static let argument = "-msgr-ui-test-stories-own-avatar"

        /// A 96 x 96 solid red JPEG when `arguments` carry `argument`, else nil.
        static func picture(arguments: [String] = ProcessInfo.processInfo.arguments) -> Data? {
            guard arguments.contains(argument),
                  let context = CGContext(
                      data: nil,
                      width: 96,
                      height: 96,
                      bitsPerComponent: 8,
                      bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  )
            else { return nil }
            context.setFillColor(red: 0.88, green: 0.08, blue: 0.08, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
            let output = NSMutableData()
            guard let image = context.makeImage(),
                  let destination = CGImageDestinationCreateWithData(
                      output as CFMutableData,
                      UTType.jpeg.identifier as CFString,
                      1,
                      nil
                  )
            else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }
    }

    /// Explicit UI-test signals hold the first snapshot or fail a live observation; retry uses the real store.
    @MainActor
    final class UITestStoriesSource {
        static let shared = UITestStoriesSource()
        private var attempted = false
        private var resumed = false
        private var generation = UUID()
        private var continuation: AsyncThrowingStream<[StoryListRow], any Error>.Continuation?
        private var forwarding: Task<Void, Never>?
        private var pending: (@MainActor () -> Void)?

        func updates(_ store: StoryStore) -> AsyncThrowingStream<[StoryListRow], any Error> {
            forwarding?.cancel()
            let token = UUID()
            generation = token
            let first = !attempted
            attempted = true
            if UITestLaunchMode.storiesState == "initial-failure", first {
                return AsyncThrowingStream { $0.finish(throwing: MsgrStorageError.readFailed) }
            }
            let pair = AsyncThrowingStream<[StoryListRow], any Error>.makeStream()
            continuation = pair.continuation
            pair.continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, generation == token else { return }
                    forwarding?.cancel()
                    continuation = nil
                    pending = nil
                }
            }
            let start: @MainActor () -> Void = { [weak self] in
                guard let self, generation == token else { return }
                let stream = store.updates()
                forwarding = Task {
                    do {
                        for try await rows in stream {
                            guard !Task.isCancelled else { return }
                            pair.continuation.yield(rows)
                        }
                        pair.continuation.finish()
                    } catch {
                        pair.continuation.finish(throwing: error)
                    }
                }
            }
            if UITestLaunchMode.storiesState == "loading", !resumed {
                pending = start
            } else {
                start()
            }
            return pair.stream
        }

        func resume() {
            resumed = true
            pending?()
            pending = nil
        }

        func fail() {
            continuation?.finish(throwing: MsgrStorageError.readFailed)
        }
    }
#endif
