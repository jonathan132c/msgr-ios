import CoreGraphics
import Foundation
import ImageIO
import MsgrSecurity
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import UniformTypeIdentifiers
import XCTest

/// MSGR-23.24-IOS: the account's profile picture as the own viewer's tests hand it over — a real 64 x 64 solid red
/// JPEG, generated (ImageIO, so it decodes on macOS too), never a binary fixture.
enum StoryAvatarFixture {
    static func jpeg() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.88, green: 0.08, blue: 0.08, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}

/// A real encrypted temp database seeded with `StoriesFixture`, a manual story clock and a recording seam set.
@MainActor
final class StoryViewerRig {
    let root: URL
    let database: MsgrDatabase
    let clock = StoriesTestClock(StoriesFixture.now)
    let seams = RecordingStorySeams()

    init(media: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        if media {
            try StoriesFixture.seedMedia(into: database)
        } else {
            try StoriesFixture.seed(into: database)
        }
    }

    func close() {
        try? database.close()
        try? FileManager.default.removeItem(at: root)
    }

    var store: StoryStore {
        let clock = clock
        return StoryStore(database: database, now: { clock.value })
    }

    /// The tab's order (New, then Viewed) as the Stories list presents it now.
    func rows() throws -> [StoryViewerModel.Row] {
        let sections = try StoriesPresenter.sections(store.snapshot(), now: clock.value)
        return (sections.new + sections.viewed).map {
            StoryViewerModel.Row(id: $0.id, name: $0.name, initials: $0.initials, tintIndex: $0.tintIndex)
        }
    }

    /// A started viewer on the row named `name`, after its first row loaded.
    func viewer(at name: String, onDismiss: @escaping @MainActor () -> Void = {}) async throws -> StoryViewerModel {
        let rows = try rows()
        let start = try XCTUnwrap(rows.firstIndex { $0.name == name }, "no row named \(name)")
        let database = database
        let clock = clock
        let model = StoryViewerModel(
            rows: rows, startRow: start, makeStore: { StoryStore(database: database, now: { clock.value }) },
            now: { clock.value }, seams: seams.seams, onDismiss: onDismiss
        )
        model.start()
        await settle(model)
        return model
    }

    /// Awaits the row read, media load and viewed write the model started — again for any it chained (an empty row
    /// skipped) — until none is pending; bounded, it never sleeps.
    func settle(_ model: StoryViewerModel) async {
        for _ in 0 ..< 20 {
            await model.rowLoad?.value
            await model.mediaLoad?.value
            await model.viewedWrite?.value
            if !model.isLoadingRow, model.media != .loading {
                return
            }
        }
        XCTFail("the viewer kept loading")
    }

    /// Moves the one clock and samples it, as the view's tick loop does.
    func advance(_ milliseconds: Int64, _ model: StoryViewerModel) async {
        clock.advance(milliseconds)
        model.tick()
        await settle(model)
    }
}

/// Records every seam call; media answers with `mediaResult`.
final class RecordingStorySeams: @unchecked Sendable {
    private let lock = NSLock()
    private var requested: [StoryMediaRequest] = []
    private var released: [URL] = []
    private var chats: [String] = []
    private var links: [URL] = []
    private var sent: [String] = []
    var mediaResult: Result<URL, StoryMediaFailure> = .failure(.download)
    /// MSGR-23.6-IOS: when set, Send and React throw (the relay refused).
    var sendsFail = false

    /// Every Send / React, in order: `reply:<aci>:<story timestamp>:<body>` / `react:<aci>:<timestamp>:<emoji>`.
    var sends: [String] {
        lock.withLock { sent }
    }

    var mediaRequests: [StoryMediaRequest] {
        lock.withLock { requested }
    }

    var releasedMedia: [URL] {
        lock.withLock { released }
    }

    var openedChats: [String] {
        lock.withLock { chats }
    }

    var openedLinks: [URL] {
        lock.withLock { links }
    }

    var seams: StoryViewerSeams {
        StoryViewerSeams(loadMedia: { [self] request in
            let result = lock.withLock {
                requested.append(request)
                return mediaResult
            }
            return try result.get()
        }, releaseMedia: { [self] url in
            lock.withLock { released.append(url) }
        }, goToChat: { [self] aci in
            lock.withLock { chats.append(aci) }
        }, openExternalURL: { [self] url in
            lock.withLock { links.append(url) }
        }, sendReply: { [self] aci, timestamp, body in
            try record("reply:\(aci):\(timestamp):\(body)")
        }, sendReaction: { [self] aci, timestamp, emoji in
            try record("react:\(aci):\(timestamp):\(emoji)")
        })
    }

    private func record(_ send: String) throws {
        try lock.withLock {
            guard !sendsFail else { throw StoryReplyFailure.unavailable }
            sent.append(send)
        }
    }
}
