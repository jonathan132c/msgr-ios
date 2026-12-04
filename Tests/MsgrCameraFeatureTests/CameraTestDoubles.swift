import CoreGraphics
import Foundation
@testable import MsgrCameraFeature

/// Records every call the camera makes on its capture device, answering with scripted lenses and photo bytes.
final class RecordingCapture: CameraCapturing, @unchecked Sendable {
    enum Call: Equatable {
        case configure(CameraConfiguration)
        case zoom(Double)
        case focus(CGPoint, locked: Bool)
        case capture(CameraFlash)
        case stop
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let backLenses: [CameraLens]
    private let photo: Data?
    private let lensGate: ManualSleeper?

    /// `photo` nil makes every capture throw; `lensGate` holds each `lenses` call until the test elapses it.
    init(
        backLenses: [CameraLens] = [.ultraWide, .wide, .telephoto],
        photo: Data? = Data([0xFF, 0xD8, 0x01, 0x02]),
        lensGate: ManualSleeper? = nil
    ) {
        self.backLenses = backLenses
        self.photo = photo
        self.lensGate = lensGate
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    var configurations: [CameraConfiguration] {
        calls.compactMap { call in
            if case let .configure(configuration) = call {
                return configuration
            }
            return nil
        }
    }

    private func record(_ call: Call) {
        lock.withLock { recorded.append(call) }
    }

    func lenses(at position: CameraPosition) async -> [CameraLens] {
        if let lensGate {
            await lensGate.sleep(.zero)
        }
        return position == .back ? backLenses : [.wide]
    }

    func configure(_ configuration: CameraConfiguration) async throws {
        record(.configure(configuration))
    }

    func setZoom(_ factor: Double) async {
        record(.zoom(factor))
    }

    func focus(at point: CGPoint, locked: Bool) async {
        record(.focus(point, locked: locked))
    }

    func isLowLight() async -> Bool {
        false
    }

    func capturePhoto(flash: CameraFlash) async throws -> Data {
        record(.capture(flash))
        guard let photo else { throw CameraCaptureError.noImage }
        return photo
    }

    func stop() async {
        record(.stop)
    }

    // MARK: QR (MSGR-31.12-IOS)

    private var qrContinuation: AsyncStream<String>.Continuation?
    private var qrStreams = 0

    /// How many times the camera asked for the QR stream (once per granted open).
    var qrStreamCount: Int {
        lock.withLock { qrStreams }
    }

    func qrCodes() -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        let previous = lock.withLock {
            qrStreams += 1
            defer { qrContinuation = continuation }
            return qrContinuation
        }
        previous?.finish()
        return stream
    }

    /// The scripted frame source: the device decoded `text` from the preview.
    func emitQR(_ text: String) {
        let continuation = lock.withLock { qrContinuation }
        continuation?.yield(text)
    }
}

/// A scripted classifier: each code's chip from `chips` (else `.text`), counting the calls. `gate` (optional) holds
/// each classification until the test elapses it.
final class StubQRClassifier: CameraQRClassifying, @unchecked Sendable {
    private let lock = NSLock()
    private let chips: [String: CameraQRChip]
    private let gate: ManualSleeper?
    private var calls: [String] = []

    init(_ chips: [String: CameraQRChip] = [:], gate: ManualSleeper? = nil) {
        self.chips = chips
        self.gate = gate
    }

    var classified: [String] {
        lock.withLock { calls }
    }

    func chip(for text: String) async -> CameraQRChip {
        lock.withLock { calls.append(text) }
        if let gate {
            await gate.sleep(.zero)
        }
        return chips[text] ?? .text(text)
    }
}

/// A scripted permission that counts the system prompts it would have shown.
final class StubAuthorization: CameraAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private let initial: CameraPermission
    private let grants: Bool
    private var prompts = 0

    init(_ initial: CameraPermission, grants: Bool = true) {
        self.initial = initial
        self.grants = grants
    }

    var promptCount: Int {
        lock.withLock { prompts }
    }

    func status() -> CameraPermission {
        initial
    }

    func request() async -> Bool {
        lock.withLock { prompts += 1 }
        return grants
    }
}

/// A first-time permission prompt the test answers: `request` waits on `gate` until the test elapses it.
final class GatedAuthorization: CameraAuthorizing, @unchecked Sendable {
    let gate = ManualSleeper()

    func status() -> CameraPermission {
        .notDetermined
    }

    func request() async -> Bool {
        await gate.sleep(.zero)
        return true
    }
}

/// An in-memory flash / grid store.
final class MemorySettings: CameraSettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CameraSettings

    init(_ stored: CameraSettings = .defaults) {
        self.stored = stored
    }

    func read() -> CameraSettings {
        lock.withLock { stored }
    }

    func write(_ settings: CameraSettings) {
        lock.withLock { stored = settings }
    }
}

/// The photo library as the camera could reach it: a count of items that anything saving a capture would raise. The
/// camera is handed no way to save, so a test reads the count before and after to show it never moves (AC5).
final class CountingPhotoLibrary: @unchecked Sendable {
    private let lock = NSLock()
    private var items = 12

    var count: Int {
        lock.withLock { items }
    }

    func save(_: Data) {
        lock.withLock { items += 1 }
    }
}

/// The focus square's clock: each `sleep` waits until the test releases it, so the 1 s timer's expiry is driven, never
/// raced.
final class ManualSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var requested: [Duration] = []

    var durations: [Duration] {
        lock.withLock { requested }
    }

    var sleep: @Sendable (Duration) async -> Void {
        { [self] duration in
            await withCheckedContinuation { continuation in
                let arrived = lock.withLock {
                    requested.append(duration)
                    waiting.append(continuation)
                    defer { arrivals = [] }
                    return arrivals
                }
                arrived.forEach { $0.resume() }
            }
        }
    }

    /// Returns once some sleeper is waiting (the signal a test waits on, bounded by its own expectation).
    func untilSleeping() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock {
                if !waiting.isEmpty {
                    return true
                }
                arrivals.append(continuation)
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Wakes every sleeper waiting now.
    func elapse() {
        let woken = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        woken.forEach { $0.resume() }
    }
}

/// A fresh capture directory per test, removed afterwards.
func makeTemporaryBase() throws -> URL {
    let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("MsgrCameraFeatureTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
}

/// The files currently in a store's capture directory (none when it does not exist).
func captureFiles(in store: CameraCaptureStore) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: store.directory.path)) ?? []
}
