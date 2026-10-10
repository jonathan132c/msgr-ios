/// The two privacy switches the messaging layer reads before it sends a read receipt or a typing indicator
/// (MSGR-4.6-IOS). Delivery receipts are never gated: they only say the ciphertext arrived.
///
/// Invariant: both default ON (`defaults`) until MSGR-4.8-IOS persists the user's choice; this type is only the value
/// that ticket's settings screen will store and the sender reads, so nothing here touches storage.
public struct PrivacyPreferences: Equatable, Hashable, Sendable {
    /// Whether viewing a conversation tells the sender which messages were read.
    public var readReceipts: Bool
    /// Whether typing in the composer tells the peer "is typing".
    public var typingIndicators: Bool

    public init(readReceipts: Bool, typingIndicators: Bool) {
        self.readReceipts = readReceipts
        self.typingIndicators = typingIndicators
    }

    /// Both on: what every device uses until MSGR-4.8-IOS lands the switches.
    public static let defaults = PrivacyPreferences(readReceipts: true, typingIndicators: true)
}
