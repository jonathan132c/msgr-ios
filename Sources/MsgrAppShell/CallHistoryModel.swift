import Foundation
import MsgrCore
import MsgrDesign
import MsgrStorage
import Observation

/// One Calls-tab row as drawn (MSGR-8.8-IOS). Carries no aci: the name is the conversation title or "Unknown".
struct CallHistoryRow: Equatable, Sendable, Identifiable {
    /// The callId.
    let id: String
    let name: String
    let initials: String
    let tintIndex: Int
    /// "Missed voice call", "Outgoing video call · 2:31", "Incoming voice call · Declined" …
    let detail: String
    let timeLabel: String
    let isMissed: Bool
    let isVideo: Bool
    let direction: CallDirection
    /// MSGR-33.7-IOS: the peer's published "allows screenshots" flag; the avatar draws the warning dot from it.
    let peerScreenshotsAllowed: Bool
    /// What VoiceOver reads: "<name>, <detail>, <time>", then "Allows screenshots" for a flagged peer — the row ignores
    /// its children, so the avatar's dot is announced only here.
    var accessibilityLabel: String {
        let flag = peerScreenshotsAllowed ? MsgrScreenshotWarningDot.label : ""
        return [name, detail, timeLabel, flag].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Maps the store's `CallHistoryEntry` rows to what the Calls tab shows. Pure: `now`, the calendar and locale are
/// passed in, so the same entry always formats the same way in tests.
///
/// Its three time formatters are built once, in `init`, not once per row (the chat list's `ChatRowPresenter` rule):
/// `CallHistoryModel` builds one presenter per observed change and maps up to `callHistoryWindow` rows through it.
struct CallHistoryPresenter: Sendable {
    /// The name of a peer without a conversation title. Never a number or an aci.
    static let unknownName = "Unknown"
    /// The empty state.
    static let emptyText = "No calls yet"
    /// The failed state: the store could not be opened or its observation failed.
    static let failedText = "Calls could not be loaded."
    /// The failed state's retry button.
    static let retryText = "Try again"

    let now: Date
    let calendar: Calendar
    let locale: Locale
    private let formatters: CallTimeFormatters

    init(now: Date, calendar: Calendar, locale: Locale) {
        self.now = now
        self.calendar = calendar
        self.locale = locale
        formatters = CallTimeFormatters(calendar: calendar, locale: locale)
    }

    func row(for entry: CallHistoryEntry) -> CallHistoryRow {
        let trimmed = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = trimmed.isEmpty ? Self.unknownName : trimmed
        return CallHistoryRow(
            id: entry.id,
            name: name,
            initials: AvatarMonogram.initials(for: name),
            tintIndex: AvatarMonogram.tintIndex(for: entry.conversationID, count: MsgrColor.avatarTints.count),
            detail: Self.detail(for: entry),
            timeLabel: timeLabel(entry.startedAt),
            isMissed: entry.outcome == .missed,
            isVideo: entry.video,
            direction: entry.direction,
            peerScreenshotsAllowed: entry.peerScreenshotsAllowed
        )
    }

    /// The row's second line: the call's kind, then its duration or why it did not connect.
    static func detail(for entry: CallHistoryEntry) -> String {
        let media = entry.video ? "video" : "voice"
        let direction = entry.direction == .incoming ? "Incoming" : "Outgoing"
        switch entry.outcome {
        case .missed:
            return "Missed \(media) call"
        case .completed:
            guard let connected = entry.connectedAt, let ended = entry.endedAt else {
                return "\(direction) \(media) call"
            }
            let seconds = Int((ended - connected) / 1000)
            return "\(direction) \(media) call · \(CallDurationFormatter.string(seconds: seconds))"
        case .declined:
            return "\(direction) \(media) call · Declined"
        case .unanswered:
            return "\(direction) \(media) call · No answer"
        case .busy:
            return "\(direction) \(media) call · Busy"
        case .failed:
            return "\(direction) \(media) call · Failed"
        }
    }

    /// HH:mm today, "Yesterday", the short weekday within the last six days, else "d MMM" (the chat list's rule).
    func timeLabel(_ milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        switch days {
        case ...0:
            return formatters.hourMinute.string(from: date)
        case 1:
            return "Yesterday"
        case 2 ... 6:
            return formatters.weekday.string(from: date)
        default:
            return formatters.dayMonth.string(from: date)
        }
    }
}

/// The Calls tab's three time formatters ("HH:mm", "EEE", "d MMM"), each configured once with the presenter's
/// calendar, its time zone and locale.
///
/// `@unchecked Sendable` because nothing mutates a formatter after `init` and `DateFormatter.string(from:)` is
/// thread-safe (iOS 7+ / macOS 10.9+). Every stored property is an immutable `let`.
private final class CallTimeFormatters: @unchecked Sendable {
    let hourMinute: DateFormatter
    let weekday: DateFormatter
    let dayMonth: DateFormatter

    init(calendar: Calendar, locale: Locale) {
        hourMinute = Self.formatter("HH:mm", calendar: calendar, locale: locale)
        weekday = Self.formatter("EEE", calendar: calendar, locale: locale)
        dayMonth = Self.formatter("d MMM", calendar: calendar, locale: locale)
    }

    private static func formatter(_ pattern: String, calendar: Calendar, locale: Locale) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = locale
        formatter.dateFormat = pattern
        return formatter
    }
}

/// The Calls tab's model (MSGR-8.8-IOS): call history read from the encrypted store and kept current by its live
/// observation (`MessageStore.callHistoryUpdates`), so a call recorded by `CallHistoryRecorder` — from any writer, on
/// any thread — appears without a reload.
///
/// The store opens off the main actor on the first `start()` (and again on a later one if it failed); `stop()` ends
/// the observation.
@MainActor
@Observable
final class CallHistoryModel {
    enum State: Equatable {
        case loading
        case loaded
        case failed
    }

    private(set) var state: State = .loading
    private(set) var rows: [CallHistoryRow] = []

    @ObservationIgnored private let makeStore: @Sendable () throws -> MessageStore
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let locale: Locale
    @ObservationIgnored private var observation: Task<Void, Never>?

    init(
        makeStore: @escaping @Sendable () throws -> MessageStore,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current,
        locale: Locale = .current
    ) {
        self.makeStore = makeStore
        self.now = now
        self.calendar = calendar
        self.locale = locale
    }

    /// Opens the store and observes call history. Idempotent while an observation runs.
    func start() {
        guard observation == nil else { return }
        state = rows.isEmpty ? .loading : state
        let makeStore = makeStore
        observation = Task { [weak self] in
            let store = await Task.detached(priority: .userInitiated) { try? makeStore() }.value
            guard !Task.isCancelled else { return }
            guard let store else {
                self?.failed()
                return
            }
            do {
                for try await entries in store.callHistoryUpdates() {
                    guard !Task.isCancelled, let self else { return }
                    apply(entries)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed()
            }
        }
    }

    func stop() {
        observation?.cancel()
        observation = nil
    }

    private func apply(_ entries: [CallHistoryEntry]) {
        let presenter = CallHistoryPresenter(now: now(), calendar: calendar, locale: locale)
        rows = entries.map(presenter.row(for:))
        state = .loaded
    }

    private func failed() {
        state = .failed
        observation = nil
    }
}
