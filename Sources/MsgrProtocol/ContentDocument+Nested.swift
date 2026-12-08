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
    /// MSGR-6.19-IOS (docs/content-schema.md "Group sent sync"): the group copy's fields. No `destinationAci`, so a
    /// receiver predating the group copy only records it instead of filing a 1:1 chat.
    mutating func setGroupSentSync(groupId: String, timestamp: Int64, content: ContentDocument) {
        kind = "sentSync"
        self.groupId = groupId
        self.timestamp = timestamp
        self.content = ContentDocument.Nested(ContentDocument.Wire(content))
    }

    /// A `sentSync` (MSGR-7.3-IOS) with its timestamp, destination and a readable nested document that is not
    /// itself a `sentSync`; nil otherwise, so the whole document is Unsupported.
    /// MSGR-6.19-IOS: a present `groupId` makes it a group copy (`groupSentSync`, routed on the group, any
    /// `destinationAci` ignored); a `groupId` that is not one UUID is nil — never re-read as a 1:1 copy.
    var sentSync: ContentDocument? {
        guard let timestamp, let inner = content?.wire.document else { return nil }
        switch inner {
        case .unsupported, .sentSync, .groupSentSync:
            return nil
        default:
            break
        }
        if let groupId {
            guard let group = UUID(uuidString: groupId) else { return nil }
            return .groupSentSync(groupId: group.uuidString.lowercased(), timestamp: timestamp, content: inner)
        }
        guard let destinationAci else { return nil }
        return .sentSync(destinationAci: destinationAci, timestamp: timestamp, content: inner)
    }

    /// The text's profile key when it is base64 of exactly 32 bytes, else nil. Moved here unchanged from
    /// ContentDocument.swift for its length limit (MSGR-33.15-IOS).
    var decodedProfileKey: Data? {
        guard let raw = profileKey?.value,
              let key = Data(base64Encoded: raw),
              key.count == ContentDocument.profileKeyLength
        else { return nil }
        return key
    }
}
