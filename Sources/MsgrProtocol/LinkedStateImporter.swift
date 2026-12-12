import Foundation
import MsgrStorage

/// Where a linked device is in importing the phone's initial state (MSGR-32.13-IOS).
public enum InitialStateProgress: Equatable, Sendable {
    /// Some chunks of one response are in; the response is incomplete.
    case receiving(received: Int, total: Int)
    /// The whole response decoded and ONE transaction wrote it with its completion marker.
    case completed
    /// A complete response was refused (it did not decode, or the store could not write it): nothing was applied and
    /// no completion marker exists, so the request timer asks again.
    case rejected
}

/// A process-wide announcement of `InitialStateProgress`, pulled by whoever shows it. A subscriber hears only the
/// events published AFTER it subscribed — never a replay, which would hand a new account the previous one's
/// `.completed`; a subscriber that starts late reads the store's completion marker instead, which is written before
/// `.completed` is published. `latest` is the last event published (for observation in tests and diagnostics).
/// `@unchecked Sendable`: `last` and `continuations` are read and written only under `lock`; continuations are yielded
/// OUTSIDE it.
public final class InitialStateProgressFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var last: InitialStateProgress?
    private var continuations: [UUID: AsyncStream<InitialStateProgress>.Continuation] = [:]

    public init() {}

    /// The last event published, or nil when none was.
    public var latest: InitialStateProgress? {
        lock.withLock { last }
    }

    /// Announces `progress` to every subscriber.
    public func publish(_ progress: InitialStateProgress) {
        let targets = lock.withLock { () -> [AsyncStream<InitialStateProgress>.Continuation] in
            last = progress
            return Array(continuations.values)
        }
        for target in targets {
            target.yield(progress)
        }
    }

    /// The events from now on; unsubscribes when the stream is dropped.
    public func updates() -> AsyncStream<InitialStateProgress> {
        let (stream, continuation) = AsyncStream<InitialStateProgress>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let id = UUID()
        lock.withLock { continuations[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.lock.withLock { self?.continuations[id] = nil }
        }
        return stream
    }
}

/// The linked device's importer of the phone's initial state (MSGR-32.13-IOS, docs/linked-initial-state.md
/// "Consumer"): `EnvelopeProcessor` hands it the `snapshotChunk`s of device 1; it reassembles them in memory, decodes
/// the closed document strictly and writes it with ONE `LinkedStateImportStore` transaction.
///
/// Invariants:
/// - The pipeline is reassembly -> `LinkedInitialStateDecoder` -> `importInitialState`; bytes that do not decode (or a
///   store that cannot write) apply NOTHING, write no completion marker and publish `.rejected`.
/// - Reassembly is memory only: no staging file, no temp directory, no log. A crash mid-response loses the partial
///   chunks and the request timer re-asks.
/// - A chunk of a completed, superseded or older response is ignored, so a replay never imports twice.
public actor LinkedStateImporter: SnapshotChunkHandling {
    private let store: LinkedStateImportStore
    private let progress: InitialStateProgressFeed
    private var reassembly = LinkedStateReassembly()

    public init(store: LinkedStateImportStore, progress: InitialStateProgressFeed) {
        self.store = store
        self.progress = progress
    }

    public func receive(_ incoming: IncomingSnapshotChunk) async {
        guard let response = reassembly.accept(incoming.chunk) else {
            if let current = reassembly.progress {
                progress.publish(.receiving(received: current.received, total: current.total))
            }
            return
        }
        do {
            let data = try LinkedInitialStateDecoder.decode(response.bytes)
            try store.importInitialState(data, snapshotId: response.snapshotId, timestamp: response.timestamp)
            progress.publish(.completed)
        } catch {
            progress.publish(.rejected)
        }
    }
}
