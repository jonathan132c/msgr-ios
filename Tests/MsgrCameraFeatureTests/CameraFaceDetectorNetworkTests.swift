import CoreGraphics
import Foundation
@testable import MsgrCameraFeature
import XCTest

/// Records every request a registered session starts and fails it, so a detector that touches the network is seen.
class FailingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var requests: [String] = []

    static var recorded: [String] {
        lock.withLock { requests }
    }

    static func reset() {
        lock.withLock { requests = [] }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.withLock { requests.append(request.url?.absoluteString ?? "?") }
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}

/// MSGR-31.8-IOS AC2: no network request is made while the faces are detected. A URL protocol registered for the whole
/// process fails (and records) ANY request started meanwhile; detection must still run and find the two faces — so a
/// detector that does nothing cannot pass this vacuously — and the source of the detector and the model's Blur faces
/// extension is swept for anything that could load a URL, log or write a file.
@MainActor
final class CameraFaceDetectorNetworkTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
        URLProtocol.registerClass(FailingURLProtocol.self)
        FailingURLProtocol.reset()
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(FailingURLProtocol.self)
        FailingURLProtocol.reset()
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    /// The stub sees a request: without this the assertions below could never fail.
    func testTheStubRecordsAndFailsARequest() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/frame"))
        do {
            _ = try await URLSession.shared.data(from: url)
            XCTFail("the request was not failed")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }

        XCTAssertEqual(FailingURLProtocol.recorded, ["https://example.invalid/frame"])
    }

    func testDetectingTheFixtureMakesNoRequest() async throws {
        let faces = try await CameraFaceDetector.live(TwoFaceFixture.data())

        XCTAssertEqual(faces.count, 2, "detection did not run, so the absence of a request proves nothing")
        XCTAssertEqual(FailingURLProtocol.recorded, [], "a request was made while detection ran")
    }

    func testTurningBlurFacesOnMakesNoRequestAndStillDetects() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(TwoFaceFixture.data())
        let model = CameraSendModel(
            destination: .chatList, capture: capture,
            seams: CameraSendSeams(recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false }),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )

        model.toggleTool(.blurFaces)
        await model.detectionTask?.value

        XCTAssertEqual(model.faceDetection, .finished(count: 2), "detection did not run through the model")
        XCTAssertEqual(FailingURLProtocol.recorded, [], "a request was made while the model detected")
    }

    func testTheDetectionSourceCannotLoadAURLLogOrWriteAFile() throws {
        let directory = URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MsgrCameraFeature")
        for name in ["CameraFaceDetector.swift", "CameraSendModel+Blur.swift", "CameraEditFlattener+Blur.swift"] {
            let source = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
            for forbidden in [
                "URLSession", "URLRequest", "import Network", "os_log", "Logger(", "print(", "NSLog", "FileManager",
                ".write(to", "createFile",
            ] {
                XCTAssertFalse(source.contains(forbidden), "\(name) contains `\(forbidden)`")
            }
        }
    }
}
