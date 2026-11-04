import MsgrCore

/// One radio row of the Timer screen, as drawn.
public struct TimerOptionRow: Equatable, Sendable, Identifiable {
    public let option: DisappearingTimer.Option
    /// The row's label exactly as the artboard spells it ("Off", "30 seconds", …, "Custom time").
    public let label: String
    public let isSelected: Bool
    /// The kebab-case accessibility identifier, e.g. `timer-option-1-week`, `timer-option-custom-time`.
    public let identifier: String
    /// What VoiceOver reads as the row's value: "Selected" (plus the custom duration) or "".
    public let accessibilityValue: String

    public var id: String {
        identifier
    }
}

/// One footnote line under the radio list: an accent label and its muted text.
public struct TimerFootnote: Equatable, Sendable, Identifiable {
    public let label: String
    public let text: String
    /// e.g. `timer-footnote-for-you`.
    public let identifier: String

    public var id: String {
        identifier
    }
}

/// The Timer screen's copy and rows (design/msgr/Timer.dc.html, MSGR-5.3-IOS), pure: the same selection always draws
/// the same rows. The options, their order and labels come from MsgrCore's `DisappearingTimer`, so the screen, the
/// header subtitle and the system rows can never disagree.
public enum TimerPresenter {
    /// The screen title.
    public static let title = "Disappearing messages"
    /// The back button's label when the screen is pushed from a conversation.
    public static let backToConversation = "Back to conversation"
    /// The back button's label when the screen (or Verify safety number) is pushed from the contact profile.
    public static let backToContactProfile = "Back to contact profile"
    /// The back button's label when the screen is pushed from the Privacy screen's Default timer row.
    public static let backToPrivacy = "Back to privacy"
    /// The explainer under the title.
    public static let explanation = "New messages in this chat are removed from every device after the time you pick. "
        + "Everyone in the chat sees when the timer changes."
    /// The duration picker's title (Custom time).
    public static let customTitle = "Custom time"
    /// The duration picker's confirm button.
    public static let customConfirm = "Set timer"
    /// The duration picker's cancel button.
    public static let customCancel = "Cancel"
    /// Shown when saving the choice threw.
    public static let saveFailedText = "Could not change the timer. Try again."

    /// The three footnotes, verbatim and in the artboard's order.
    public static let footnotes: [TimerFootnote] = [
        TimerFootnote(
            label: "For you",
            text: "The countdown starts when you send.",
            identifier: "timer-footnote-for-you"
        ),
        TimerFootnote(
            label: "For them",
            text: "The countdown starts when they read it.",
            identifier: "timer-footnote-for-them"
        ),
        TimerFootnote(
            label: "Backups",
            text: "Timers under 1 day are never backed up.",
            identifier: "timer-footnote-backups"
        ),
    ]

    /// The nine rows for a stored timer (nil and 0 are Off): its preset is selected, or Custom time for any other
    /// duration.
    public static func rows(selectedSeconds: Int?) -> [TimerOptionRow] {
        let selected = DisappearingTimer.option(for: selectedSeconds)
        return DisappearingTimer.options.map { option in
            let isSelected = option == selected
            var value = isSelected ? "Selected" : ""
            if isSelected, option == .custom {
                value += ", \(DisappearingTimer.label(seconds: selectedSeconds))"
            }
            return TimerOptionRow(
                option: option,
                label: option.label,
                isSelected: isSelected,
                identifier: identifier(for: option),
                accessibilityValue: value
            )
        }
    }

    /// `timer-option-` + the label in kebab case.
    public static func identifier(for option: DisappearingTimer.Option) -> String {
        "timer-option-" + option.label.lowercased().split(separator: " ").joined(separator: "-")
    }

    // MARK: - Custom duration

    /// A duration split into the picker's four wheels.
    public struct DurationParts: Equatable, Sendable {
        public var days: Int
        public var hours: Int
        public var minutes: Int
        public var seconds: Int

        public init(days: Int, hours: Int, minutes: Int, seconds: Int) {
            self.days = days
            self.hours = hours
            self.minutes = minutes
            self.seconds = seconds
        }

        /// The total in seconds exactly as dialed, NOT clamped (0d 0h 0m 0s is 0; 28d plus anything is over 4 weeks).
        public var dialedSeconds: Int {
            days * DisappearingTimer.day + hours * DisappearingTimer.hour + minutes * DisappearingTimer.minute + seconds
        }

        /// Whether the dialed total lies in the custom bounds (1 second up to 4 weeks): only then can it be set
        /// (MSGR-11.25-IOS), so the saved timer is always the one on the wheels.
        public var isWithinBounds: Bool {
            DisappearingTimer.customRange.contains(dialedSeconds)
        }

        /// The total in seconds, clamped to the custom bounds (1 second up to 4 weeks).
        public var totalSeconds: Int {
            min(
                max(dialedSeconds, DisappearingTimer.customRange.lowerBound),
                DisappearingTimer.customRange.upperBound
            )
        }
    }

    /// One wheel of the duration picker, with its fixed accessibility key.
    public enum DurationUnit: String, CaseIterable, Sendable {
        case days
        case hours
        case minutes
        case seconds

        /// The unit's singular ("day", "hour", "minute", "second").
        var singular: String {
            String(rawValue.dropLast())
        }

        /// The wheel's values: 0 … 28 days (4 weeks), 0 … 23 hours, 0 … 59 minutes and seconds.
        public var range: ClosedRange<Int> {
            switch self {
            case .days: TimerPresenter.dayRange
            case .hours: 0 ... 23
            case .minutes, .seconds: 0 ... 59
            }
        }

        /// The wheel's accessibility identifier, e.g. `timer-custom-days` (never pluralized by the value).
        public var identifier: String {
            "timer-custom-\(rawValue)"
        }
    }

    /// The text of one wheel row: "1 day", "2 days", "0 seconds", "1 second" — singular only for exactly 1.
    public static func wheelLabel(_ number: Int, unit: DurationUnit) -> String {
        "\(number) \(number == 1 ? unit.singular : unit.rawValue)"
    }

    /// Shown under the wheels while the dialed duration is outside 1 second … 4 weeks (Set timer is disabled).
    public static let customOutOfBoundsText = "Pick a time between 1 second and 4 weeks."

    /// The picker's day wheel: 0 … 28 (4 weeks).
    public static let dayRange = 0 ... DisappearingTimer.maximumSeconds / DisappearingTimer.day

    /// `seconds` (clamped to the custom bounds) as days, hours, minutes and seconds.
    public static func parts(seconds: Int) -> DurationParts {
        let range = DisappearingTimer.customRange
        let value = min(max(seconds, range.lowerBound), range.upperBound)
        return DurationParts(
            days: value / DisappearingTimer.day,
            hours: value % DisappearingTimer.day / DisappearingTimer.hour,
            minutes: value % DisappearingTimer.hour / DisappearingTimer.minute,
            seconds: value % DisappearingTimer.minute
        )
    }
}
