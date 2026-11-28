import AVFoundation
import Foundation
@testable import MsgrCalls
import MsgrProtocol
import XCTest

/// The native request/backend boundary and actual PCM player. Synthetic activation is not a device CallKit proof.
final class NativeRingbackPlayerTests: XCTestCase {
    func testTheSamePCMBufferContainsToneAndSilenceAndLoopsForever() throws {
        let data = RingbackTone.wave
        XCTAssertEqual(String(data: data.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(data.count, 44 + RingbackTone.sampleRate * RingbackTone.cadenceSeconds * 2)
        let silence = data.suffix(RingbackTone.sampleRate * 4 * 2)
        XCTAssertTrue(silence.allSatisfy { $0 == 0 })
        XCTAssertTrue(data.dropFirst(44).prefix(RingbackTone.sampleRate * 2).contains { $0 != 0 })
        let native = try RingbackAudioPlayer()
        XCTAssertEqual(native.player.numberOfLoops, -1)
        XCTAssertEqual(native.player.duration, 6, accuracy: 0.001)
        XCTAssertEqual(native.player.format.sampleRate, Double(RingbackTone.sampleRate))
    }

    func testRealAVAudioPlayerStartsAndStopsTheGeneratedBuffer() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
        try session.setActive(true)
        defer { try? session.setActive(false) }
        let native = try RingbackAudioPlayer()
        defer { native.stop() }
        XCTAssertTrue(native.play())
        // AVAudioPlayer.play and stop are synchronous native operations; no asynchronous effect is inferred here.
        XCTAssertTrue(native.isPlaying)
        native.stop()
        XCTAssertFalse(native.isPlaying)
    }

    func testVoiceAndVideoRoutingUseTheCallSessionWithoutForcingAnOutputOverride() {
        let voice = WebRTCAudio.routing(video: false)
        XCTAssertEqual(voice.mode, .voiceChat)
        XCTAssertEqual(voice.options, [.allowBluetooth])
        let video = WebRTCAudio.routing(video: true)
        XCTAssertEqual(video.mode, .videoChat)
        XCTAssertEqual(video.options, [.allowBluetooth, .defaultToSpeaker])
    }

    func testProductionAudioConfigurationAppliesVoiceAndVideoToTheExistingSession() throws {
        let session = AVAudioSession.sharedInstance()
        for video in [false, true] {
            try WebRTCAudio.configure(video: video)
            XCTAssertEqual(session.category, .playAndRecord)
            XCTAssertEqual(session.mode, video ? .videoChat : .voiceChat)
            XCTAssertTrue(session.categoryOptions.contains(.allowBluetooth))
            XCTAssertEqual(session.categoryOptions.contains(.defaultToSpeaker), video)
        }
    }

    /// MSGR-8.11-IOS: the seam the CallKit bridge calls before an outgoing start transaction turns the launch's
    /// `.ambient` session (MSGR-4.28-IOS) into the call's session, so CallKit activates a call session.
    func testPreparingAnOutgoingCallReplacesTheAmbientCategoryWithTheCallSession() throws {
        let session = AVAudioSession.sharedInstance()
        let audio: any CallAudioSessionControlling = WebRTCPeerConnections.shared
        for video in [false, true] {
            try session.setCategory(.ambient)
            audio.prepareCallAudio(video: video)
            XCTAssertEqual(session.category, .playAndRecord, "CallKit would activate the launch's ambient session")
            XCTAssertEqual(session.mode, video ? .videoChat : .voiceChat)
            XCTAssertEqual(session.categoryOptions.contains(.defaultToSpeaker), video)
        }
    }

    func testActivationGatesPlaybackAndInterruptionReportsTheActualState() async {
        let fixture = NativeRingbackFixture()
        let player = fixture.player()
        player.setAudioAvailable(false)
        let (stream, playback) = AsyncStream<Bool>.makeStream()
        let observer = NativePlaybackObserver(stream)
        await player.start(callId: "waiting", video: true, playback: playback)
        XCTAssertFalse(fixture.backend.isPlaying)
        player.setAudioAvailable(true)
        XCTAssertTrue(fixture.backend.isPlaying)
        player.setAudioAvailable(true)
        XCTAssertEqual(fixture.backend.starts, 1, "duplicate activation created another loop")
        player.setInterrupted(true)
        XCTAssertFalse(fixture.backend.isPlaying)
        player.setInterrupted(false)
        XCTAssertTrue(fixture.backend.isPlaying)
        player.setAudioAvailable(false)
        XCTAssertFalse(fixture.backend.isPlaying)
        await player.stop(callId: "waiting")
        await observer.finish()
        XCTAssertEqual(observer.states, [false, true, true, false, true, false, false])
        XCTAssertEqual(fixture.routes, [true])
        XCTAssertEqual(fixture.leases, ["acquire", "release"])
    }

    func testSystemActivationDoesNotResurrectAnsweredOrEndedCall() async {
        for useSystemEnd in [false, true] {
            let fixture = NativeRingbackFixture()
            let player = fixture.player()
            let (stream, playback) = AsyncStream<Bool>.makeStream()
            let observer = NativePlaybackObserver(stream)
            await player.start(callId: "outgoing", video: false, playback: playback)
            XCTAssertTrue(fixture.backend.isPlaying)
            let gate = NativeRingbackStartGate()
            let (late, continuation) = AsyncStream<Bool>.makeStream()
            let lateObserver = NativePlaybackObserver(late)
            let lateStart = Task {
                await gate.pause()
                await player.start(callId: "outgoing", video: false, playback: continuation)
            }
            await fulfillment(of: [gate.entered], timeout: 5)
            lateStart.cancel()
            if useSystemEnd {
                player.stopCallAudio()
            } else {
                await player.stop(callId: "outgoing")
            }
            player.setAudioAvailable(false)
            player.setAudioAvailable(true)
            XCTAssertFalse(fixture.backend.isPlaying)
            gate.release()
            await lateStart.value
            await lateObserver.finish()
            await observer.finish()
            XCTAssertTrue(lateObserver.states.isEmpty)
            XCTAssertEqual(fixture.backend.starts, 1)
            XCTAssertEqual(fixture.leases, ["acquire", "release"])
        }
    }

    func testCancelledStartAndObsoleteStopCannotAffectLaterCalls() async {
        let fixture = NativeRingbackFixture()
        let player = fixture.player()
        let gate = NativeRingbackStartGate()
        let (old, oldPlayback) = AsyncStream<Bool>.makeStream()
        let oldObserver = NativePlaybackObserver(old)
        let oldStart = Task {
            await gate.pause()
            await player.start(callId: "old", video: false, playback: oldPlayback)
        }
        await fulfillment(of: [gate.entered], timeout: 5)
        oldStart.cancel()
        await player.stop(callId: "old")
        XCTAssertEqual(fixture.backend.starts, 0)

        // Keep the cancelled start suspended across many completed calls. Its safety must not depend on retaining
        // its call id in a history or on how recently that id was stopped.
        let completedCalls = 64
        await completeCalls(completedCalls, player: player, fixture: fixture)

        let (next, nextPlayback) = AsyncStream<Bool>.makeStream()
        let nextObserver = NativePlaybackObserver(next)
        await player.start(callId: "next", video: true, playback: nextPlayback)
        XCTAssertTrue(fixture.backend.isPlaying)
        gate.release()
        await oldStart.value
        await oldObserver.finish()
        XCTAssertTrue(oldObserver.states.isEmpty)
        XCTAssertTrue(fixture.backend.isPlaying, "a cancelled start replaced the newer call")
        await player.stop(callId: "old")
        XCTAssertTrue(fixture.backend.isPlaying)
        let settledLeases = (0 ..< completedCalls).flatMap { _ in ["acquire", "release"] }
        XCTAssertEqual(fixture.leases, settledLeases + ["acquire"])
        XCTAssertEqual(fixture.backend.starts, completedCalls + 1)
        XCTAssertEqual(fixture.routes.count, completedCalls + 1, "a cancelled start reconfigured another call")
        XCTAssertFalse(fixture.backend.overlapped)
        await player.stop(callId: "next")
        await nextObserver.finish()
        XCTAssertEqual(nextObserver.states, [true, false])
        XCTAssertEqual(fixture.leases, settledLeases + ["acquire", "release"])
    }

    func testRefusedOrThrowingBackendAndConfigurationFailureNeverReportPlaying() async {
        for failure in ["play", "backend", "configuration"] {
            let fixture = NativeRingbackFixture()
            fixture.backend.succeeds = false
            let player = fixture.player(failure: failure)
            let (stream, playback) = AsyncStream<Bool>.makeStream()
            let observer = NativePlaybackObserver(stream)
            await player.start(callId: "refused", video: false, playback: playback)
            await player.stop(callId: "refused")
            await observer.finish()
            XCTAssertFalse(observer.states.isEmpty)
            XCTAssertFalse(observer.states.contains(true))
            XCTAssertFalse(fixture.backend.isPlaying)
            XCTAssertEqual(fixture.leases, failure == "configuration" ? [] : ["acquire", "release"])
        }
    }

    func testReplacementWaitsForOldPlaybackStopAndIgnoresItsDelayedCleanup() async {
        let fixture = NativeRingbackFixture()
        let player = fixture.player()
        let (old, oldPlayback) = AsyncStream<Bool>.makeStream()
        let oldObserver = NativePlaybackObserver(old)
        await player.start(callId: "old", video: false, playback: oldPlayback)
        XCTAssertTrue(fixture.backend.isPlaying)
        let oldCallback = fixture.backend.onStopped
        let (next, nextPlayback) = AsyncStream<Bool>.makeStream()
        let nextObserver = NativePlaybackObserver(next)
        await player.start(callId: "next", video: true, playback: nextPlayback)
        await oldObserver.finish()
        XCTAssertEqual(oldObserver.states, [true, false])
        XCTAssertTrue(fixture.backend.isPlaying)
        XCTAssertEqual(fixture.backend.starts, 2)
        XCTAssertFalse(fixture.backend.overlapped, "a new loop started before the old one stopped")
        await player.stop(callId: "old")
        oldCallback?()
        XCTAssertTrue(fixture.backend.isPlaying)
        await player.stop(callId: "next")
        await nextObserver.finish()
        XCTAssertEqual(nextObserver.states, [true, false])
        XCTAssertEqual(fixture.leases, ["acquire", "release", "acquire", "release"])
    }

    func testUnexpectedNativeCompletionReportsStoppedAndCannotAffectAReplacement() async {
        let fixture = NativeRingbackFixture()
        let player = fixture.player()
        let (stream, playback) = AsyncStream<Bool>.makeStream()
        let observer = NativePlaybackObserver(stream)
        await player.start(callId: "first", video: false, playback: playback)
        XCTAssertTrue(fixture.backend.isPlaying)
        let oldCallback = fixture.backend.onStopped
        fixture.backend.stop()
        oldCallback?()
        await player.stop(callId: "first")
        await observer.finish()
        XCTAssertEqual(observer.states, [true, false, false])
        let (next, nextPlayback) = AsyncStream<Bool>.makeStream()
        let nextObserver = NativePlaybackObserver(next)
        await player.start(callId: "next", video: true, playback: nextPlayback)
        oldCallback?()
        XCTAssertTrue(fixture.backend.isPlaying)
        await player.stop(callId: "next")
        await nextObserver.finish()
        XCTAssertEqual(nextObserver.states, [true, false])
    }

    func testRingbackReleaseDoesNotReleaseTheLivePeerLease() async {
        let fixture = NativeRingbackFixture()
        let player = fixture.player()
        let peerLease = fixture.ownership.acquire()
        let (stream, playback) = AsyncStream<Bool>.makeStream()
        let observer = NativePlaybackObserver(stream)
        await player.start(callId: "waiting", video: false, playback: playback)
        XCTAssertTrue(fixture.backend.isPlaying)
        await player.stop(callId: "waiting")
        await observer.finish()
        XCTAssertEqual(fixture.leases, ["acquire"])
        fixture.ownership.release(peerLease)
        XCTAssertEqual(fixture.leases, ["acquire", "release"])
    }

    private func completeCalls(_ count: Int, player: WebRTCRingbackPlayer, fixture: NativeRingbackFixture) async {
        for index in 0 ..< count {
            let callId = "completed-\(index)"
            let (stream, playback) = AsyncStream<Bool>.makeStream()
            let observer = NativePlaybackObserver(stream)
            await player.start(callId: callId, video: false, playback: playback)
            XCTAssertTrue(fixture.backend.isPlaying)
            await player.stop(callId: callId)
            await observer.finish()
            XCTAssertEqual(observer.states, [true, false])
            XCTAssertFalse(fixture.backend.isPlaying)
        }
    }
}

/// Holds startup before entering the native adapter, like a scheduled coordinator task or installed-media hop.
private final class NativeRingbackStartGate: @unchecked Sendable {
    let entered = XCTestExpectation(description: "scheduled ringback start reached its upstream gate")
    private let lock = NSLock()
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?

    func pause() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock {
                guard !released else { return true }
                waiter = continuation
                return false
            }
            entered.fulfill()
            if resume {
                continuation.resume()
            }
        }
    }

    func release() {
        let pending = lock.withLock {
            released = true
            defer { waiter = nil }
            return waiter
        }
        pending?.resume()
    }
}

private final class NativePlaybackObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Bool] = []
    private var task: Task<Void, Never>?
    private let ended = XCTestExpectation(description: "native playback stream reached terminal completion")

    init(_ stream: AsyncStream<Bool>) {
        task = Task { [weak self] in
            for await state in stream {
                self?.append(state)
            }
            self?.ended.fulfill()
        }
    }

    var states: [Bool] {
        lock.withLock { recorded }
    }

    private func append(_ value: Bool) {
        lock.withLock { recorded.append(value) }
    }

    func finish() async {
        let result = await XCTWaiter.fulfillment(of: [ended], timeout: 5)
        task?.cancel()
        await task?.value
        XCTAssertEqual(result, .completed, "the native playback stream did not finish")
    }
}

private final class NativeRingbackBackend: RingbackAudioPlaying, @unchecked Sendable {
    // Accessed synchronously through the player's serialized backend calls, after each awaited API returns.
    var succeeds = true
    var onStopped: (@Sendable () -> Void)?
    private(set) var isPlaying = false
    private(set) var starts = 0
    private(set) var overlapped = false

    func play() -> Bool {
        overlapped = overlapped || isPlaying
        starts += 1
        isPlaying = succeeds
        return succeeds
    }

    func stop() {
        isPlaying = false
    }
}

private final class NativeRingbackFixture: @unchecked Sendable {
    enum Failure: Error { case refused }
    let backend = NativeRingbackBackend()
    private let lock = NSLock()
    private var configured: [Bool] = []
    private var acquired: [String] = []
    lazy var ownership = CallAudioSessionOwnership(
        activate: { [weak self] in self?.lease("acquire") },
        deactivate: { [weak self] in self?.lease("release") }
    )

    var routes: [Bool] {
        lock.withLock { configured }
    }

    var leases: [String] {
        lock.withLock { acquired }
    }

    private func lease(_ action: String) {
        lock.withLock { acquired.append(action) }
    }

    func player(failure: String? = nil) -> WebRTCRingbackPlayer {
        WebRTCRingbackPlayer(ownership: ownership, configure: { [self] video in
            if failure == "configuration" {
                throw Failure.refused
            }
            lock.withLock { configured.append(video) }
        }, makePlayer: { [backend] in
            if failure == "backend" {
                throw Failure.refused
            }
            return backend
        }, observeInterruptions: false)
    }
}
