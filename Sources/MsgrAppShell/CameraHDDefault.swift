import Foundation
import MsgrAPI

/// Where the camera's HD default (MSGR-31.6-IOS) is cached between launches: the last `media.hdDefault` the server
/// answered, or nil when no fetch ever succeeded on this device.
protocol HDDefaultStoring: Sendable {
    func read() -> Bool?
    func write(_ value: Bool)
}

/// The production cache: one value in the app's standard defaults, per device — like the camera's flash / grid memo
/// (`DefaultsCameraMemo`), because it is a non-sensitive server default, never a credential or message content: not
/// the encrypted database, sync or a backup, and readable before the database opens.
struct DefaultsHDDefaultMemo: HDDefaultStoring {
    static let key = "msgr.camera.hd-default"

    /// The defaults suite; nil is `UserDefaults.standard` (tests pass their own throwaway suite).
    var suiteName: String?

    func read() -> Bool? {
        defaults.object(forKey: Self.key) as? Bool
    }

    func write(_ value: Bool) {
        defaults.set(value, forKey: Self.key)
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
}

/// An in-memory cache: the DEBUG UI-test launch's (it never touches the real defaults) and the tests'.
final class MemoryHDDefaultMemo: HDDefaultStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?

    init(_ value: Bool? = nil) {
        self.value = value
    }

    func read() -> Bool? {
        lock.withLock { value }
    }

    func write(_ value: Bool) {
        lock.withLock { self.value = value }
    }
}

/// The HD default's one rule (MSGR-31.6-IOS): fetched on launch (`GET /v1/config` `media.hdDefault`) and cached; on a
/// fetch failure the cached value is used, and with nothing cached HD starts off. Only a successful fetch writes the
/// cache — a review's tap never does, so it overrides that one send only.
enum CameraHDDefault {
    /// The default a review opens with: the cached value, else off.
    static func resolve(_ memo: any HDDefaultStoring) -> Bool {
        memo.read() ?? false
    }

    /// Records one fetch's outcome: a fetched value replaces the cache; a failed fetch (nil) keeps what is cached.
    static func record(_ fetched: Bool?, in memo: any HDDefaultStoring) {
        if let fetched {
            memo.write(fetched)
        }
    }

    /// One launch fetch over `client`; any failure (offline, an older relay's 404, an undecodable body) is swallowed
    /// and leaves the cache as it was. Nothing logs.
    static func refresh(_ memo: any HDDefaultStoring, client: MsgrClient) async {
        let fetched = try? await client.clientConfig().media.hdDefault
        record(fetched, in: memo)
    }
}

extension AppEnvironment {
    /// This launch's HD-default cache: the standard defaults, or — in a DEBUG UI-test launch, which never fetches and
    /// never touches them — the memory cache `-msgr-ui-test-camera-hd` seeded (`UITestCameraHD`).
    var hdDefaultMemo: any HDDefaultStoring {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return UITestCameraHD.memo
            }
        #endif
        return DefaultsHDDefaultMemo()
    }

    /// The launch HD-default fetch (MSGR-31.6-IOS), beside the block reconcile: best-effort and off the main actor; a
    /// failure keeps the cached value. A DEBUG UI-test launch never runs it (no network). Returns the task, or nil when
    /// it did not start.
    @discardableResult
    func refreshHDDefault(credential: DeviceCredential) -> Task<Void, Never>? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        let memo = hdDefaultMemo
        let client = MsgrClient(baseURL: baseURL, credential: credential)
        return Task.detached(priority: .utility) {
            await CameraHDDefault.refresh(memo, client: client)
        }
    }
}
