import Foundation

/// The wire helpers `Wire` holds, kept out of ContentDocument.swift for its length limit (MSGR-7.5-IOS moved `Nested`
/// here, unchanged; `LenientString` and the `linkPreview` field's types live in ContentDocument+LinkPreview.swift, the
/// call fields' in CallContent.swift, the linked-state fields' in ContentDocument+LinkedState.swift, the account-state
/// fields' in ContentDocument+AccountState.swift).
extension ContentDocument {
    /// A nested document (`sentSync`'s `content`): a class, so `Wire` can hold one of its own kind. It encodes and
    /// decodes as the bare nested object.
    final class Nested: Codable {
        let wire: Wire

        init(_ wire: Wire) {
            self.wire = wire
        }

        init(from decoder: any Decoder) throws {
            wire = try Wire(from: decoder)
        }

        func encode(to encoder: any Encoder) throws {
            try wire.encode(to: encoder)
        }
    }
}

/// Moved here unchanged from ContentDocument.swift for its length limit (MSGR-23.6-IOS).
extension ContentDocument.Wire {
    /// A `sentSync` (MSGR-7.3-IOS) with its timestamp, destination and a readable nested document that is not
    /// itself a `sentSync`; nil otherwise, so the whole document is Unsupported.
    var sentSync: ContentDocument? {
        guard let timestamp, let destinationAci, let inner = content?.wire.document else { return nil }
        switch inner {
        case .unsupported, .sentSync:
            return nil
        default:
            return .sentSync(destinationAci: destinationAci, timestamp: timestamp, content: inner)
        }
    }
}
