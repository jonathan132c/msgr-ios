import Foundation
import MsgrCore
import MsgrStorage
import Observation

/// The conversation screen's state (MSGR-4.6-IOS): the header, the message rows and the peer's typing row, kept live
/// by `MessageStore.conversation` (GRDB `ValueObservation` inside MsgrStorage), plus the composer's draft and quote.
///
/// Invariants:
/// - Read receipts: while the screen is visible AND the app is active, every change to the set of unread incoming
///   texts calls `messaging.conversationViewed` once (the messaging layer applies the Read receipts preference).
/// - Typing: composer changes run through `TypingThrottle` (started at most every 10 s, stopped after 5 s idle, on send
///   and when the draft is cleared); an incoming `started` shows for 15 s, then clears even without a `stopped`. With
///   the shared typing state installed (MSGR-22.4-IOS, `ConversationModel+SharedTyping`) the row reads only it.
/// - Safety numbers (MSGR-2.7-IOS): while the peer's identity key changed and the user has not accepted it
///   (`ConversationSnapshot.safetyNumberChanged`), `isSendBlocked` is true and `send()` sends nothing and keeps the
///   draft; `acceptSafetyNumber()` accepts through the `SafetyNumberVerifying` seam, and the next snapshot unblocks.
///   An accept that throws sets `acceptFailed` (the banner says so); the next accept, or an unblocked snapshot, clears
///   it, so it never outlives the change it reported.
/// - Message requests and blocks (MSGR-5.7-IOS): `composerMode` follows the snapshot — a blocked peer shows "You
///   blocked this person · Unblock" (even on a still-pending request) and a pending request Accept / Block / Report
///   instead of the composer; while either holds, `send()` sends nothing and the screen never reports itself viewed
///   (no read receipt), and the messaging layer refuses typing and receipts too. Reactions, edits and pins go
///   through the seam (`ConversationModel+Interactions`).
/// - Nothing here reaches the network or logs: sending goes through the injected `ConversationMessaging`.
/// - The store is opened lazily by the injected factory on `start()`; a failure is `.failed`, retried by the next
///   `start()`.
/// - Attachments (MSGR-5.5-IOS, `ConversationModel+Attachments`): a file over the cap is refused here ("This file is
///   too large") before anything reaches the messaging layer; decrypted files come only through the local
///   `ConversationAttachmentAccess`; a view-once photo is consumed as its viewer opens; each `start()` asks the
///   messaging layer once to fetch the conversation's pending downloads.
/// - Image viewer (MSGR-5.9-IOS): only a stored, non-view-once photo, never consumed; closed by `stop()` and by any
///   snapshot that no longer holds it (expiry, Delete for me).
/// - Link previews (MSGR-5.13-IOS, `ConversationModel+LinkPreview`): since MSGR-5.20-IOS the card for the draft's first
///   https link is built automatically once the link stayed put for the debounce, and only with the preference on;
///   Remove, a changed link and `stop()` cancel the wait and the fetch; Send never waits for one.
@Observable
@MainActor
public final class ConversationModel {
    /// Where the screen is.
    public enum Phase: Equatable, Sendable {
        case loading
        case ready
        case failed
    }

    public let conversationID: String
    public private(set) var phase: Phase = .loading
    public private(set) var conversationRemoved = false
    public private(set) var header = ConversationHeaderContent(
        name: "",
        initials: "",
        tintIndex: 0,
        isVerified: false,
        subtitle: ""
    )
    public internal(set) var rows: [ConversationRow] = []
    /// The gap above each row (`ConversationStyle.topGaps(rows:)`), derived once per snapshot alongside `rows` so the
    /// message list's body never rebuilds the whole-history dictionary on a re-render (MSGR-11.47-IOS).
    public internal(set) var rowTopGaps: [ConversationRow.ID: CGFloat] = [:]
    /// The day-and-time label above a row after a long pause or first (MSGR-34.2-IOS), derived with `rowTopGaps`.
    public internal(set) var rowTimeLabels: [ConversationRow.ID: ConversationTimeLabel] = [:]
    /// "Mara is typing" while the peer's last `started` is under 15 s old; nil otherwise.
    public internal(set) var typingText: String?
    /// The reply the next send quotes (set by swiping a bubble), or nil.
    public internal(set) var quote: QuoteDraft?
    /// The last send threw (the screen shows "Message not sent."); cleared by the next send.
    public internal(set) var sendFailed = false
    /// The peer's safety number changed and was not accepted yet: the composer shows the change and "Accept new safety
    /// number" instead of Send.
    public private(set) var isSendBlocked = false
    /// The last "Accept new safety number" threw (the blocked banner shows "Could not save. Try again."); cleared by
    /// the next accept and once the snapshot is no longer blocked.
    public internal(set) var acceptFailed = false
    /// What replaces the composer (MSGR-5.7-IOS).
    public private(set) var composerMode = ComposerMode.compose
    /// The pinned banner ("Pinned: <text>", "1 of 3"), or nil without pins (MSGR-5.7-IOS).
    public internal(set) var pinnedBanner: PinnedBannerContent?
    /// The own message the composer is editing (its draft replaces the body on Send), or nil.
    public internal(set) var editingMessageID: String?
    /// A one-line notice under the list: Report's "Blocked and removed. …", or that a request action failed.
    public internal(set) var requestNotice: String?
    /// The last reaction, edit, pin or delete could not be completed.
    public internal(set) var interactionFailed = false
    /// The STORED chat background photo (MSGR-29.2-IOS, `ConversationModel+ChatBackground`): the snapshot's
    /// `chatBackground`, nil for the default background.
    public internal(set) var chatBackground: Data?
    /// The latest chat background change could not be applied (MSGR-11.202-IOS): shown under the header beside the
    /// change's progress, never in the message list, so a reader of older messages still sees it.
    public internal(set) var chatBackgroundFailed = false
    var isChatBackgroundLoading = false
    /// The pending change's latest action is Remove photo, so the progress reads "Removing" (MSGR-11.202-IOS).
    var isChatBackgroundRemoving = false
    /// Whether a background long-press is showing the Choose and Remove options.
    public var isChatBackgroundFlowPresented = false
    var isChatBackgroundPickerPresented = false
    @ObservationIgnored let chatBackgroundChanges: ChatBackgroundChanges

    // MARK: Message motion (MSGR-21.2-IOS, `ConversationModel+Motion`)

    /// The entrance each newly arrived row is running, by row id; a row at rest has none (and no `TimelineView`).
    var rowEntrances: [ConversationRow.ID: MessageEntrance] = [:]
    /// The typing row fading out before a received bubble, or nil.
    var typingFade: TypingFade?
    @ObservationIgnored var motion = ConversationMotionBookkeeping()
    /// Rows published by send() before the messaging layer's store observation catches up, reconciled by ID.
    @ObservationIgnored var pendingTextRows: [ConversationRow] = []

    // MARK: Attachments (MSGR-5.5-IOS)

    /// The file picked from the library, the camera or Files, shown in the preview sheet until sent or cancelled.
    public internal(set) var attachmentDraft: AttachmentDraft?
    /// The preview sheet's View once toggle (images only).
    public var attachmentViewOnce = false
    var attachmentActivity = AttachmentActivity()
    /// The voice recorder's state.
    public internal(set) var recording: RecordingState = .idle
    /// Each voice message's chosen speed (1x until its chip is tapped).
    public internal(set) var playbackSpeeds: [String: PlaybackSpeed] = [:]
    /// Waveforms computed this session, by message id (stored ones come with the row).
    public internal(set) var waveforms: [String: [UInt8]] = [:]
    /// The view-once photo on screen, or nil.
    public internal(set) var viewOnce: ViewOncePresentation?
    /// The photo the image viewer shows, and its state (MSGR-5.9-IOS, `ConversationModel+ImageViewer`).
    public internal(set) var imageViewer: ImageViewerPresentation?
    public internal(set) var imageViewerContent = ImageViewerContent.loading

    // MARK: Link previews (MSGR-5.13-IOS, `ConversationModel+LinkPreview`)

    /// The composer's preview card for the draft's first https link.
    public internal(set) var linkPreview = LinkPreviewComposerState.idle
    /// Whether "Generate link previews" is on (read by every `start()`); a card is built only then.
    public internal(set) var linkPreviewsEnabled = false
    /// The running preview fetch, cancelled by Remove, a changed link and `stop()`.
    @ObservationIgnored var linkPreviewFetch: Task<Void, Never>?
    /// MSGR-5.20-IOS: the debounce before the automatic fetch, restarted by every draft edit and cancelled by Remove,
    /// Send and `stop()`.
    @ObservationIgnored var linkPreviewAutoGenerate: Task<Void, Never>?

    /// The composer's text. Changing it drives the outgoing typing indicator and drops a card whose link left it.
    public var draft = "" {
        didSet {
            if draft != oldValue {
                noteComposerEdited()
                composerChanged()
                linkPreviewDraftChanged(from: oldValue)
            }
        }
    }

    /// MSGR-4.26-IOS: the stored draft's bookkeeping (`ConversationModel+Draft`); nothing on screen reads it.
    var draftState = DraftState()

    /// The group's member names (this account excluded), loaded once the snapshot says it is a group (MSGR-6.3-IOS).
    public internal(set) var rosterNames: [String] = []

    /// Whether the conversation is on screen (set by the view's appear / disappear).
    public var isVisible = false {
        didSet { reportViewedIfNeeded() }
    }

    /// Whether the app is in the foreground (fed from `scenePhase`).
    public var isAppActive = false {
        didSet { reportViewedIfNeeded() }
    }

    public var deviceBlocksScreenshots = false {
        didSet { reportViewedIfNeeded() }
    }

    @ObservationIgnored private let makeStore: @Sendable () throws(MsgrStorageError) -> MessageStore
    @ObservationIgnored let messaging: any ConversationMessaging
    @ObservationIgnored let attachmentAccess: any ConversationAttachmentAccess
    @ObservationIgnored let recorder: (any VoiceRecording)?
    /// The in-flight `recorder.start()`: a stop or cancel awaits it, so a release before start completes still stops.
    @ObservationIgnored var recordingStart: Task<Void, Never>?
    @ObservationIgnored var imageLoad: Task<Void, Never>?
    @ObservationIgnored let safetyNumbers: any SafetyNumberVerifying
    @ObservationIgnored let groups: any GroupManaging
    @ObservationIgnored var rosterLoaded = false
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored let presenter: ConversationPresenter
    @ObservationIgnored let timeLabels: ConversationTimeLabelFormatter
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored var typingExpiry: Task<Void, Never>?
    @ObservationIgnored private var idleStop: Task<Void, Never>?
    @ObservationIgnored private var throttle = TypingThrottle()
    @ObservationIgnored private(set) var snapshot: ConversationSnapshot?
    @ObservationIgnored var reportedUnread: Set<String> = []
    /// MSGR-22.4-IOS: the process's ONE typing state (nil: the stored `typingSince`), its latest value and reader.
    @ObservationIgnored let typingSource: (any ConversationTypingObserving)?
    @ObservationIgnored var sharedTyping: ConversationTyping?
    @ObservationIgnored var sharedTypingClearedAt: Date?
    @ObservationIgnored var sharedTypingObservation: Task<Void, Never>?
    /// The opened store (Delete for me writes through it).
    @ObservationIgnored private(set) var store: MessageStore?
    /// Which pin the banner shows (advanced by each tap).
    @ObservationIgnored var pinnedIndex = 0
    /// MSGR-11.32-IOS: the unsent draft and quote `beginEdit` set aside; Cancel edit and Send restore them.
    @ObservationIgnored var stashedComposer: (draft: String, quote: QuoteDraft?)?
    /// The Timer screen's model last vended by `makeTimerModel` (`ConversationModel+Screens`), while the screen holds
    /// it.
    @ObservationIgnored weak var timerModel: TimerModel?

    /// `makeStore` opens the encrypted store; `messaging` sends; `attachments` decrypts stored files locally;
    /// `recorder` records voice messages (nil: recording is unavailable); `safetyNumbers` backs the Verify screen and
    /// Accept; `now`, `calendar` and `locale` format times and drive the typing schedule; `sleep` waits out the 5 s
    /// idle and 15 s incoming-typing windows (tests inject one); `typing` is the shared typing state (MSGR-22.4-IOS).
    public init(
        conversationID: String,
        makeStore: @escaping @Sendable () throws(MsgrStorageError) -> MessageStore,
        messaging: any ConversationMessaging,
        attachments: any ConversationAttachmentAccess = NoopConversationAttachmentAccess(),
        recorder: (any VoiceRecording)? = nil,
        safetyNumbers: any SafetyNumberVerifying = NoopSafetyNumbers(),
        groups: any GroupManaging = NoopGroupManaging(),
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent,
        locale: Locale = .autoupdatingCurrent,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        typing: (any ConversationTypingObserving)? = nil,
        chatBackgroundChanges: ChatBackgroundChanges = ChatBackgroundChanges()
    ) {
        self.conversationID = conversationID
        self.chatBackgroundChanges = chatBackgroundChanges
        typingSource = typing
        self.makeStore = makeStore
        self.messaging = messaging
        attachmentAccess = attachments
        self.recorder = recorder
        self.safetyNumbers = safetyNumbers
        self.groups = groups
        self.now = now
        self.sleep = sleep
        presenter = ConversationPresenter(calendar: calendar, locale: locale)
        timeLabels = ConversationTimeLabelFormatter(calendar: calendar, locale: locale)
    }

    // MARK: - Lifecycle

    /// Stops observing and every pending timer (the screen went away, e.g. behind the app lock), closes the viewer and
    /// keeps the unsent draft (MSGR-4.26-IOS).
    public func stop() {
        chatBackgroundChanges.detach(self)
        closeImageViewer()
        cancelLinkPreviewAutoGenerate()
        cancelLinkPreviewFetch()
        observation?.cancel()
        observation = nil
        typingExpiry?.cancel()
        typingExpiry = nil
        idleStop?.cancel()
        idleStop = nil
        stopSharedTyping()
        resetMotion()
        persistDraft()
    }

    // MARK: - Composer

    /// Sends the draft (trimmed) with the pending quote, then clears both. A blank draft sends nothing; neither does
    /// a changed safety number (`isSendBlocked`), which keeps the draft, nor a pending request or a block. While an
    /// own message is being edited (`editingMessageID`) the draft replaces its body instead. A send that throws sets
    /// `sendFailed`; the next send clears it.
    public func send() {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isSendBlocked, composerMode == .compose else { return }
        if let editing = editingMessageID {
            sendEdit(messageID: editing, body: body)
            return
        }
        let quoteID = quote?.messageID
        // MSGR-5.13-IOS: only a loaded card for the body's own link goes; loading / failed / removed send text only.
        let card = takeLinkPreview(for: body)
        let stop = throttle.messageSent(at: now())
        idleStop?.cancel()
        let messageID = publishPendingText(body: body, card: card)
        // No suspension between publishing the row / entrance above and clearing the composer. MSGR-4.31-IOS: the
        // cleared text is remembered first, so the field's stale re-commit of it is refused (`+SendClear`).
        armSendEcho(body: body)
        quote = nil
        draft = ""
        clearStoredDraft()
        sendFailed = false
        // MSGR-11.167-IOS: the send's typing stop is best effort and goes on its own task, never ahead of the text in
        // this one — a group's stop runs the whole group send path, and a receiver clears the typing anyway once the
        // text lands (TypingState's landed-message rule).
        if let stop {
            sendTyping(stop)
        }
        let messaging = messaging
        let conversationID = conversationID
        Task { [weak self] in
            do {
                try await messaging.sendText(
                    conversationID: conversationID,
                    body: body,
                    quoteMessageID: quoteID,
                    linkPreview: card,
                    messageID: messageID
                )
            } catch {
                await self?.removeUnstoredText(messageID)
                self?.sendFailed = true
            }
        }
    }

    private func composerChanged() {
        // No typing indicator reaches a pending request or a blocked peer (MSGR-5.7-IOS), nor comes from restoring a
        // stored draft, which is not typing (MSGR-4.26-IOS).
        guard composerMode == .compose, !draftState.isRestoring else { return }
        let action = draft.isEmpty ? throttle.messageSent(at: now()) : throttle.composerChanged(at: now())
        if let action {
            sendTyping(action)
        }
        idleStop?.cancel()
        guard !draft.isEmpty else { return }
        let sleep = sleep
        idleStop = Task { [weak self] in
            guard await (try? sleep(.seconds(TypingThrottle.idleStop))) != nil, !Task.isCancelled, let self,
                  let action = throttle.tick(at: now()) else { return }
            sendTyping(action)
        }
    }

    // MARK: - Snapshot

    private func apply(_ snapshot: ConversationSnapshot) {
        // MSGR-21.2-IOS: what the list showed before this snapshot, for the entrance decision at the end.
        let previousRows = motion.hasBaseline ? rows : nil
        let typingBefore = typingText
        clearSharedTypingForLandedMessage(previous: self.snapshot, snapshot: snapshot)
        self.snapshot = snapshot
        timerModel?.timerChanged(snapshot.timerSeconds)
        header = presenter.header(for: snapshot)
        chatBackground = snapshot.chatBackground
        rows = reconcilePendingTexts(with: snapshot)
        refreshRowSpacing()
        isSendBlocked = snapshot.safetyNumberChanged
        if !snapshot.safetyNumberChanged {
            acceptFailed = false
        }
        composerMode = ConversationPresenter.composerMode(for: snapshot)
        pinnedBanner = presenter.pinnedBanner(for: snapshot, index: pinnedIndex)
        if let quoted = quote, !rows.contains(where: { $0.id == quoted.messageID }) {
            quote = nil
        }
        if let editing = editingMessageID, !rows.contains(where: { $0.id == editing }) {
            editingMessageID = nil
        }
        reconcileImageViewer()
        phase = .ready
        refreshTyping()
        // Synchronous with the rows above, so the list's first pass with a new row already draws its start pose.
        recordEntrances(previous: previousRows, typingBefore: typingBefore)
        reportViewedIfNeeded()
        loadRosterIfNeeded()
    }
}

public extension ConversationModel {
    /// Opens the store and starts observing the conversation, and asks the shell to refresh a stale peer profile
    /// (MSGR-2.9-IOS; the title then arrives through the same observation). Idempotent while an observation runs.
    func start() {
        guard observation == nil else { return }
        chatBackgroundChanges.attach(self)
        // MSGR-21.2-IOS: the first snapshot of an observation is an opening, never an arrival.
        resetMotion()
        let store: MessageStore
        do {
            store = try makeStore()
        } catch {
            phase = .failed
            return
        }
        self.store = store
        restoreDraftIfNeeded(from: store)
        let messaging = messaging
        let conversationID = conversationID
        Task { await messaging.conversationOpened(conversationID: conversationID) }
        let stream = store.conversation(conversationID)
        fetchPendingAttachments()
        refreshLinkPreviewsEnabled()
        startSharedTyping()
        observation = Task { [weak self] in
            do {
                for try await snapshot in stream {
                    guard !Task.isCancelled, let self else { return }
                    apply(snapshot)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                phase = .failed
                observation = nil
                if error as? MsgrStorageError == .conversationNotFound {
                    rows = []
                    conversationRemoved = true
                }
            }
        }
    }
}
