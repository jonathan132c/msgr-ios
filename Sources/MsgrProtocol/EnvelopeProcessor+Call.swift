import Foundation
import MsgrAPI

/// One decrypted call-signaling step and where it came from (MSGR-8.3-IOS). `serverTimestamp` is the envelope's
/// (the relay's) timestamp in ms — what an offer's age is measured from, never a sender-claimed time.
public struct IncomingCallSignal: Equatable, Sendable {
    public let sourceAci: String
    public let sourceDeviceId: Int
    public let serverTimestamp: Int64
    public let content: CallContent

    public init(sourceAci: String, sourceDeviceId: Int, serverTimestamp: Int64, content: CallContent) {
        self.sourceAci = sourceAci.lowercased()
        self.sourceDeviceId = sourceDeviceId
        self.serverTimestamp = serverTimestamp
        self.content = content
    }

    init(envelope: IncomingEnvelope, content: CallContent) {
        self.init(
            sourceAci: envelope.sourceAci,
            sourceDeviceId: envelope.sourceDeviceId,
            serverTimestamp: envelope.timestamp,
            content: content
        )
    }
}

/// Receives the call steps `EnvelopeProcessor` decrypted (MSGR-8.3-IOS). Production: `CallCoordinator`, installed by
/// the shell's composition root with `EnvelopeProcessor.setCallHandler(_:)`.
public protocol CallEnvelopeHandling: Sendable {
    /// Called once per committed call envelope, before the caller acks it, inside the delivery FIFO gate.
    func receive(_ signal: IncomingCallSignal) async
}

/// Call routing (MSGR-8.3-IOS). A `call` envelope (or a `call` document in any 1:1 envelope) is decrypted like any
/// other, but never applied as a message: its guid alone is recorded in the decrypting transaction, then — after the
/// commit, before the caller's ack — the step goes to `callHandler`. A blocked sender's call is only recorded (nothing
/// reaches the handler), and anything but a call document inside a `call` envelope is only recorded too.
public extension EnvelopeProcessor {
    /// Installs where call steps go. Without one (a UI-test launch) they are recorded and acked, and nothing rings.
    func setCallHandler(_ handler: (any CallEnvelopeHandling)?) {
        callHandler = handler
    }
}
