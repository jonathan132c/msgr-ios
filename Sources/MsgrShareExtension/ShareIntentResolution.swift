import Foundation
import MsgrStorage

/// Where a share sheet launch goes (MSGR-28.1-IOS).
public enum ShareIntentRoute: Equatable, Sendable {
    /// A tapped direct-share suggestion naming a conversation the picker would list: share straight into it.
    case direct(String)
    /// No suggestion, or one naming a conversation that is gone, blocked or unknown (or a store that cannot be opened
    /// or read): the picker, exactly as without one.
    case picker
    /// The stored App lock is on (or unreadable): the picker's locked state; nothing is read or staged.
    case locked
}

/// Resolves a direct-share suggestion's conversation identifier — the opaque conversation id the app donated with
/// `INSendMessageIntent.conversationIdentifier` — against the App Group store (MSGR-28.1-IOS). Kept free of UIKit and
/// Intents so `swift test` drives it; the principal class reads the identifier from its extension context's intent.
///
/// Invariants:
/// - A suggestion is honoured only for a conversation the picker itself would list (`ConversationStore.shareTargets`:
///   accepted, not blocked), so the direct route can never reach a chat the picker could not.
/// - The stored App lock is obeyed first, as the picker obeys it: on or unreadable is `.locked`.
/// - Every other doubt — no identifier, a store that cannot be opened, share targets that cannot be read, an unknown or
///   deleted id — falls back to the picker; resolving never writes and never throws. Nothing here logs.
public enum ShareIntentResolution {
    /// The route for `identifier` over `opener`'s store. Opens the store (blocking): call it off the main thread.
    public static func route(identifier: String?, opener: ShareStoreOpener) -> ShareIntentRoute {
        guard let identifier, !identifier.isEmpty else { return .picker }
        // No store (the app was never set up here): the picker says so.
        guard let parts = try? opener.parts() else { return .picker }
        return route(
            identifier: identifier,
            appLock: { try parts.preferences.read().appLock },
            targets: { try parts.conversations.shareTargets() }
        )
    }

    /// The route for `identifier`, given the stored App lock and the picker's share targets (each read at most once,
    /// and not at all without an identifier).
    static func route(
        identifier: String?,
        appLock: () throws -> Bool,
        targets: () throws -> [ShareTarget]
    ) -> ShareIntentRoute {
        guard let identifier, !identifier.isEmpty else { return .picker }
        guard let locked = try? appLock() else { return .locked }
        guard !locked else { return .locked }
        guard let targets = try? targets(), targets.contains(where: { $0.id == identifier }) else { return .picker }
        return .direct(identifier)
    }
}
