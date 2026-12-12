import Foundation
import Observation

/// The contact profile's state (MSGR-18.2-IOS): a view over the conversation it was opened from, never a second copy.
///
/// Invariants:
/// - Every value is read from the conversation's ONE observed snapshot (`ConversationModel.header`, whose `contact`
///   carries the profile name, username, timer, muted and block flags), so coming back from Verify safety number or
///   Disappearing messages — or a peer's change arriving — redraws the rows without any refresh here.
/// - Mute notifications writes only through `ConversationMessaging.setMuted` with the negation of the STORED flag; the
///   row then follows the next snapshot, never a local toggle. A write that throws sets `muteFailed`.
/// - Block runs the conversation's existing `block()` (the same seam call as the header's More menu) and only after
///   the confirmation dialog; Unblock is the existing `unblock()`, without one, like the blocked composer's Unblock.
/// - Voice and Video go through the conversation's own call actions, so they are live exactly where the header's call
///   buttons are (`ConversationModel.canStartVoiceCall`: accepted, unblocked, trusted 1:1) and disabled under a
///   changed safety number.
/// - Nothing here reaches the network or logs; the screen never holds an aci.
@Observable
@MainActor
public final class ContactProfileModel {
    /// The conversation the profile belongs to.
    public let conversation: ConversationModel
    /// The block confirmation dialog is up.
    public var isConfirmingBlock = false
    /// The last Mute notifications write threw; cleared by the next one.
    public private(set) var muteFailed = false
    /// MSGR-18.5-IOS: the nickname sheet is up.
    public var isEditingNickname = false
    /// The sheet's field: never more than `ContactNickname.maxLength` characters (`updateNicknameDraft`).
    public internal(set) var nicknameDraft = ""
    /// The last nickname save / removal threw; cleared by the next one.
    public internal(set) var nicknameFailed = false
    /// MSGR-11.141-IOS: a nickname save / removal is in flight; Save and Remove are refused (and drawn disabled) until
    /// it lands, so a pending write is never fired twice. Cleared when the write returns or throws.
    public internal(set) var isWritingNickname = false
    /// MSGR-33.10-IOS: the Require screenshot blocking value an in-flight change asked for (nil = the stored one).
    public internal(set) var screenshotOverride: Bool?
    /// MSGR-33.10-IOS: the last requirement change threw; cleared by the next one.
    public internal(set) var screenshotFailed = false

    public init(conversation: ConversationModel) {
        self.conversation = conversation
    }

    /// The displayed name (the conversation title, "Unknown" without one).
    public var name: String {
        conversation.header.name
    }

    /// Whether the title shows the accent verified check and the Verify row reads Verified.
    public var isVerified: Bool {
        conversation.header.isVerified
    }

    /// The stored details the rows read.
    public var details: ContactProfileDetails {
        conversation.header.contact
    }

    /// The Profile name row's value; nil hides the row.
    public var profileName: String? {
        ContactProfilePresenter.rowValue(details.profileName)
    }

    /// The Username row's value (`name.NN`); nil hides the row.
    public var username: String? {
        ContactProfilePresenter.rowValue(details.username)
    }

    public var timerValue: String {
        ContactProfilePresenter.timerValue(seconds: details.timerSeconds)
    }

    public var verifyValue: String {
        ContactProfilePresenter.verifyValue(isVerified: isVerified)
    }

    public var muteValue: String {
        ContactProfilePresenter.muteValue(isMuted: details.isMuted)
    }

    /// Shown under the settings card while muted: the flag is stored, but notifications are not silenced yet.
    public var muteNote: String? {
        ContactProfilePresenter.muteNote(name: name, isMuted: details.isMuted)
    }

    public var blockButtonTitle: String {
        ContactProfilePresenter.blockButtonTitle(name: name, isBlocked: details.isBlocked)
    }

    /// Voice and Video: the header's own gate.
    public var canCall: Bool {
        conversation.canStartVoiceCall
    }

    /// Disappearing messages opens the timer screen exactly where the header's timer button does: not in a pending
    /// request and not while blocked (a timer change is a message to the peer).
    public var canChangeTimer: Bool {
        conversation.composerMode != .messageRequest && conversation.composerMode != .blocked
    }

    /// The outcome of the last block / unblock, or nil (the conversation's own notice).
    public var notice: String? {
        conversation.requestNotice
    }

    // MARK: Lifecycle

    /// The profile came on screen. Pushing it fires the conversation screen's `onDisappear`, which stops the
    /// conversation's observation; the profile restarts it (idempotent while one runs), so Mute, Block and a return
    /// from Verify safety number or Disappearing messages redraw from the store.
    public func screenAppeared() {
        conversation.start()
    }

    /// The profile went away. Stops the observation only when the conversation is not on screen either (a screen the
    /// profile pushed, or a teardown such as the app lock); popping back to the conversation keeps it running, and the
    /// conversation's own `onAppear` restarts it whichever of the two fires first.
    public func screenDisappeared() {
        guard !conversation.isVisible else { return }
        conversation.stop()
    }

    // MARK: Actions

    /// Mute notifications: stores the negation of the stored flag through the seam.
    @discardableResult
    public func toggleMute() -> Task<Void, Never> {
        muteFailed = false
        let muted = !details.isMuted
        let messaging = conversation.messaging
        let conversationID = conversation.conversationID
        return Task { [weak self] in
            do {
                try await messaging.setMuted(conversationID: conversationID, muted: muted)
            } catch {
                self?.muteFailed = true
            }
        }
    }

    /// The Block / Unblock button: Block asks first (`isConfirmingBlock`); Unblock runs at once.
    public func blockButtonTapped() {
        if details.isBlocked {
            conversation.unblock()
        } else {
            isConfirmingBlock = true
        }
    }

    /// The confirmation's Block: the conversation's existing block flow.
    public func confirmBlock() {
        isConfirmingBlock = false
        guard !details.isBlocked else { return }
        conversation.block()
    }

    /// The confirmation was dismissed: nothing is written.
    public func cancelBlock() {
        isConfirmingBlock = false
    }

    /// Voice: the header's Voice call (nothing when it is not offered).
    public func startVoiceCall() {
        guard canCall else { return }
        let conversation = conversation
        Task { await conversation.startVoiceCall() }
    }

    /// Video: the header's Video call (nothing when it is not offered).
    public func startVideoCall() {
        guard canCall else { return }
        let conversation = conversation
        Task { await conversation.startVideoCall() }
    }

    /// The Verify safety number screen's model (the existing screen, MSGR-2.7-IOS).
    public func makeSafetyNumberModel() -> SafetyNumberModel {
        conversation.makeSafetyNumberModel()
    }

    /// The Disappearing messages screen's model (the existing screen, MSGR-5.3-IOS); its Back returns to the profile,
    /// so it is labelled "Back to contact profile".
    public func makeTimerModel() -> TimerModel {
        conversation.makeTimerModel(backLabel: ContactProfilePresenter.pushedScreenBackLabel)
    }
}
