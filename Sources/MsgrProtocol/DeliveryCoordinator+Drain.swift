import Foundation
import MsgrAPI

/// One page of the pull path's drain (MSGR-4.21-IOS), kept beside the actor body for SwiftLint's file_length.
extension DeliveryCoordinator {
    /// What one page of a drain did: the texts it stored, whether it acked anything, skipped a deferred envelope, or
    /// ran out of time before its end.
    struct PagePass {
        var newTexts: [String] = []
        var progressed = false
        var deferred = false
        var outOfTime = false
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
            let handled = await process(envelope)
            guard handled.decision == .ack else { return .failure(.storage) }
            do {
                try await client.acknowledgeMessage(guid: envelope.guid)
            } catch {
                return .failure(.network)
            }
            pass.progressed = true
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
