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
    /// MSGR-33.7-IOS: a direct row's author allows screenshots (never a group row); the avatar draws the warning dot.
    public let screenshotsAllowed: Bool

    /// The row's one VoiceOver element ignores its children, so a flagged author's dot is announced only here.
    public var accessibilityLabel: String {
        let label = "View \(name)’s story, \(meta)"
        return screenshotsAllowed ? "\(label), \(MsgrScreenshotWarningDot.label)" : label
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
                screenshotsAllowed: screenshotsAllowed(row)
            )
        }.sorted { $0.newest == $1.newest ? $0.id < $1.id : $0.newest > $1.newest }
        return StoriesSections(new: presented.filter { !$0.isViewed }, viewed: presented.filter(\.isViewed))
    }

    /// MSGR-33.7-IOS: a direct row's stored flag; never a group row, even if the storage row claimed it.
    static func screenshotsAllowed(_ row: StoryListRow) -> Bool {
        !row.isGroup && row.peerScreenshotsAllowed
    }

    /// MSGR-11.277-IOS: every row's flag by id, for an open viewer to follow the store (`StoryViewerModel`).
    static func screenshotFlags(_ rows: [StoryListRow]) -> [String: Bool] {
        Dictionary(rows.map { ($0.id, screenshotsAllowed($0)) }, uniquingKeysWith: { first, _ in first })
    }

    public static func age(timestamp: Int64, now: Int64) -> String {
        let elapsed = now.subtractingReportingOverflow(timestamp)
        let milliseconds = elapsed.overflow ? Int64.max : max(0, elapsed.partialValue)
        let minutes = milliseconds / 60000
        return minutes < 60 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
    }
}
