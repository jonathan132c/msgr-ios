/// The Privacy screen's preferences (MSGR-4.8-IOS), persisted as the one typed row of the encrypted store's
/// `preferences` table (MsgrStorage's `v7_preferences`). The messaging layer reads `readReceipts` and
/// `typingIndicators` before it sends a read receipt or a typing indicator (MSGR-4.6-IOS); delivery receipts are never
/// gated, they only say the ciphertext arrived.
///
/// Invariants:
/// - `defaults` is what a fresh install stores: read receipts and typing indicators on, number visible to nobody,
///   app lock off, screenshots blocked, calls not forced through the relay, no registration lock, findable by
///   number by everyone (the server's own default since its first migration, MSGR-2.3-SERVER), new chats start
///   with disappearing messages Off, and Generate preview is offered (MSGR-5.13-IOS).
/// - `registrationLockOn` is only the last answer the server confirmed for `PUT`/`DELETE /accounts/registration-lock`;
///   the PIN itself is never part of this type, so it can never be persisted.
/// - Pure value: nothing here touches storage.
public struct PrivacyPreferences: Equatable, Hashable, Sendable {
    /// Whether viewing a conversation tells the sender which messages were read.
    public var readReceipts: Bool
    /// Whether typing in the composer tells the peer "is typing".
    public var typingIndicators: Bool
    /// Who can see this account's number (local in P0).
    public var numberVisibility: NumberVisibility
    /// Whether device-owner authentication is required at launch and after more than 30 s in the background.
    public var appLock: Bool
    /// Whether sensitive screens (`SensitiveScreen`) are hidden from screenshots and screen recording.
    public var blockScreenshots: Bool
    /// Whether calls always go through the relay (stored now, consumed by MSGR-8.3-IOS).
    public var alwaysRelayCalls: Bool
    /// Whether the server last confirmed a registration-lock PIN as set (never the PIN).
    public var registrationLockOn: Bool
    /// Who can find this account by number through contact discovery (MSGR-2.9-IOS); sent as
    /// `PUT /accounts/discoverability`.
    public var findByNumber: FindByNumber
    /// The disappearing-message timer a NEW conversation starts with (MSGR-5.3-IOS), in seconds; 0 is Off.
    public var defaultTimerSeconds: Int
    /// Whether the composer offers Generate preview for a draft's first https link (MSGR-5.13-IOS). On by default: the
    /// explicit Generate preview tap is the per-message consent to fetch, and nothing is ever fetched without it. A
    /// reader that cannot read the stored choice treats it as OFF (no fetch).
    public var linkPreviews: Bool
    /// Share and view stories. Off also clears stories atomically with the persisted receive gate.
    public var stories: Bool

    public init(
        readReceipts: Bool,
        typingIndicators: Bool,
        numberVisibility: NumberVisibility = .nobody,
        appLock: Bool = false,
        blockScreenshots: Bool = true,
        alwaysRelayCalls: Bool = false,
        registrationLockOn: Bool = false,
        findByNumber: FindByNumber = .everyone,
        defaultTimerSeconds: Int = DisappearingTimer.off,
        linkPreviews: Bool = true,
        stories: Bool = true
    ) {
        self.stories = stories
        self.linkPreviews = linkPreviews
        self.readReceipts = readReceipts
        self.typingIndicators = typingIndicators
        self.numberVisibility = numberVisibility
        self.appLock = appLock
        self.blockScreenshots = blockScreenshots
        self.alwaysRelayCalls = alwaysRelayCalls
        self.registrationLockOn = registrationLockOn
        self.findByNumber = findByNumber
        self.defaultTimerSeconds = defaultTimerSeconds
    }

    /// A fresh install's choices (the Privacy artboard's switches, with app lock off so a new install never locks).
    public static let defaults = PrivacyPreferences(
        readReceipts: true,
        typingIndicators: true,
        numberVisibility: .nobody,
        appLock: false,
        blockScreenshots: true,
        alwaysRelayCalls: false,
        registrationLockOn: false,
        findByNumber: .everyone,
        defaultTimerSeconds: DisappearingTimer.off,
        linkPreviews: true
    )
}
