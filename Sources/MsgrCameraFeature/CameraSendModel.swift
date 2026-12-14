import Foundation
import Observation

/// The review-and-send screen's state (MSGR-31.14-IOS, design/msgr/CameraSend.dc.html): the capture, an optional
/// caption, the Send to sheet's recipients (My story first, then the chats in the chat list's order), the local search,
/// the picks, the Send button and the one discard question.
///
/// - Search filters the snapshot `CameraSendSeams.recipients` returned with the pure `CameraSendFilter` — no seam is
///   called while typing, so it can never reach the network.
/// - Back (`back()`) returns to the camera WITHOUT a dialog; Close or a swipe down (`requestClose()`) asks "Discard
///   photo?" / "Discard video?" once per close attempt; Discard deletes the capture's file, then closes.
/// - View once (MSGR-31.15-IOS) rides the same request: while it is on, My story cannot be picked and is never sent.
/// - HD (MSGR-31.6-IOS) rides it too: it starts at the seam's server default and a tap overrides it for this send.
/// - Send hands ONE `CameraSendRequest` to the seam (the shell's single send pipeline) and closes at once; the
///   capture's file is deleted once the send finished. Nothing here logs; nothing is ever written to the photo
///   library.
/// - The destination (MSGR-31.10-IOS) decides the recipients: a conversation entry is fixed to that one chat (no
///   recipients read, no sheet, the button reads "Send"), a Stories entry starts with My story picked, the chat list
///   starts with nothing picked.
@MainActor
@Observable
public final class CameraSendModel {
    /// Where the camera was opened from (MSGR-31.10-IOS); fixed for this review.
    public let destination: CameraSendDestination
    public internal(set) var capture: CameraCapture?
    /// Every recipient the seam returned (the chats; My story is its own row).
    public private(set) var recipients: [CameraSendRecipient] = []
    /// Whether the last recipients read THREW (MSGR-11.223-IOS) — distinct from a read that answered no chats.
    public private(set) var recipientsFailed = false
    /// Whether a recipients read is in flight (Retry is disabled meanwhile).
    public private(set) var isLoadingRecipients = false
    public var query = ""
    public var caption = ""
    public private(set) var selection: Set<String> = []
    /// Whether My story was picked. While View once is on the pick is kept but not live (`myStoryChecked` is false and
    /// nothing is posted), as the artboard's `live` rule does; turning View once off brings it back.
    public private(set) var myStorySelected = false
    /// View once (MSGR-31.15-IOS): the recipient can open the capture once, then it is gone. Off on open.
    public private(set) var viewOnce = false
    /// HD (MSGR-31.6-IOS): the original resolution is sent. Starts at the seam's `hdDefault()`; a tap changes it for
    /// THIS capture's send only — the next review (a new model) starts at the default again.
    public private(set) var hd: Bool
    /// Whether the discard question is up.
    public var isDiscardDialogPresented = false
    /// How many times the discard question was raised (each close attempt asks once).
    public private(set) var discardPrompts = 0
    public private(set) var isSending = false
    /// MSGR-31.16-IOS: the non-destructive edits over the photo (CameraSendModel+Edit.swift), flattened only on Send.
    public internal(set) var editList = CameraEditList()
    /// The edit toolbar's active tool, if any (a clip offers only Add text).
    public internal(set) var activeTool: CameraEditTool?
    /// MSGR-31.17-IOS: Draw's pen (CameraSendModel+Draw.swift), medium white on open.
    public internal(set) var penWidth: CameraPenWidth = .medium
    public internal(set) var penColor: CameraPenColor = .white
    /// The stroke under the finger, in unit coordinates of the rotated picture; only `endStroke` adds it to the edit
    /// list, so an unfinished stroke is never sent.
    public internal(set) var pendingStroke: [CGPoint] = []
    /// MSGR-31.18-IOS: Add text's draft (CameraSendModel+Text.swift), placed as a text item by Done.
    public var textDraft = ""
    /// MSGR-31.8-IOS: Blur faces' detection (CameraSendModel+Blur.swift): once per capture, the first time the tool is
    /// turned on.
    public internal(set) var faceDetection: CameraFaceDetectionState = .idle
    /// The detection in flight; tests await it.
    @ObservationIgnored public internal(set) var detectionTask: Task<Void, Never>?

    @ObservationIgnored let seams: CameraSendSeams
    @ObservationIgnored private let store: CameraCaptureStore
    @ObservationIgnored private let onBack: @MainActor () -> Void
    @ObservationIgnored private let onClose: @MainActor () -> Void
    @ObservationIgnored private let onSend: @MainActor () -> Void
    /// The send in flight after Send; tests await it.
    @ObservationIgnored public private(set) var sendTask: Task<Void, Never>?

    /// `onBack` returns to the camera (it discards the capture); `onClose` closes the camera sheet; `onSend` runs on
    /// Send before the sheet closes and hands the capture to the send (`CameraModel.handOffReview`), so closing the
    /// camera never deletes the file the send still reads, or keeps after a failed upload. `destination` has no
    /// default: every entry names where its capture goes.
    public init(
        destination: CameraSendDestination,
        capture: CameraCapture?,
        seams: CameraSendSeams,
        store: CameraCaptureStore,
        onBack: @escaping @MainActor () -> Void,
        onClose: @escaping @MainActor () -> Void,
        onSend: @escaping @MainActor () -> Void
    ) {
        self.destination = destination
        self.capture = capture
        self.seams = seams
        self.store = store
        self.onBack = onBack
        self.onClose = onClose
        self.onSend = onSend
        hd = seams.hdDefault()
        switch destination {
        case .chatList:
            break
        case let .conversation(id):
            selection = [id]
        case .stories:
            myStorySelected = true
        }
    }

    /// Reads the recipients once. A failed read lists none and sets `recipientsFailed` (My story stays usable), so it
    /// never looks like having no chats (MSGR-11.223-IOS). A conversation entry reads none: its one chat is fixed.
    public func start() async {
        guard destination.showsSendToSheet else { return }
        await loadRecipients()
    }

    /// Retry beside "Couldn't load your chats.": reads the recipients again; an answer clears `recipientsFailed`.
    public func retryRecipients() async {
        await loadRecipients()
    }

    /// One recipients read (the `StoryComposerModel.loadGroups` pattern, MSGR-11.175-IOS). A call while a read is in
    /// flight returns at once without starting another.
    private func loadRecipients() async {
        guard !isLoadingRecipients else { return }
        isLoadingRecipients = true
        defer { isLoadingRecipients = false }
        do {
            recipients = try await seams.recipients()
            recipientsFailed = false
        } catch {
            recipients = []
            recipientsFailed = true
        }
    }

    // MARK: Rows

    /// Whether My story matches the search.
    public var showsMyStory: Bool {
        CameraSendFilter.matches(CameraSendPresenter.myStoryTitle, query: query)
    }

    /// The chats matching the search, in order.
    public var visibleRecipients: [CameraSendRecipient] {
        CameraSendFilter.filter(recipients, query: query)
    }

    public func isSelected(_ recipient: CameraSendRecipient) -> Bool {
        selection.contains(recipient.id)
    }

    public func toggle(_ recipient: CameraSendRecipient) {
        if selection.contains(recipient.id) {
            selection.remove(recipient.id)
        } else {
            selection.insert(recipient.id)
        }
    }

    /// Whether My story can be picked: never while View once is on (a view-once capture is never a story).
    public var isMyStoryAvailable: Bool {
        !viewOnce
    }

    /// Whether My story's row reads checked (and is sent to): picked AND available.
    public var myStoryChecked: Bool {
        myStorySelected && isMyStoryAvailable
    }

    /// A tap on My story; refused while View once is on (the row is drawn disabled).
    public func toggleMyStory() {
        guard isMyStoryAvailable else { return }
        myStorySelected.toggle()
    }

    // MARK: Options

    /// The View once option (`camera-send-once`).
    public func toggleViewOnce() {
        viewOnce.toggle()
    }

    /// The HD option (`camera-send-hd`): this send only; nothing is stored.
    public func toggleHD() {
        hd.toggle()
    }

    // MARK: Send

    /// How many destinations are picked (each chat, plus My story while it is available).
    public var pickedCount: Int {
        selection.count + (myStoryChecked ? 1 : 0)
    }

    /// "Send" for a conversation entry (no sheet, one fixed chat); "Choose who to send to" / "Send to N" otherwise.
    public var sendLabel: String {
        destination.showsSendToSheet ? CameraSendPresenter.sendLabel(count: pickedCount)
            : CameraSendPresenter.sendOnlyLabel
    }

    /// The chats Send posts to: the conversation entry's one chat, else the picked recipients in list order.
    var pickedConversationIDs: [String] {
        if case let .conversation(id) = destination {
            return [id]
        }
        return recipients.map(\.id).filter(selection.contains)
    }

    /// MSGR-31.8-IOS: never while Blur faces' detection runs — its areas join the edit list only when it finishes, so
    /// a Send meanwhile would flatten the photo with the faces unblurred.
    public var canSend: Bool {
        capture != nil && pickedCount > 0 && !isSending && faceDetection != .detecting
    }

    /// Send: one request to the seam, then the sheet closes to the chat list at once. The capture's file is deleted
    /// once the send finished (a failed chat shows its retry state in that conversation). A send that THREW — the one
    /// upload failed, so every picked chat holds its message in the retry state — keeps the capture's file. Each
    /// pending row retries from its own sealed copy of the stripped bytes, never this file; the kept file (`.complete`,
    /// excluded from backup) is removed by the next camera session's close sweep or the launch purge
    /// (`AppEnvironment.purgeLeftoverPlaintext`). A send whose My story post failed (`CameraSendResult.storyFailed`)
    /// keeps the file the same way: the failed story post stores no row and is not retried automatically, so the kept
    /// capture is never silently deleted with it. Until the send returns, the file is marked in flight
    /// (`CameraCaptureStore.beginSending`), so no camera session's close sweep deletes it while the send reads it.
    /// MSGR-31.16-IOS: the edit list is flattened into the photo inside the send, off the main actor, before the
    /// request reaches the seam; a photo that cannot be flattened sends nothing and keeps the capture's file.
    /// MSGR-31.18-IOS: a clip's text items are burned into a NEW protected clip the same way (`preparedRequest`); the
    /// seam gets that clip, which is deleted once the send returned — sent, failed or story failed — while the
    /// capture's own file follows the rules above. A clip that cannot be burned sends nothing and keeps its file.
    public func send() {
        guard canSend, let capture else { return }
        isSending = true
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = CameraSendRequest(
            capture: capture,
            caption: trimmed.isEmpty ? nil : trimmed,
            conversationIDs: pickedConversationIDs,
            myStory: myStoryChecked,
            viewOnce: viewOnce,
            hd: hd
        )
        let seams = seams
        let store = store
        let edits = editList
        let report = seams.mediaSendUpdate
        report?(.sending(kind: capture.kind.media, to: singleDestinationName))
        // While the send reads the capture (a clip is sent from its file), no camera session's close deletes it.
        store.beginSending(capture)
        sendTask = Task.detached {
            let prepared: (request: CameraSendRequest, burned: CameraCapture?)
            do {
                prepared = try await Self.preparedRequest(request, edits: edits, store: store)
            } catch {
                store.endSending(capture)
                await report?(.failed)
                return
            }
            let result = try? await seams.send(prepared.request)
            if let burned = prepared.burned {
                store.endSending(burned)
                store.discard(burned)
            }
            store.endSending(capture)
            guard let result else {
                await report?(.failed)
                return
            }
            if !result.storyFailed {
                store.discard(capture)
            }
            await report?(result.storyFailed || result.chatFailed ? .failed : .finished)
        }
        onSend()
        onClose()
    }

    private var singleDestinationName: String? {
        guard pickedCount == 1 else { return nil }
        if myStoryChecked {
            return CameraSendPresenter.myStoryTitle
        }
        return recipients.first { selection.contains($0.id) }?.title
    }

    // MARK: Back, close and discard

    /// Back ("Retake"): returns to the camera without asking; the camera discards the capture.
    public func back() {
        isDiscardDialogPresented = false
        onBack()
    }

    /// Close or a swipe down: asks once whether to discard. A second request while the question is up asks nothing
    /// more.
    public func requestClose() {
        guard !isDiscardDialogPresented, !isSending else { return }
        isDiscardDialogPresented = true
        discardPrompts += 1
    }

    /// Keep editing: the question goes away and the review stays.
    public func keepEditing() {
        isDiscardDialogPresented = false
    }

    /// Discard: deletes the capture's file (off the main actor), then closes.
    public func discard() async {
        isDiscardDialogPresented = false
        if let capture {
            let store = store
            await Task.detached { store.discard(capture) }.value
        }
        onClose()
    }
}

/// The Send to sheet's local search (MSGR-31.14-IOS), pure: a case- and diacritic-insensitive match on the title. It
/// takes only the snapshot it is given, so it cannot reach the network.
public enum CameraSendFilter {
    public static func matches(_ title: String, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return title.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    public static func filter(_ recipients: [CameraSendRecipient], query: String) -> [CameraSendRecipient] {
        recipients.filter { matches($0.title, query: query) }
    }
}
