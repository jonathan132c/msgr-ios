import Foundation

/// The history archive's one-time key, held where it can be zeroed (MSGR-32.14-IOS, docs/history-transfer.md
/// "Consumer").
///
/// Invariants:
/// - The 32 bytes live in a buffer this object allocates itself, never in a `Data` it keeps: `wipe()` overwrites them
///   with `memset_s` (which the optimizer may not drop) and frees the buffer, and the key is unusable afterwards
///   (`withBytes` returns nil).
/// - Memory only: never stored, serialized, logged or described (the description is redacted, the mirror is empty).
/// - The importer wipes it on every exit — success, failure, expiry and cancellation alike. A `Data` copy made for a
///   part-key derivation (`withBytes`) is a transient the caller drops at once; Swift cannot guarantee those are
///   zeroed, which is why the importer derives part keys from it and keeps no other copy.
public final class OneTimeArchiveKey: @unchecked Sendable, CustomStringConvertible, CustomReflectable {
    private let lock = NSLock()
    private var buffer: UnsafeMutableRawBufferPointer?

    /// A copy of `key` (the decision's `archiveKey`); the caller drops its own immediately.
    public init(copying key: Data) {
        let allocated = UnsafeMutableRawBufferPointer.allocate(byteCount: key.count, alignment: 1)
        key.copyBytes(to: allocated)
        buffer = allocated
    }

    deinit {
        wipe()
    }

    /// Whether the bytes were zeroed and freed.
    public var isWiped: Bool {
        lock.withLock { buffer == nil }
    }

    /// `body` with the key's bytes, or nil once wiped.
    func withBytes<Result>(_ body: (Data) throws -> Result) rethrows -> Result? {
        try lock.withLock {
            guard let buffer else { return nil }
            return try body(Data(buffer))
        }
    }

    /// Zeroes and frees the key. Safe to call again.
    public func wipe() {
        lock.withLock {
            guard let buffer else { return }
            if let base = buffer.baseAddress {
                _ = memset_s(base, buffer.count, 0, buffer.count)
            }
            buffer.deallocate()
            self.buffer = nil
        }
    }

    public var description: String {
        "OneTimeArchiveKey(<redacted>)"
    }

    public var customMirror: Mirror {
        Mirror(self, children: [], displayStyle: .class)
    }
}
