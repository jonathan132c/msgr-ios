import Foundation
import MsgrCore

/// The one in-memory typing state per conversation (MSGR-22.4-IOS): conversationId → [aci: lastStartedAt], fed by the
/// typing documents the live `EnvelopeProcessor` decodes and read by BOTH the Chats tab and the conversation screen
/// (through the shell's `LiveChatListTyping` / `LiveConversationTyping`; neither feature module imports this one).
///
/// Invariants:
/// - An entry clears on that aci's `stopped`, when a message from that aci lands in that conversation (`stopped` too,
///   called by the processor after the message's transaction committed), or `TypingThrottle.incomingDisplay` (the
///   same 15 s MSGR-4.6-IOS uses, never a second constant) after its last `started` on the injected clock.
/// - Typers keep their start order: a refreshed `started` keeps its place; one that cleared and starts again goes last.
/// - Expiry is read lazily from `now` (`snapshot`), and every change — a start, a stop, an expiry — is announced once
///   on `changes()`; the expiry announcement waits on the injected `sleep`, so a test never races a real 15 s.
/// - In memory only: nothing is stored, sent or logged. Off-screen conversations only update this map.
public actor TypingState {
    /// How long a `started` stays live without a refresh.
    public static let expiry: TimeInterval = TypingThrottle.incomingDisplay

    /// One live typer of a conversation: its aci (lowercased) and its last `started`.
    public struct Typer: Equatable, Sendable {
        public let aci: String
        public internal(set) var lastStartedAt: Date
    }

    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var typers: [String: [Typer]] = [:]
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// One expiry wait per (conversation, aci), rescheduled on refresh and cancelled on `stopped`.
    private var expiries: [ExpiryKey: Expiry] = [:]

    private struct ExpiryKey: Hashable {
        let conversationID: String
        let aci: String
    }

    private struct Expiry {
        let token: UUID
        let task: Task<Void, Never>
    }

    /// `now` is the clock entries expire on; `sleep` waits out an entry's expiry before announcing it.
    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(for: .seconds(seconds))
        }
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// `aci` started typing in `conversationID` now.
    public func started(conversationID: String, aci: String) {
        let aci = aci.lowercased()
        let at = now()
        var list = live(conversationID, at: at)
        if let index = list.firstIndex(where: { $0.aci == aci }) {
            list[index].lastStartedAt = at
        } else {
            list.append(Typer(aci: aci, lastStartedAt: at))
        }
        typers[conversationID] = list
        announce()
        scheduleExpiry(ExpiryKey(conversationID: conversationID, aci: aci))
    }

    /// `aci` stopped typing in `conversationID`, or a message from it landed there.
    public func stopped(conversationID: String, aci: String) {
        let aci = aci.lowercased()
        let before = typers[conversationID] ?? []
        let list = live(conversationID, at: now()).filter { $0.aci != aci }
        typers[conversationID] = list.isEmpty ? nil : list
        cancelExpiry(ExpiryKey(conversationID: conversationID, aci: aci))
        if list.count != before.count {
            announce()
        }
    }

    /// The live typers per conversation, each list in start order; conversations with none are absent.
    public func snapshot() -> [String: [String]] {
        let at = now()
        var result: [String: [String]] = [:]
        for conversationID in Array(typers.keys) {
            let list = live(conversationID, at: at)
            typers[conversationID] = list.isEmpty ? nil : list
            if !list.isEmpty {
                result[conversationID] = list.map(\.aci)
            }
        }
        return result
    }

    /// `conversationID`'s live typers in start order, each with its last `started` (the conversation screen's read).
    public func typers(conversationID: String) -> [Typer] {
        live(conversationID, at: now())
    }

    /// Yields once at once (read `snapshot()` then) and again after every change, until the consumer stops iterating.
    public func changes() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        continuation.yield()
        return stream
    }

    // MARK: - Private

    /// `conversationID`'s typers still visible at `at`.
    private func live(_ conversationID: String, at: Date) -> [Typer] {
        (typers[conversationID] ?? []).filter { TypingThrottle.isIncomingVisible(since: $0.lastStartedAt, now: at) }
    }

    /// The expiry waits outstanding: at most one per (conversation, aci) entry, however fast it refreshes.
    var pendingExpiryCount: Int {
        expiries.count
    }

    /// Replaces the entry's expiry wait with a fresh one, so a refresh never leaves an extra sleeping task behind.
    private func scheduleExpiry(_ key: ExpiryKey) {
        expiries[key]?.task.cancel()
        let token = UUID()
        let sleep = sleep
        let task = Task { [weak self] in
            await sleep(Self.expiry)
            guard !Task.isCancelled else { return }
            await self?.expire(key, token: token)
        }
        expiries[key] = Expiry(token: token, task: task)
    }

    private func cancelExpiry(_ key: ExpiryKey) {
        expiries.removeValue(forKey: key)?.task.cancel()
    }

    /// The entry's current wait ended: drop it, then announce any expiry since the last change.
    private func expire(_ key: ExpiryKey, token: UUID) {
        if expiries[key]?.token == token {
            expiries[key] = nil
        }
        expire()
    }

    /// Announces once when an entry passed its expiry since the last change.
    private func expire() {
        let before = typers.values.reduce(0) { $0 + $1.count }
        let after = snapshot().values.reduce(0) { $0 + $1.count }
        if after != before {
            announce()
        }
    }

    private func announce() {
        for continuation in observers.values {
            continuation.yield()
        }
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
    }
}
