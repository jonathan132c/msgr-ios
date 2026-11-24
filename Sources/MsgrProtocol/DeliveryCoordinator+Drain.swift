import Foundation
import MsgrAPI
import MsgrStorage

/// Why a pull-path drain stopped early. Payload-free, like `EnvelopeFailure`.
public enum DeliveryFailure: Error, Equatable, Sendable {
    /// `GET /messages` or `DELETE /messages/{guid}` did not complete (offline, a non-2xx, no credential).
    case network
    /// An envelope hit a transient failure (the database could not be written); it stays queued for redelivery.
    case storage
}

/// What one drain applied (kept beside the drain's page pass for SwiftLint's file_length).
///
/// MSGR-4.24-IOS: "stored no new text" alone cannot tell the Notification Service Extension that the push it serves
/// has nothing left to announce — a drain cut short, one that left an envelope to the app, or one that stored an
/// Undecryptable / Unsupported row stored no text either, yet the relay's alert must still stand for it. So a drain
/// also says whether it ran to its natural end (`completed`) and whether it committed anything a notification must
/// stand for that no new text announces (`storedUnannounced`).
public struct DrainResult: Equatable, Sendable {
    /// The ids of the incoming texts and attachment messages stored by this drain, in processing order.
    public let newTexts: [String]
    /// True only when the drain reached the end of the mailbox: not cut short by its budget or `stopDrain()`, and no
    /// envelope was left for another process (`deferEnvelope`). A failed drain throws instead of returning.
    public let completed: Bool
    /// True when an acked envelope stored something no new text announces and a notification must still stand for:
    /// an Undecryptable or Unsupported row, a reaction / edit / pin, a Dropped content row, poison recorded as
    /// processed, a blocked sender's envelope — anything but a duplicate, a receipt or a typing indicator
    /// (`DeliveryCoordinator.isUnannounced`).
    public let storedUnannounced: Bool

    public init(newTexts: [String], completed: Bool, storedUnannounced: Bool) {
        self.newTexts = newTexts
        self.completed = completed
        self.storedUnannounced = storedUnannounced
    }
}

/// One page of the pull path's drain (MSGR-4.21-IOS), kept beside the actor body for SwiftLint's file_length.
extension DeliveryCoordinator {
    /// What one envelope's processing decided: the ack, the stored message to notify, whether it carries files, and
    /// whether it stored something no new text announces (MSGR-4.24-IOS, `isUnannounced`) — with the id of the
    /// Undecryptable / Unsupported / Dropped content row it stored, which `onNewText` still announces generically.
    struct Handled {
        let decision: SocketAckDecision
        var newText: String?
        var attachment = false
        var unannounced = false
        var systemRow: String?
    }

    /// What one page of a drain did: the texts it stored, whether it acked anything, skipped a deferred envelope, ran
    /// out of time before its end, or stored something no new text announces (MSGR-4.24-IOS).
    struct PagePass {
        var newTexts: [String] = []
        var progressed = false
        var deferred = false
        var outOfTime = false
        var storedUnannounced = false
    }

    /// MSGR-4.24-IOS: whether an acked envelope's outcome stored something a notification must still stand for although
    /// no new text (`onNewText`) announces it. Only a duplicate (the other process already handled the envelope), a
    /// receipt and a typing indicator are announce-free; everything else keeps the relay's generic alert in the
    /// extension. Exhaustive on purpose, with no `default`: a new outcome must decide here.
    static func isUnannounced(_ outcome: EnvelopeOutcome) -> Bool {
        switch outcome {
        case .duplicate, .storedText, .storedAttachment, .story:
            false
        case let .applied(applied):
            isUnannounced(applied)
        case .droppedFromBlocked:
            true
        }
    }

    /// The storage half of `isUnannounced(_:)`, as exhaustive. A stored text reached through `.applied` was never
    /// announced by `onNewText`, so it counts as unannounced too.
    static func isUnannounced(_ applied: IncomingApplyOutcome) -> Bool {
        switch applied {
        case .duplicate, .receiptApplied, .typingApplied:
            false
        case .storedText, .storedAttachment, .storedUnsupported, .storedUndecryptable, .storedDroppedContent:
            true
        case .reactionApplied, .editApplied, .pinApplied, .timerApplied, .accountStateApplied:
            true
        case .groupKeyApplied, .senderKeyRecorded, .storedSentSync, .storedStoryReaction, .ignored:
            true
        }
    }

    /// Processes and acks one page in timestamp order. Out of time, it stops before the next envelope; an envelope
    /// left to another process is skipped (unprocessed, unacked) and the later ones still run, so it never blocks the
    /// mailbox behind it.
    func drainPage(_ envelopes: [IncomingEnvelope]) async -> Result<PagePass, DeliveryFailure> {
        var pass = PagePass()
        for envelope in Self.timestampOrdered(envelopes) {
            guard !isPastDeadline else {
                pass.outOfTime = true
                return .success(pass)
            }
            if deferEnvelope(envelope) {
                pass.deferred = true
                continue
            }
            let handled = await process(envelope, fromSocket: false)
            guard handled.decision == .ack else { return .failure(.storage) }
            do {
                try await client.acknowledgeMessage(guid: envelope.guid)
            } catch {
                return .failure(.network)
            }
            pass.progressed = true
            pass.storedUnannounced = pass.storedUnannounced || handled.unannounced
            if let text = handled.newText {
                pass.newTexts.append(text)
            }
        }
        return .success(pass)
    }

    /// The page sorted by server timestamp; envelopes with equal timestamps keep their page order.
    static func timestampOrdered(_ envelopes: [IncomingEnvelope]) -> [IncomingEnvelope] {
        envelopes.enumerated()
            .sorted { ($0.element.timestamp, $0.offset) < ($1.element.timestamp, $1.offset) }
            .map(\.element)
    }
}
