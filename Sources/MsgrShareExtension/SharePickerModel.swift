import Foundation
import MsgrCore
import MsgrStorage
import Observation

/// One conversation the share sheet's picker offers (MSGR-28.4-IOS): its id and the name it shows — the conversation
/// title, trimmed, or "Unknown" — never a number or aci, which it never receives.
public struct SharePickerRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    /// The fallback name of a conversation without a usable title (the chat list's rule).
    public static let unknownName = "Unknown"
}

/// The share sheet's conversation picker (MSGR-28.4-IOS), over the app's encrypted store in the App Group container.
///
/// Invariants:
/// - It lists exactly the chat list's conversations (pinned first, then most recent; message requests are never
///   listed) minus blocked ones, read once, off the main actor, through `ConversationStore.shareTargets` (ids and
///   titles only, no avatar) — no network, no logging.
/// - A store that cannot be opened or read (the app was never set up on this phone, or it is locked) shows
///   `.unavailable`, never an empty list that looks like "no chats".
/// - The stored App lock is obeyed like the Notification Service Extension obeys it: while it is on — or cannot be
///   read — the picker is `.locked`, no conversation is read and none can be chosen (so nothing can be staged).
/// - The stored Block screenshots preference is published as `blockScreenshots` (unreadable = on) for the view's
///   sensitive-screen container.
/// - Choosing a row or Cancel is answered once; the extension's principal class does the rest (`ShareFlow`).
@Observable
@MainActor
public final class SharePickerModel {
    public enum State: Equatable, Sendable {
        case loading
        case ready([SharePickerRow])
        case unavailable
        /// App lock is on (or unreadable): nothing listed, nothing choosable.
        case locked
        /// A conversation was chosen; the share is being written.
        case sending
        /// The chosen share was refused or failed; the text says why. Nothing was written.
        case failed(String)
    }

    public private(set) var state: State = .loading
    /// Whether screenshots of the picker are blocked: the stored preference once read, on until then and when it
    /// cannot be read.
    public private(set) var blockScreenshots = true
    /// Called once with the chosen conversation's id.
    public var onChoose: @MainActor (String) -> Void = { _ in }
    /// Called once when the user cancels.
    public var onCancel: @MainActor () -> Void = {}
    /// Called once when the user dismisses a failed share's notice.
    public var onDismiss: @MainActor () -> Void = {}

    /// What the detached load settled on.
    struct Loaded: Sendable {
        let state: State
        let blockScreenshots: Bool
    }

    private let read: @Sendable () -> Loaded
    private var answered = false
    private var dismissed = false

    /// `conversations` opens (or hands back) the store; nil when the extension could not open one. `preferences` reads
    /// the stored preferences from that store; nil, or a throw, reads as App lock on.
    public init(
        conversations: (@Sendable () throws -> ConversationStore)?,
        preferences: (@Sendable () throws -> PrivacyPreferences)?
    ) {
        read = {
            guard let conversations, let store = try? conversations() else {
                return Loaded(state: .unavailable, blockScreenshots: true)
            }
            guard let stored = try? preferences?() else { return Loaded(state: .locked, blockScreenshots: true) }
            guard !stored.appLock else { return Loaded(state: .locked, blockScreenshots: stored.blockScreenshots) }
            guard let targets = try? store.shareTargets() else {
                return Loaded(state: .unavailable, blockScreenshots: stored.blockScreenshots)
            }
            return Loaded(state: .ready(Self.rows(from: targets)), blockScreenshots: stored.blockScreenshots)
        }
    }

    /// Reads the App lock and the conversations off the main actor.
    public func load() async {
        let read = read
        let loaded = await Task.detached { read() }.value
        guard state == .loading else { return }
        blockScreenshots = loaded.blockScreenshots
        state = loaded.state
    }

    /// Whether the header's Cancel is offered: not while a chosen share is being written (it can no longer be
    /// cancelled) nor on a failed share's notice (Done answers that).
    public var showsCancel: Bool {
        switch state {
        case .sending, .failed: false
        case .loading, .ready, .unavailable, .locked: true
        }
    }

    /// The user picked `conversationID`.
    public func choose(_ conversationID: String) {
        guard !answered, case let .ready(rows) = state, rows.contains(where: { $0.id == conversationID }) else {
            return
        }
        answered = true
        state = .sending
        onChoose(conversationID)
    }

    /// The user tapped Cancel.
    public func cancel() {
        guard !answered else { return }
        answered = true
        onCancel()
    }

    /// The chosen share could not be written: show why instead of closing silently.
    public func shareFailed(_ error: ShareOutboxError) {
        answered = true
        state = .failed(Self.failureText(for: error))
    }

    /// The user dismissed a failed share's notice.
    public func dismissFailure() {
        guard case .failed = state, !dismissed else { return }
        dismissed = true
        onDismiss()
    }

    /// What a failed share tells the user. Payload-free, like the error.
    nonisolated static func failureText(for error: ShareOutboxError) -> String {
        switch error {
        case .tooLarge:
            "This photo is too large to share."
        case .conversationNotFound:
            "That chat is no longer available."
        case .nothingToShare:
            "msgr can't share this item."
        case .cancelled, .failed:
            "Couldn't add this to the chat. Try again."
        }
    }

    /// The picker's rows: the share targets (the chat list minus blocked conversations), in that order, named by their
    /// trimmed title or "Unknown".
    nonisolated static func rows(from targets: [ShareTarget]) -> [SharePickerRow] {
        targets.map { target in
            let title = target.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return SharePickerRow(id: target.id, name: title.isEmpty ? SharePickerRow.unknownName : title)
        }
    }
}
