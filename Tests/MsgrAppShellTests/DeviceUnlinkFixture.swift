import CoreGraphics
import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrAppShell
import MsgrCameraFeature
import MsgrDesign
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import UniformTypeIdentifiers
import XCTest

/// A keychain that records every delete (and whether the wipe's marker existed at the first one) and can refuse some.
final class RecordingKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let base = InMemoryKeychain()
    private var recorded: [String] = []
    private var refused: Set<String> = []
    private var sawMarkerAtFirstDelete: Bool?
    var markerURL: URL?

    var deletes: [String] {
        lock.withLock { recorded }
    }

    var markerExistedAtFirstDelete: Bool? {
        lock.withLock { sawMarkerAtFirstDelete }
    }

    func refuseDeletes(of accounts: Set<String>) {
        lock.withLock { refused = accounts }
    }

    func set(_ data: Data, account: String) throws(KeychainError) {
        try base.set(data, account: account)
    }

    func get(account: String) throws(KeychainError) -> Data? {
        try base.get(account: account)
    }

    func delete(account: String) throws(KeychainError) {
        let refuse: Bool = lock.withLock {
            if sawMarkerAtFirstDelete == nil, let markerURL {
                sawMarkerAtFirstDelete = FileManager.default.fileExists(atPath: markerURL.path)
            }
            recorded.append(account)
            return refused.contains(account)
        }
        if refuse {
            throw .unexpectedStatus(-25308)
        }
        try base.delete(account: account)
    }
}

final class NotificationSpy: NotificationClearing, @unchecked Sendable {
    private let lock = NSLock()
    private var delivered = 0
    private var pending = 0

    var removedDelivered: Int {
        lock.withLock { delivered }
    }

    var removedPending: Int {
        lock.withLock { pending }
    }

    func removeAllDelivered() {
        lock.withLock { delivered += 1 }
    }

    func removeAllPending() {
        lock.withLock { pending += 1 }
    }
}

final class UnlinkEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    var events: [String] {
        lock.withLock { recorded }
    }

    func add(_ event: String) {
        lock.withLock { recorded.append(event) }
    }
}

/// The ONE `DeviceUnlink` over a seeded linked iPad (`UnlinkFixture`) and a stubbed server: the production ports (the
/// probe on `GET /v1/devices`, the confirmed `DELETE /v1/devices/{id}`, the retire + `DeviceWipe`) with the shell's
/// two registrations replaced by recorders, so a test reads the ORDER the coordinator ran things in.
@MainActor
final class UnlinkRig {
    let fixture: UnlinkFixture
    let server: RouteStubURLProtocol.Server
    let log = UnlinkEventLog()
    let unlink: DeviceUnlink
    let credential: DeviceCredential
    private(set) var presented = 0
    /// What survived at the moment the link screen was asked for (must be nothing: it comes after the last deletion).
    private(set) var survivorsWhenPresented: [String]?
    /// How many `DELETE /v1/devices/{id}` the server had seen when the services were told to stop.
    private(set) var deletesSeenWhenStopped: Int?
    var onPresent: (@MainActor () -> Void)?

    init(mode: AccountMode = .pad, deviceId: Int = 2) throws {
        let fixture = try UnlinkFixture()
        self.fixture = fixture
        let credential = DeviceCredential(aci: UUID().uuidString.lowercased(), deviceId: deviceId, password: "pw")
        self.credential = credential
        let server = RouteStubURLProtocol.makeServer(credential: credential)
        self.server = server
        let log = log
        let wipe = fixture.makeWipe()
        let launch = fixture.launchDatabase
        let unlink = DeviceUnlink(
            mode: mode, client: server.client, deviceId: deviceId,
            beginWipe: { wipe.begin() },
            wipe: {
                log.add("wipe")
                launch.retire()
                return wipe.erase()
            }
        )
        self.unlink = unlink
        unlink.stopServices = { [weak self] in
            log.add("stop")
            self?.deletesSeenWhenStopped = server.requests("DELETE /v1/devices/\(deviceId)").count
        }
        unlink.presentLinkScreen = { [weak self] in
            log.add("present")
            guard let self else { return }
            presented += 1
            survivorsWhenPresented = fixture.survivors()
            onPresent?()
        }
    }
}

/// A linked iPad's seeded store over temporary directories: a REAL SQLCipher `msgr.sqlite` (one conversation) with
/// fake sidecars, a sealed attachment and its decrypted temp copy, the delivery lock, a camera capture, every Keychain
/// item, the HD-default memo, the Privacy cache and a notification spy.
final class UnlinkFixture: @unchecked Sendable {
    let root: URL
    let temporary: URL
    let keychain: RecordingKeychain
    let database: MsgrDatabase
    let launchDatabase: LaunchDatabase
    let preferences: PrivacyPreferencesCache
    let profiles: ProfileHub
    let notifications = NotificationSpy()
    let suiteName: String
    let store: EncryptedAttachmentStore
    let sealedFile: AttachmentLocalFile
    let viewedCopy: URL
    let capture: CameraCapture

    init() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UnlinkFixture-\(UUID().uuidString)", isDirectory: true)
        let temporary = root.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let keychain = RecordingKeychain()
        keychain.markerURL = root.appendingPathComponent(DeviceWipe.markerName)
        let databaseURL = SharedContainer.databaseURL(in: root)
        let opened = try MsgrDatabase.open(at: databaseURL, keychain: keychain)
        let launch = LaunchDatabase { opened }
        try ConversationStore(database: opened).ensureNoteToSelf()
        // The database opened above wrote its own dbKey; every other item is seeded.
        let missing = try KeychainItem.allCases.filter { try keychain.get($0) == nil }
        for item in missing {
            try keychain.set(Data([1, 2, 3, 4]), for: item)
        }
        let store = EncryptedAttachmentStore(root: SharedContainer.attachmentsURL(in: root))
        let sealed = try store.storeOutgoing(plaintext: Data("photo".utf8))
        try Data("lock".utf8).write(to: SharedContainer.deliveryLockURL(in: root))
        let suiteName = "DeviceUnlinkFixture-\(UUID().uuidString)"
        DefaultsHDDefaultMemo(suiteName: suiteName).write(true)
        UserDefaults(suiteName: suiteName)?.set("dark", forKey: "msgr.appearance.choice")
        let cache = PrivacyPreferencesCache(database: launch)
        _ = cache.stored()
        // Written last: SQLite deletes a journal that is not its own the next time it reads the file.
        for url in MsgrDatabase.fileURLs(at: databaseURL).dropFirst() {
            try Data("sidecar".utf8).write(to: url)
        }

        self.root = root
        self.temporary = temporary
        self.keychain = keychain
        database = opened
        launchDatabase = launch
        preferences = cache
        profiles = ProfileHub(database: launch, baseURL: URL(fileURLWithPath: "/"))
        self.suiteName = suiteName
        self.store = store
        sealedFile = sealed
        viewedCopy = try store.exportProtectedTemp(sealed, fileName: "photo.jpg")
        capture = try CameraCaptureStore(base: temporary).write(Data("capture".utf8))
    }

    deinit {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    var databaseURL: URL {
        SharedContainer.databaseURL(in: root)
    }

    /// The ONE production wipe's shape over this fixture's directories.
    func makeWipe(keychain override: (any KeychainStoring)? = nil) -> DeviceWipe {
        DeviceWipe(
            root: root,
            keychain: override ?? keychain,
            temporaryDirectory: temporary,
            clearDefaults: DeviceWipe.defaultsCleaner(suiteName: suiteName),
            clearMemory: DeviceWipe.memoryCleaner(preferences: preferences, profiles: profiles),
            notifications: notifications
        )
    }

    /// Everything the wipe must erase, by name, that still exists.
    func survivors() -> [String] {
        let manager = FileManager.default
        var found: [String] = []
        for url in MsgrDatabase.fileURLs(at: databaseURL) where manager.fileExists(atPath: url.path) {
            found.append(url.lastPathComponent)
        }
        for (name, url) in [
            ("attachments", SharedContainer.attachmentsURL(in: root)),
            ("delivery lock", SharedContainer.deliveryLockURL(in: root)),
            ("camera capture directory", CameraCaptureStore.directory(in: temporary)),
            ("marker", root.appendingPathComponent(DeviceWipe.markerName)),
        ] where manager.fileExists(atPath: url.path) {
            found.append(name)
        }
        for item in KeychainItem.allCases where (try? keychain.get(item)) != nil {
            found.append("keychain \(item.rawValue)")
        }
        if DefaultsHDDefaultMemo(suiteName: suiteName).read() != nil {
            found.append("HD default memo")
        }
        if preferences.remembersAnything {
            found.append("privacy cache")
        }
        return found
    }

    /// A real 64 x 64 JPEG, generated (no binary fixture).
    static func jpeg() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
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
