import Foundation
import MsgrAPI
import MsgrProtocol

/// How the linked iPad's wait for the phone's history decision ended (MSGR-32.14-IOS). Payload-free, and the exits are
/// kept apart on purpose: a timer, the user, the transport and a refused frame are four different stories.
enum HistoryImportState: Equatable, Sendable {
    /// Waiting for the decision frame on the retained provisioning socket.
    case waiting
    /// A Transfer decision is held in memory until the initial state has landed.
    case holding
    /// The importer is running.
    case importing
    /// `decisionWait` passed with no decision. The phone's Cancel sends nothing, so this is also how that looks here.
    case timedOut
    /// An explicit `stop()` (unlink, wipe, re-register).
    case stopped
    /// The socket ended before a decision: closed by the server, a transport failure or the address timing out.
    case closed
    /// A frame arrived but is not a decision for this iPad (wrong key, tampered, another account / device / session,
    /// malformed) — or the key had already been used.
    case refused
    /// The phone's owner chose Start fresh: nothing is imported, the importer is never built.
    case startFresh
    /// The importer finished (it may have imported nothing: see the outcome).
    case finished(HistoryImportOutcome)

    var isTerminal: Bool {
        switch self {
        case .waiting, .holding, .importing: false
        default: true
        }
    }
}

/// The linked iPad's history import, from the hand-off to the importer (MSGR-32.14-IOS, docs/history-transfer.md
/// "Consumer").
///
/// Invariants:
/// - It starts waiting for the phone's decision AT ONCE on the retained socket, racing an injected timer of
///   `decisionWait` (15 minutes, the desktop's `decisionWaitMs`); the phone's decision may arrive before, during or
///   after the initial state.
/// - A Transfer decision is held in memory (its archive key already moved into a wipeable `OneTimeArchiveKey`) until
///   `initialStateCompleted()`, and only then does the importer run — the history never lands before the initial
///   state, and the store re-checks that itself. Start fresh ends here: the importer factory is never called.
/// - Every exit cancels the socket and discards the link-session key; a held key is wiped on `stop()`.
/// - Nothing here logs, and no outcome carries a key, id or byte.
@MainActor
final class HistoryImportCoordinator {
    /// The desktop's decision wait.
    static let decisionWait: Duration = .seconds(15 * 60)

    private(set) var state: HistoryImportState = .waiting {
        didSet { observer?(state) }
    }

    /// Told every state change (the DEBUG UI-test probe and the tests); nil in production.
    var observer: (@MainActor (HistoryImportState) -> Void)?

    private let handoff: HistoryHandoff
    private let sleep: @Sendable (Duration) async throws -> Void
    private let makeImporter: @MainActor (Int64) -> HistoryImporter?
    private var held: (decision: HistoryImportDecision, key: OneTimeArchiveKey)?
    private var initialStateDone = false
    private var waiting: Task<Void, Never>?
    private var importing: Task<Void, Never>?

    /// `makeImporter` is the importer factory (nil when the store is unavailable); it receives this iPad's own link
    /// start. `sleep` is the decision timer (tests inject a controllable one).
    init(
        handoff: HistoryHandoff,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        makeImporter: @escaping @MainActor (Int64) -> HistoryImporter?
    ) {
        self.handoff = handoff
        self.sleep = sleep
        self.makeImporter = makeImporter
    }

    /// Starts waiting for the decision (a no-op once started).
    func start() {
        guard waiting == nil, state == .waiting else { return }
        waiting = Task { [weak self] in await self?.awaitDecision() }
    }

    /// The initial state's completion marker landed (or was already there): a held Transfer decision runs now.
    func initialStateCompleted() {
        initialStateDone = true
        runIfReady()
    }

    /// The explicit stop: whatever is pending ends as `.stopped`; a held key is wiped. An import already underway is
    /// cancelled and its outcome is `.stopped` too.
    func stop() {
        guard !state.isTerminal else { return }
        waiting?.cancel()
        importing?.cancel()
        end(.stopped)
    }

    /// Suspends until the decision wait and any import it started have ended (tests; a bounded, signalled finish).
    func settled() async {
        await waiting?.value
        await importing?.value
    }

    // MARK: - Waiting

    private enum Race: Sendable {
        case frame(ProvisioningEnvelopeBody)
        case failed(ProvisioningSocketFailure)
        case timer
    }

    private func awaitDecision() async {
        let channel = handoff.channel
        let wait = Self.decisionWait
        let sleep = sleep
        let (stream, continuation) = AsyncStream.makeStream(of: Race.self)
        let reader = Task {
            do throws(ProvisioningSocketFailure) {
                try await continuation.yield(.frame(channel.envelope()))
            } catch {
                continuation.yield(.failed(error))
            }
        }
        let timer = Task {
            if await (try? sleep(wait)) != nil {
                continuation.yield(.timer)
            }
        }
        var first: Race?
        for await race in stream {
            first = race
            break
        }
        reader.cancel()
        timer.cancel()
        guard !Task.isCancelled, !state.isTerminal, let first else { return }
        switch first {
        case .timer: end(.timedOut)
        case .failed(.malformed): end(.refused)
        case .failed: end(.closed)
        case let .frame(body): decide(body)
        }
    }

    private func decide(_ body: ProvisioningEnvelopeBody) {
        guard let plaintext = handoff.key.open(body, expecting: handoff.binding) else {
            end(.refused)
            return
        }
        guard let archive = plaintext.archive, let decision = HistoryImportDecision(plaintext) else {
            end(.startFresh)
            return
        }
        // The decision has served: the socket and the link-session key are done, whatever happens to the import.
        handoff.channel.cancel()
        held = (decision, OneTimeArchiveKey(copying: archive.archiveKey))
        state = .holding
        runIfReady()
    }

    // MARK: - Importing

    private func runIfReady() {
        guard initialStateDone, state == .holding, let held, importing == nil else { return }
        guard let importer = makeImporter(handoff.linkStartedAt) else {
            end(.finished(.storeFailed))
            return
        }
        state = .importing
        self.held = nil
        importing = Task { [weak self] in
            let outcome = await importer.run(held.decision, key: held.key)
            self?.importFinished(outcome)
        }
    }

    private func importFinished(_ outcome: HistoryImportOutcome) {
        guard state == .importing else { return }
        end(.finished(outcome))
    }

    // MARK: - Exit

    /// The one exit: cancels the socket, discards the link-session key, wipes a held archive key and records `state`.
    private func end(_ state: HistoryImportState) {
        handoff.channel.cancel()
        handoff.key.discard()
        held?.key.wipe()
        held = nil
        self.state = state
    }
}
