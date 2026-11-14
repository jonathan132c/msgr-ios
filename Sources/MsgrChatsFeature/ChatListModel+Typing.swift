import Foundation
import MsgrStorage

// MARK: - Typing in the chat list (MSGR-22.4-IOS)

/// Kept outside the class body so the model stays within SwiftLint's type_body_length.
///
/// The rows are built from the latest snapshot's entries and the seam's typers together, so a typing change re-renders
/// the list without a store read, and a store change keeps the typing on its row. Whether a row may show typing is
/// `ChatRowPresenter.showsTyping` (never muted, blocked or Note to Self; requests are never rows). Every conversation's
/// typers are kept, on screen or not — the list draws, and so animates, only the visible rows. Nothing is announced.
extension ChatListModel {
    /// Starts reading the typing seam (once; `start()` calls it).
    func startTyping() {
        guard typingObservation == nil, let typing else { return }
        let updates = typing.typingUpdates()
        typingObservation = Task { [weak self] in
            for await typers in updates {
                guard !Task.isCancelled, let self else { return }
                applyTypers(typers)
            }
        }
    }

    /// Stops reading the typing seam (`stop()` calls it); the rows drop their typing until the next `start()`.
    func stopTyping() {
        typingObservation?.cancel()
        typingObservation = nil
        if !typers.isEmpty {
            applyTypers([:])
        }
    }

    /// The seam's latest typers; the rows rebuild only when they changed.
    func applyTypers(_ latest: [String: ChatListTypers]) {
        guard latest != typers else { return }
        typers = latest
        rebuildRows()
    }

    /// The rows for the latest entries and typers.
    func rebuildRows() {
        let presenter = ChatRowPresenter(now: now(), calendar: calendar, locale: locale)
        rows = entries.map { presenter.row(for: $0, typers: typers[$0.id]) }
    }
}
