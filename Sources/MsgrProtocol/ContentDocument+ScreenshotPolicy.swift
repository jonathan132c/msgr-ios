import Foundation

/// The `screenshotPolicy` kind and the text's `blockScreenshotters` field (MSGR-33.10-IOS, docs/content-schema.md
/// "Screenshot policy").
///
/// `{"blockScreenshotters":true,"kind":"screenshotPolicy","timestamp":<ms>,"v":1}` — its keys are already sorted, so
/// the default canonical encoder writes the doc's vector byte for byte. Always sent 1:1; a receiver keeps the newest
/// `timestamp` per chat and per direction. A missing timestamp, or a `blockScreenshotters` that is not a JSON boolean,
/// makes the document Unsupported. On a text the same field is written only when true and read leniently: anything but
/// a JSON `true` is ignored and never costs the text.
extension ContentDocument {
    /// A JSON boolean read leniently: a value of any other type decodes to nil instead of failing the whole document,
    /// so a malformed optional field on a text never turns a readable text into `.unsupported`.
    struct LenientBool: Codable {
        let value: Bool?

        init(_ value: Bool) {
            self.value = value
        }

        init(from decoder: any Decoder) throws {
            value = try? decoder.singleValueContainer().decode(Bool.self)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        }
    }
}

extension ContentDocument {
    /// This document with the sender's screenshot requirement on it: a `text` carries `blockScreenshotters: true` while
    /// `on`, so every text of a chat whose requirement is on (and its own-device copy) lets a peer that lost the policy
    /// relearn it; any other document, or `on == false`, is returned unchanged.
    func blockingScreenshots(_ on: Bool) -> ContentDocument {
        guard on, case let .text(timestamp, body, quote, profileKey, timer, preview, story, _) = self else {
            return self
        }
        return .text(
            timestamp: timestamp, body: body, quote: quote, profileKey: profileKey, expireTimerSeconds: timer,
            linkPreview: preview, storyContext: story, blockScreenshotters: true
        )
    }
}

extension ContentDocument.Wire {
    /// Writes a `screenshotPolicy`'s fields; any other document writes nothing.
    mutating func setScreenshotPolicy(_ document: ContentDocument) {
        guard case let .screenshotPolicy(blockScreenshotters, timestamp) = document else { return }
        kind = "screenshotPolicy"
        self.blockScreenshotters = ContentDocument.LenientBool(blockScreenshotters)
        self.timestamp = timestamp
    }

    /// The `screenshotPolicy` these fields hold, or nil when the timestamp or the boolean is missing or mistyped.
    var screenshotPolicy: ContentDocument? {
        guard let timestamp, let blocks = blockScreenshotters?.value else { return nil }
        return .screenshotPolicy(blockScreenshotters: blocks, timestamp: timestamp)
    }

    /// A text's requirement flag: true only for a JSON `true` (a text without the field, or with anything else, is
    /// false and never clears a stored requirement).
    var textBlocksScreenshots: Bool {
        blockScreenshotters?.value == true
    }

    /// The `text` these fields hold, or nil when its timestamp or body is missing, its timer negative or its story
    /// context names no UUID author (MSGR-23.6-IOS, ContentDocument+StoryReply.swift). Moved out of
    /// ContentDocument.swift for its length limit, unchanged but for the requirement flag.
    var textDocument: ContentDocument? {
        guard let timestamp, let body else { return nil }
        if let expireTimerSeconds, expireTimerSeconds < 0 {
            return nil
        }
        guard storyContext == nil || storyContext?.validated != nil else { return nil }
        return .text(
            timestamp: timestamp,
            body: body,
            quote: quote,
            profileKey: decodedProfileKey,
            expireTimerSeconds: expireTimerSeconds,
            linkPreview: linkPreview?.wire?.preview,
            storyContext: storyContext?.validated,
            blockScreenshotters: textBlocksScreenshots
        )
    }

    /// A text's profile key as written: standard base64 of exactly 32 bytes, nothing otherwise.
    static func wireProfileKey(_ key: Data?) -> ContentDocument.LenientString? {
        key.flatMap { key in
            key.count == ContentDocument.profileKeyLength
                ? ContentDocument.LenientString(key.base64EncodedString()) : nil
        }
    }
}
