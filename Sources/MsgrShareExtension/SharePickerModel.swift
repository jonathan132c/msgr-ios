import Foundation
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
///   listed) minus blocked ones, read once, off the main actor, through `ConversationStore` — no network, no logging.
/// - A store that cannot be opened or read (the app was never set up on this phone, or it is locked) shows
///   `.unavailable`, never an empty list that looks like "no chats".
/// - Choosing a row or Cancel is answered once; the extension's principal class does the rest (`ShareFlow`).
@Observable
@MainActor
public final class SharePickerModel {
    public enum State: Equatable, Sendable {
        case loading
        case ready([SharePickerRow])
        case unavailable
        /// A conversation was chosen; the share is being written.
        case sending
        /// The chosen share was refused or failed; the text says why. Nothing was written.
        case failed(String)
    }

    public private(set) var state: State = .loading
    /// Called once with the chosen conversation's id.
    public var onChoose: @MainActor (String) -> Void = { _ in }
    /// Called once when the user cancels.
    public var onCancel: @MainActor () -> Void = {}
    /// Called once when the user dismisses a failed share's notice.
    public var onDismiss: @MainActor () -> Void = {}

    private let readRows: @Sendable () throws -> [SharePickerRow]
    private var answered = false
    private var dismissed = false

    /// `conversations` opens (or hands back) the store; nil when the extension could not open one.
    public init(conversations: (@Sendable () throws -> ConversationStore)?) {
        readRows = {
            guard let conversations else { throw MsgrStorageError.databaseMissing }
            return try Self.rows(from: conversations().snapshot(ChatListQuery()))
        }
    }

    /// Reads the conversations off the main actor.
    public func load() async {
        let readRows = readRows
        let rows = try? await Task.detached { try readRows() }.value
        guard state == .loading else { return }
        state = rows.map(State.ready) ?? .unavailable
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

    /// The picker's rows: the chat list's entries minus blocked conversations, in the chat list's order.
    nonisolated static func rows(from snapshot: ChatListSnapshot) -> [SharePickerRow] {
        snapshot.entries.filter { !$0.isBlocked }.map { entry in
            let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return SharePickerRow(id: entry.id, name: title.isEmpty ? SharePickerRow.unknownName : title)
        }
    }
}
