#if DEBUG
    import Foundation
    import MsgrStorage

    /// DEBUG builds only (MSGR-32.4-IOS): the network-free stand-in for the PHONE of a linked-iPad UI test. It carries
    /// the published `Tests/Fixtures/linked-account-state-vectors.json` documents the stub delivers (the sent-message
    /// text and the edit; `UITestAccountStateTests` pins both byte-equal to that file) and applies one the way the
    /// production `EnvelopeProcessor` applies an own-device `sync` envelope AFTER decrypting: the production
    /// `ContentDocument` decoder, the processor's own `sentSyncContent` / `accountStateContent` routing and ONE
    /// `MessageStore.apply` transaction. There is no encryption and no relay here, and nothing in this file is
    /// reachable
    /// from the delivery path, an unauthenticated peer or a Release build.
    public enum AccountStateUITestRelay {
        /// The vector's `sentSync text`: "hi" to the vector's peer.
        public static let sentText = [
            #"{"content":{"body":"hi","kind":"text","timestamp":1800000000001,"v":1},"#,
            #""destinationAci":"6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f","kind":"sentSync","#,
            #""timestamp":1800000000001,"v":1}"#,
        ].joined()

        /// The vector's `sentSync edit`: the same message becomes "fixed".
        public static let sentEdit = [
            #"{"content":{"body":"fixed","kind":"edit","targetTimestamp":1800000000001,"#,
            #""timestamp":1800000000200,"v":1},"destinationAci":"6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f","#,
            #""kind":"sentSync","timestamp":1800000000200,"v":1}"#,
        ].joined()

        /// Applies `json` as an own-device sync document from device 1 of `ownAci`; true when it changed the store.
        /// A document that does not decode, or that the production routing does not turn into a change, is false.
        public static func apply(_ json: String, messages: MessageStore, ownAci: String) -> Bool {
            let document = ContentDocument.decode(Data(json.utf8))
            guard let content = EnvelopeProcessor.sentSyncContent(document)
                ?? EnvelopeProcessor.accountStateContent(document)
            else { return false }
            let outcome = try? messages.apply(
                content,
                guid: UUID().uuidString.lowercased(),
                sourceAci: ownAci,
                sourceDeviceId: EnvelopeProcessor.primaryDeviceId,
                receivedAt: Int64(Date().timeIntervalSince1970 * 1000)
            )
            guard let outcome else { return false }
            switch outcome {
            case .ignored, .duplicate: return false
            default: return true
            }
        }
    }
#endif
