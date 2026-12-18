import Foundation

/// MSGR-33.7-IOS: Add members' screenshot warning dot, following the candidates' stored flag while the screen shows.
extension AddMembersModel {
    /// Whether `candidate`'s avatar (row and chip) draws the screenshot warning dot.
    func allowsScreenshots(_ candidate: AddMemberCandidate) -> Bool {
        screenshotHandles?.contains(candidate.id) ?? candidate.screenshotsAllowed
    }

    /// Follows the candidates' stored flag while the screen shows (its `.task(id:)`, beside verification), so a change
    /// redraws the dot without reopening. A stale observation never overwrites a newer one.
    func observeScreenshotFlags(for ids: Set<String>) async {
        guard !Task.isCancelled, ids == verificationCandidateIDs else { return }
        let observationID = UUID()
        screenshotObservationID = observationID
        await groups.observeScreenshotsAllowedHandles(for: ids) { handles in
            guard !Task.isCancelled, self.screenshotObservationID == observationID else { return }
            self.screenshotHandles = handles
        }
    }
}
