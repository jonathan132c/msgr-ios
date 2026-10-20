import Foundation

/// A late peer's cleanup must not deactivate the audio session another call still owns.
public final class CallAudioSessionOwnership: @unchecked Sendable {
    private let lock = NSLock()
    private var owners: Set<UUID> = []
    private let activate: @Sendable () -> Void
    private let deactivate: @Sendable () -> Void

    /// Platform callbacks run under the ownership lock and must not call back into this object.
    public init(activate: @escaping @Sendable () -> Void, deactivate: @escaping @Sendable () -> Void) {
        self.activate = activate
        self.deactivate = deactivate
    }

    /// Transitions and their platform callbacks are serialized together, so release cannot overtake acquisition.
    public func acquire() -> UUID {
        lock.withLock {
            let token = UUID()
            let wasEmpty = owners.isEmpty
            owners.insert(token)
            if wasEmpty {
                activate()
            }
            return token
        }
    }

    /// Releasing an obsolete or already-closed peer is harmless; only the final owner deactivates audio.
    public func release(_ token: UUID) {
        lock.withLock {
            guard owners.remove(token) != nil else { return }
            if owners.isEmpty {
                deactivate()
            }
        }
    }
}
