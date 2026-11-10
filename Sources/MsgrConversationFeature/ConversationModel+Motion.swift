import Foundation

/// MSGR-21.2-IOS: the model's share of the message entrance, kept outside the class body (its length limit).
/// `MessageMotion.plan` decides which rows of each snapshot enter; the model publishes the running ones
/// (`rowEntrances`, `typingFade`) synchronously with the rows: send() publishes its pending bubble before clearing
/// the draft, and apply() handles received rows. The list's first pass already draws the start pose. Each entrance
/// is dropped once it ended (`settleMotion`), so a row at rest has no `TimelineView`. Equal motion is not re-published.
struct ConversationMotionBookkeeping {
    /// Sends whose synchronously published row is being planned; consumed in that same send() update. From history
    /// the row enters at rest (AC3); its later stored snapshot never starts another entrance.
    var pendingSends = 0
    /// Whether a snapshot was applied since the observation started (the first one is an opening).
    var hasBaseline = false
    /// Whether the message list is at its newest message, read as a snapshot arrives — BEFORE its grown content is
    /// sampled (`ConversationScrollCoordinator.isAtBottom`, installed by `ConversationView`). True without a list.
    var isListAtBottom: @MainActor () -> Bool = { true }
    /// The list's system setting; the DEBUG override is resolved by the shared `TypingIndicatorMotion` seam.
    var systemReduceMotion = false
    /// The clock the entrances run on: the wall clock the list's `TimelineView` reads (tests inject one).
    var now: @Sendable () -> Date = { Date() }
    /// Drops the entrances and the typing fade once they ended.
    var settle: Task<Void, Never>?
}

extension ConversationModel {
    /// Installs where the list reads its position from (`ConversationView`).
    func observeListPosition(_ isAtBottom: @escaping @MainActor () -> Bool) {
        motion.isListAtBottom = isAtBottom
    }

    /// Keep cleanup on the same motion clock and reduced duration as the row's TimelineView.
    func reduceMotionChanged(system: Bool) {
        guard motion.systemReduceMotion != system else { return }
        motion.systemReduceMotion = system
        settleMotion()
    }

    private var isMotionReduced: Bool {
        MessageMotion.isReduced(system: motion.systemReduceMotion)
    }

    /// Decides this snapshot's entrances against the rows the list showed before it (`previous`, nil for an opening)
    /// and publishes them with the ones still running.
    func recordEntrances(previous: [ConversationRow]?, typingBefore: String?) {
        let now = motion.now()
        let plan = MessageMotion.plan(
            previous: previous,
            rows: rows,
            isAtBottom: motion.isListAtBottom(),
            pendingSends: motion.pendingSends,
            typingCleared: typingBefore != nil && typingText == nil
        )
        motion.hasBaseline = true
        motion.pendingSends -= plan.sendsConsumed
        var entrances = rowEntrances.filter { $0.value.isRunning(at: now, reduced: isMotionReduced) }
        if !entrances.isEmpty {
            let ids = Set(rows.map(\.id))
            entrances = entrances.filter { ids.contains($0.key) }
        }
        for planned in plan.entrances {
            entrances[planned.rowID] = MessageEntrance(kind: planned.kind, start: now.addingTimeInterval(planned.delay))
        }
        var fade = typingFade.flatMap { $0.isRunning(at: now) ? $0 : nil }
        if plan.fadesTyping, let typingBefore {
            fade = TypingFade(text: typingBefore, start: now)
        }
        if typingText != nil {
            fade = nil
        }
        publishMotion(entrances: entrances, typingFade: fade)
    }

    /// Forgets every entrance (an observation starting or stopping: the next snapshot is an opening).
    func resetMotion() {
        motion.settle?.cancel()
        motion.settle = nil
        motion.hasBaseline = false
        motion.pendingSends = 0
        publishMotion(entrances: [:], typingFade: nil, schedule: false)
    }

    /// Drops what ended by now and waits for the next end.
    func settleMotion() {
        let now = motion.now()
        publishMotion(
            entrances: rowEntrances.filter { $0.value.isRunning(at: now, reduced: isMotionReduced) },
            typingFade: typingFade.flatMap { $0.isRunning(at: now) ? $0 : nil }
        )
    }

    /// Writes only what changed (the list reads both), then schedules the next settle.
    private func publishMotion(
        entrances: [ConversationRow.ID: MessageEntrance],
        typingFade fade: TypingFade?,
        schedule: Bool = true
    ) {
        if entrances != rowEntrances {
            rowEntrances = entrances
        }
        if fade != typingFade {
            typingFade = fade
        }
        if schedule {
            scheduleMotionSettle()
        }
    }

    /// The first running end: each row loses its TimelineView at its own end, and the typing row leaves layout
    /// before the incoming entrance starts. Reduced entrances use their actual 150 ms end.
    var nextMotionEnd: Date? {
        var ends = rowEntrances.values.map { $0.end(reduced: isMotionReduced) }
        if let fadeEnd = typingFade?.end {
            ends.append(fadeEnd)
        }
        return ends.min()
    }

    /// One task sleeping until the next running end, then settling. Nothing is scheduled while nothing runs.
    private func scheduleMotionSettle() {
        motion.settle?.cancel()
        motion.settle = nil
        guard let next = nextMotionEnd else { return }
        let remaining = max(next.timeIntervalSince(motion.now()), 0)
        let sleep = sleep
        motion.settle = Task { [weak self] in
            guard await (try? sleep(.milliseconds(Int64((remaining * 1000).rounded(.up))))) != nil,
                  !Task.isCancelled
            else { return }
            self?.settleMotion()
        }
    }
}
