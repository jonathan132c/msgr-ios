import Foundation

/// The snapshot's text rule, kept out of MessageStore+SQL.swift for its length limit (moved unchanged).
extension MessageStore {
    /// `text` unless it is nil or only whitespace (a blank stored name is never shown as a row value).
    static func nonBlank(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
