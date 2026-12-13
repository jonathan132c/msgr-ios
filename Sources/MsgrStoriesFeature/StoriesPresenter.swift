import Foundation
import MsgrCore
import MsgrDesign
import MsgrStorage

public struct PresentedStoryRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let initials: String
    public let meta: String
    public let isViewed: Bool
    public let tintIndex: Int
    public let newest: Int64
    /// The author allows screenshots (MSGR-33.7-IOS): the avatar carries the warning dot, and the row — one VoiceOver
    /// element — reads it as the label's last phrase. Never true for a group row.
    public var allowsScreenshots = false

    public var accessibilityLabel: String {
        let label = "View \(name)’s story, \(meta)"
        return allowsScreenshots ? "\(label), \(MsgrScreenshotWarningDot.label)" : label
    }
}

public struct StoriesSections: Equatable, Sendable {
    public let new: [PresentedStoryRow]
    public let viewed: [PresentedStoryRow]

    public var isEmpty: Bool {
        new.isEmpty && viewed.isEmpty
    }
}

/// No expired individual story contributes to a row's count, newest time, or viewed status.
public enum StoriesPresenter {
    public static func sections(_ rows: [StoryListRow], now: Int64) -> StoriesSections {
        let presented = rows.compactMap { row -> PresentedStoryRow? in
            let updates = row.updates.filter { $0.expiresAt > now }
            guard let newest = updates.map(\.timestamp).max() else { return nil }
            let count = updates.count
            let kind = row.isGroup ? "Group story" : "\(count) \(count == 1 ? "update" : "updates")"
            return PresentedStoryRow(
                id: row.id,
                name: row.name,
                initials: AvatarMonogram.initials(for: row.name),
                meta: "\(kind) · \(age(timestamp: newest, now: now))",
                isViewed: updates.allSatisfy(\.viewed),
                tintIndex: row.tintIndex,
                newest: newest,
                allowsScreenshots: !row.isGroup && row.allowsScreenshots
            )
        }.sorted { $0.newest == $1.newest ? $0.id < $1.id : $0.newest > $1.newest }
        return StoriesSections(new: presented.filter { !$0.isViewed }, viewed: presented.filter(\.isViewed))
    }

    public static func age(timestamp: Int64, now: Int64) -> String {
        let elapsed = now.subtractingReportingOverflow(timestamp)
        let milliseconds = elapsed.overflow ? Int64.max : max(0, elapsed.partialValue)
        let minutes = milliseconds / 60000
        return minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
    }
}
