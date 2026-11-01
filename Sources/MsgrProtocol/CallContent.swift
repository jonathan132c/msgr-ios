import Foundation

/// One call-signaling message (MSGR-8.3-IOS; the `call` kind of docs/content-schema.md, shared with MSGR-8.2-ANDROID):
/// `{"v":1,"kind":"call","callId":"<uuid>","type":"offer"|"answer"|"ice"|"hangup"|"busy","sdp":"…",
/// "candidates":[{"candidate":"…","sdpMLineIndex":<n>,"sdpMid":"…"}],"video":<bool>,"reason":"…"}`.
///
/// Invariants:
/// - It travels ONLY inside a LibSignalClient-encrypted content document, in envelope type `call`: the SDP (with its
///   DTLS fingerprint, which binds the media keys) and every ICE candidate (which carries IP addresses) are never
///   visible to the relay, so the relay can neither read nor substitute the media keys.
/// - `callId` is a lowercase UUID; every transition of one call is correlated by it.
/// - An `offer` / `answer` carries a non-empty `sdp`; an `ice` carries at least one candidate; `hangup` / `busy` carry
///   neither. `reason` (hangup only, e.g. `timeout`) is optional. Anything else decodes to nil, so the whole document
///   is Unsupported.
/// - Nothing logs a `CallContent`: `description` redacts the SDP and the candidates.
public struct CallContent: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The signaling step.
    public enum SignalType: String, Sendable, CaseIterable {
        case offer
        case answer
        case ice
        case hangup
        case busy
    }

    /// One trickled ICE candidate (the `RTCIceCandidate` fields).
    public struct Candidate: Codable, Equatable, Sendable {
        public let candidate: String
        public let sdpMLineIndex: Int
        public let sdpMid: String?

        public init(candidate: String, sdpMLineIndex: Int, sdpMid: String?) {
            self.candidate = candidate
            self.sdpMLineIndex = sdpMLineIndex
            self.sdpMid = sdpMid
        }
    }

    public let callId: String
    public let type: SignalType
    public let sdp: String?
    public let candidates: [Candidate]?
    public let video: Bool
    public let reason: String?

    /// nil unless the fields satisfy the type's invariants (see above); `callId` is normalised to lowercase.
    public init?(
        callId: String,
        type: SignalType,
        sdp: String? = nil,
        candidates: [Candidate]? = nil,
        video: Bool = false,
        reason: String? = nil
    ) {
        guard let uuid = UUID(uuidString: callId) else { return nil }
        switch type {
        case .offer, .answer:
            guard let sdp, !sdp.isEmpty, candidates == nil else { return nil }
        case .ice:
            guard sdp == nil, let candidates, !candidates.isEmpty,
                  candidates.allSatisfy({ !$0.candidate.isEmpty && $0.sdpMLineIndex >= 0 }) else { return nil }
        case .hangup, .busy:
            guard sdp == nil, candidates == nil else { return nil }
        }
        if reason != nil, type != .hangup {
            return nil
        }
        self.callId = uuid.uuidString.lowercased()
        self.type = type
        self.sdp = sdp
        self.candidates = candidates
        self.video = video
        self.reason = reason
    }

    public var description: String {
        "CallContent(\(type.rawValue), callId: \(callId), <redacted>)"
    }

    public var debugDescription: String {
        description
    }

    // MARK: - Builders (the sender's side; the fields are already valid)

    /// An offer for a new call with `sdp`.
    static func offer(callId: String, sdp: String, video: Bool) -> CallContent? {
        CallContent(callId: callId, type: .offer, sdp: sdp, video: video)
    }

    /// The answer to `callId` with `sdp`.
    static func answer(callId: String, sdp: String, video: Bool) -> CallContent? {
        CallContent(callId: callId, type: .answer, sdp: sdp, video: video)
    }

    /// Trickled candidates of `callId`.
    static func ice(callId: String, candidates: [Candidate], video: Bool) -> CallContent? {
        CallContent(callId: callId, type: .ice, candidates: candidates, video: video)
    }

    /// The end of `callId` (any reason other than a plain hangup is named).
    static func hangup(callId: String, video: Bool, reason: CallEndReasonWire? = nil) -> CallContent? {
        CallContent(callId: callId, type: .hangup, video: video, reason: reason?.rawValue)
    }

    /// The answer to an offer that arrived while another call was active.
    static func busy(callId: String, video: Bool) -> CallContent? {
        CallContent(callId: callId, type: .busy, video: video)
    }
}

/// The `reason` values a `hangup` may carry on the wire (MSGR-8.2-ANDROID sends `timeout`).
enum CallEndReasonWire: String, Sendable {
    case timeout
}

/// The call-signaling fields of `ContentDocument.Wire` (MSGR-8.3-IOS; moved here from ContentDocument.swift by
/// MSGR-7.4-IOS for that file's length limit, unchanged).
extension ContentDocument {
    static func setCall(_ call: CallContent, on wire: inout Wire) {
        wire.kind = "call"
        wire.callId = call.callId
        wire.type = call.type.rawValue
        wire.sdp = call.sdp
        wire.candidates = call.candidates
        wire.video = call.video
        wire.reason = call.reason
    }

    /// `wire`'s call when every field satisfies `CallContent`'s invariants (`video` is required).
    static func call(in wire: Wire) -> CallContent? {
        guard let callId = wire.callId, let type = wire.type.flatMap(CallContent.SignalType.init(rawValue:)),
              let video = wire.video else { return nil }
        return CallContent(
            callId: callId,
            type: type,
            sdp: wire.sdp,
            candidates: wire.candidates,
            video: video,
            reason: wire.reason
        )
    }
}
