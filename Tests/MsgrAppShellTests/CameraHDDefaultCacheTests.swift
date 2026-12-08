import Foundation
import MsgrAPI
@testable import MsgrAppShell
import XCTest

/// MSGR-31.6-IOS: the camera's HD default — fetched on launch from `GET /v1/config` (`media.hdDefault`, stubbed relay)
/// and cached in local settings; on a fetch failure the cached value is used, with nothing cached HD starts off. Only a
/// successful fetch writes the cache. The production defaults memo and the DEBUG UI-test seeding run the same rule.
final class CameraHDDefaultCacheTests: XCTestCase {
    private var suiteName: String?

    override func tearDown() {
        if let suiteName {
            UserDefaults().removePersistentDomain(forName: suiteName)
        }
    }

    private func server() -> RouteStubURLProtocol.Server {
        RouteStubURLProtocol.makeServer(credential: DeviceCredential(aci: "A", deviceId: 1, password: "p"))
    }

    private func defaultsMemo() -> DefaultsHDDefaultMemo {
        let name = "msgr-hd-default-\(UUID().uuidString)"
        suiteName = name
        return DefaultsHDDefaultMemo(suiteName: name)
    }

    // MARK: AC1: the config stub on, off and failing

    func testAFetchedTrueIsCachedAndHDStartsOn() async {
        let server = server()
        server.on("GET /v1/config", .json(200, #"{"media":{"hdDefault":true}}"#))
        let memo = MemoryHDDefaultMemo()

        await CameraHDDefault.refresh(memo, client: server.client)

        XCTAssertEqual(server.requests("GET /v1/config").count, 1, "the launch fetch never asked the relay")
        XCTAssertEqual(memo.read(), true)
        XCTAssertTrue(CameraHDDefault.resolve(memo))
    }

    func testAFetchedFalseIsCachedAndHDStartsOff() async {
        let server = server()
        server.on("GET /v1/config", .json(200, #"{"media":{"hdDefault":false}}"#))
        let memo = MemoryHDDefaultMemo()

        await CameraHDDefault.refresh(memo, client: server.client)

        XCTAssertEqual(memo.read(), false)
        XCTAssertFalse(CameraHDDefault.resolve(memo))
    }

    func testAFailedFetchWithNoCacheStartsOffAndWritesNothing() async {
        let server = server()
        server.on("GET /v1/config", RouteResponse(status: 500))
        let memo = MemoryHDDefaultMemo()

        await CameraHDDefault.refresh(memo, client: server.client)

        XCTAssertNil(memo.read(), "a failed fetch wrote the cache")
        XCTAssertFalse(CameraHDDefault.resolve(memo), "no cache must start HD off")
    }

    // MARK: AC2: cached true + a failing launch fetch

    func testFetchFailureKeepsCachedTrue() async {
        let server = server()
        server.on("GET /v1/config", .transportFailure)
        let memo = MemoryHDDefaultMemo(true)

        await CameraHDDefault.refresh(memo, client: server.client)

        XCTAssertEqual(server.requests("GET /v1/config").count, 1)
        XCTAssertEqual(memo.read(), true, "a failed fetch dropped the cached value")
        XCTAssertTrue(CameraHDDefault.resolve(memo), "a cached true with the fetch failing must start HD on")
    }

    func testFetchFailureKeepsCachedFalse() async {
        let server = server()
        server.on("GET /v1/config", .json(200, "not json"))
        let memo = MemoryHDDefaultMemo(false)

        await CameraHDDefault.refresh(memo, client: server.client)

        XCTAssertFalse(CameraHDDefault.resolve(memo))
    }

    func testASuccessfulFetchReplacesAStaleCache() async {
        let server = server()
        server.on("GET /v1/config", .json(200, #"{"media":{"hdDefault":false}}"#))
        let memo = MemoryHDDefaultMemo(true)

        await CameraHDDefault.refresh(memo, client: server.client)

        XCTAssertFalse(CameraHDDefault.resolve(memo), "a fresh server default did not replace the cached one")
    }

    // MARK: Local settings

    func testTheDefaultsMemoPersistsPerDeviceUnderItsKey() {
        let memo = defaultsMemo()
        XCTAssertNil(memo.read(), "a fresh install reads a cached value")

        memo.write(true)

        XCTAssertEqual(DefaultsHDDefaultMemo(suiteName: memo.suiteName).read(), true, "the cache did not persist")
        XCTAssertEqual(DefaultsHDDefaultMemo.key, "msgr.camera.hd-default")
        let stored = UserDefaults(suiteName: memo.suiteName)?.object(forKey: DefaultsHDDefaultMemo.key)
        XCTAssertEqual(stored as? Bool, true)
        memo.write(false)
        XCTAssertEqual(memo.read(), false)
    }

    func testAFailedFetchOverThePersistedCacheStartsOn() async {
        let server = server()
        server.on("GET /v1/config", RouteResponse(status: 404))
        let memo = defaultsMemo()
        memo.write(true)

        await CameraHDDefault.refresh(memo, client: server.client)

        XCTAssertTrue(CameraHDDefault.resolve(DefaultsHDDefaultMemo(suiteName: memo.suiteName)))
    }

    // MARK: DEBUG UI-test seeding (`-msgr-ui-test-camera-hd`)

    func testTheUITestArgumentScriptsTheFetchThroughTheSameRule() {
        func seeded(_ value: String?) -> Bool {
            let arguments = value.map { [UITestCameraHD.argument, $0] } ?? []
            return CameraHDDefault.resolve(UITestCameraHD.seeded(arguments: arguments))
        }
        XCTAssertTrue(seeded("on"))
        XCTAssertFalse(seeded("off"))
        XCTAssertTrue(seeded("fail-cached-on"), "a failed fetch over a cached true must start on")
        XCTAssertFalse(seeded("fail-none"))
        XCTAssertFalse(seeded(nil), "no argument must start off")
    }
}
