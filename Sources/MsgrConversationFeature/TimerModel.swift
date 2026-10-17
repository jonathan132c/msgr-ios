import Foundation
import MsgrCore
import Observation

/// The Timer screen's state (MSGR-5.3-IOS): which of the nine options is selected and the Custom time picker. The
/// same screen serves a conversation (saving through `ConversationMessaging.setTimer`, which stores the timer, inserts
/// the system row and tells the peer) and the Privacy screen's Default timer for new chats (saving the
/// `defaultTimerSeconds` preference); the caller passes the `save` closure, so this module never knows which.
///
/// Invariants:
/// - The selection moves at once and is put back if `save` throws (`saveFailed` says so until the next pick).
/// - Re-picking the selected value saves nothing; a custom duration outside 1 second … 4 weeks cannot be set.
/// - `timerChanged` keeps an open screen on the stored timer without ever overriding a save still in flight.
/// - Nothing here logs or reaches the network itself.
@Observable
@MainActor
public final class TimerModel {
    /// The stored timer in seconds (0 = Off).
    public private(set) var selectedSeconds: Int
    /// The nine rows for `selectedSeconds`.
    public var rows: [TimerOptionRow] {
        TimerPresenter.rows(selectedSeconds: selectedSeconds)
    }

    /// Whether the Custom time duration picker is shown.
    public var isPickingCustom = false
    /// The picker's wheels, seeded from the current timer when it opens.
    public var customParts = TimerPresenter.parts(seconds: DisappearingTimer.hour)
    /// The last save threw; cleared by the next pick.
    public private(set) var saveFailed = false
    /// The back button's label ("Back to conversation" / "Back to privacy").
    public let backLabel: String

    @ObservationIgnored private let save: @Sendable (Int) async throws -> Void

    public init(
        selectedSeconds: Int?,
        backLabel: String = TimerPresenter.backToConversation,
        save: @escaping @Sendable (Int) async throws -> Void
    ) {
        self.selectedSeconds = DisappearingTimer.normalized(selectedSeconds)
        self.backLabel = backLabel
        self.save = save
    }

    /// A tap on a row: a preset is selected and saved; Custom time opens the duration picker. Returns the save task
    /// (nil when nothing is saved), so a caller can await its outcome.
    @discardableResult
    public func select(_ option: DisappearingTimer.Option) -> Task<Void, Never>? {
        switch option {
        case let .preset(seconds):
            return apply(seconds)
        case .custom:
            customParts = TimerPresenter.parts(
                seconds: selectedSeconds > 0 ? selectedSeconds : DisappearingTimer.hour
            )
            isPickingCustom = true
            return nil
        }
    }

    /// Whether the picker's wheels show a duration Set timer can save: 1 second … 4 weeks exactly as dialed
    /// (MSGR-11.25-IOS). The screen disables Set timer and says why otherwise.
    public var canConfirmCustom: Bool {
        customParts.isWithinBounds
    }

    /// The picker's Set timer: saves the dialed duration and closes it. A duration outside 1 second … 4 weeks is
    /// refused — the picker stays open and nothing is saved — instead of being silently clamped to another value.
    @discardableResult
    public func confirmCustom() -> Task<Void, Never>? {
        guard canConfirmCustom else { return nil }
        isPickingCustom = false
        return apply(customParts.totalSeconds)
    }

    /// The picker's Cancel: closes it, keeping the selection.
    public func cancelCustom() {
        isPickingCustom = false
    }

    /// The stored timer changed underneath the open screen (MSGR-11.25-IOS): the peer's change, another screen, or the
    /// store committing this screen's own save. The selection follows it at once — unless a save is in flight, when the
    /// latest such value is applied as the last save finishes (after any rollback), so a pending pick and its rollback
    /// are never clobbered. Callers that never call it (Privacy's Default timer) behave as before.
    public func timerChanged(_ seconds: Int?) {
        let value = DisappearingTimer.normalized(seconds)
        guard savesInFlight == 0 else {
            deferredTimer = value
            return
        }
        if selectedSeconds != value {
            selectedSeconds = value
        }
    }

    @ObservationIgnored private var savesInFlight = 0
    /// The latest `timerChanged` value seen while a save was in flight.
    @ObservationIgnored private var deferredTimer: Int?

    private func apply(_ seconds: Int) -> Task<Void, Never>? {
        let value = DisappearingTimer.normalized(seconds)
        saveFailed = false
        guard value != selectedSeconds else { return nil }
        let previous = selectedSeconds
        selectedSeconds = value
        savesInFlight += 1
        let save = save
        return Task { [weak self] in
            var failed = false
            do {
                try await save(value)
            } catch {
                failed = true
            }
            self?.finishSave(value: value, previous: previous, failed: failed)
        }
    }

    private func finishSave(value: Int, previous: Int, failed: Bool) {
        savesInFlight -= 1
        if failed {
            if selectedSeconds == value {
                selectedSeconds = previous
            }
            saveFailed = true
        }
        guard savesInFlight == 0, let deferred = deferredTimer else { return }
        deferredTimer = nil
        if selectedSeconds != deferred {
            selectedSeconds = deferred
        }
    }
}
