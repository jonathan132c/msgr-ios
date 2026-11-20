import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// The story clock a shell test moves by hand (integer milliseconds, like `AppEnvironment.storyNow`).
final class ShellStoryClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(_ value: Int64) {
        current = value
    }

    var value: Int64 {
        lock.withLock { current }
    }

    func advance(_ milliseconds: Int64) {
        lock.withLock { current += milliseconds }
    }
}

/// The production story seams (`AppEnvironment.makeStoryViewerSeams`) over a `ShellFixture`: its database, its stub
/// relay (the ONLY protocol class of every session the seams use) and an attachment store in its directory.
@MainActor
struct StoryViewerShell {
    let fixture: ShellFixture
    let clock = ShellStoryClock(StoriesFixture.now)
    let session: URLSession
    let environment: AppEnvironment

    init(seed: (MsgrDatabase) throws -> Void = { try StoriesFixture.seed(into: $0) }) throws {
        fixture = try ShellFixture()
        try seed(fixture.database)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteStubURLProtocol.self]
        session = URLSession(configuration: configuration)
        environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(
                root: fixture.directory.appendingPathComponent("attachments", isDirectory: true)
            ),
            attachmentTransport: URLSessionAttachmentTransport(session: session)
        )
    }

    var attachmentRoot: URL {
        fixture.directory.appendingPathComponent("attachments", isDirectory: true)
    }

    var store: StoryStore {
        let clock = clock
        return StoryStore(database: fixture.database, now: { clock.value })
    }

    func remove() {
        session.invalidateAndCancel()
        fixture.remove()
    }

    /// The Stories tab's model with the production viewer seams, observed until its rows are in.
    func stories() async -> StoriesModel {
        let clock = clock
        let database = fixture.database
        let model = StoriesModel(
            makeStore: { StoryStore(database: database, now: { clock.value }) },
            now: { clock.value },
            viewerSeams: environment.makeStoryViewerSeams(
                credential: fixture.credential, client: fixture.server.client
            )
        )
        await model.appear()
        await StoryViewerShell.wait("the Stories rows were observed") { model.phase == .ready && !model.rows.isEmpty }
        return model
    }

    /// Opens the viewer on the row named `name` and waits for its first story.
    func open(_ name: String, in stories: StoriesModel) async throws -> StoryViewerModel {
        let row = try XCTUnwrap((stories.sections.new + stories.sections.viewed).first { $0.name == name })
        stories.openViewer(rowID: row.id)
        let viewer = try XCTUnwrap(stories.viewer)
        viewer.start()
        await Self.wait("the viewer showed \(name)'s story") { viewer.current != nil && !viewer.isLoadingRow }
        return viewer
    }

    /// Waits on `condition`, bounded and named — never a fixed sleep.
    static func wait(_ name: String, _ condition: @escaping @MainActor () -> Bool) async {
        let predicate = NSPredicate { _, _ in MainActor.assumeIsolated { condition() } }
        let ready = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        ready.expectationDescription = name
        await XCTWaiter().fulfillment(of: [ready], timeout: 5)
        XCTAssertTrue(MainActor.assumeIsolated { condition() }, name)
    }

    /// Every regular file under `root`, recursively (none when it does not exist).
    static func files(under root: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        else { return [] }
        return walker.compactMap { $0 as? URL }.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }
}
