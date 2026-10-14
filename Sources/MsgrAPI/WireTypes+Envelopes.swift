import Foundation

// The live-delivery wire types (MSGR-4.6-IOS / MSGR-4.7-IOS; the group tag MSGR-6.3-IOS), kept beside WireTypes.swift
// only to keep that file within the length limit.

/// One pending envelope, from `GET /messages` or a websocket frame. `content` is ciphertext; the server
/// cannot read it. `type` is one of `prekey`, `ciphertext`, `receipt`, `typing`, `sync`, `call`. `groupId`
/// (MSGR-6.3-IOS)
/// is present only on an envelope fanned out by `PUT /groups/{id}/messages`: its content is a sender-key message.
public struct IncomingEnvelope: Codable, Equatable, Sendable {
    public let guid: String
    public let type: String
    public let sourceAci: String
    public let sourceDeviceId: Int
    public let timestamp: Int64
    public let content: Data
    public let groupId: String?

    public init(
        guid: String,
        type: String,
        sourceAci: String,
        sourceDeviceId: Int,
        timestamp: Int64,
        content: Data,
        groupId: String? = nil
    ) {
        self.guid = guid
        self.type = type
        self.sourceAci = sourceAci
        self.sourceDeviceId = sourceDeviceId
        self.timestamp = timestamp
        self.content = content
        self.groupId = groupId
    }
}

/// The frame the client sends on the live-delivery websocket once an envelope's processing has committed:
/// `{"ack": "<guid>"}`. The server drops the envelope only on this ack; an unacked envelope is redelivered.
public struct SocketAck: Codable, Equatable, Sendable {
    public let ack: String

    public init(ack: String) {
        self.ack = ack
    }
}

/// `GET /messages` response: up to 100 envelopes oldest-first, and whether more are queued.
public struct IncomingEnvelopeList: Codable, Equatable, Sendable {
    public let messages: [IncomingEnvelope]
    public let more: Bool

    public init(messages: [IncomingEnvelope], more: Bool) {
        self.messages = messages
        self.more = more
    }
}
