import Foundation

/// MSGR-6.19-IOS (Jira MSGR-636): the own-device copy of a group message. The relay hands the sender's other devices
/// the group batch too, but no sender key or group key ever goes to the own aci, so they cannot read it; after every
/// ACCEPTED group text and attachment the sender also sends them a `groupSentSync` (wire kind `sentSync` with
/// `groupId`, docs/content-schema.md "Group sent sync") through the SAME own-device fan-out as a 1:1 copy
/// (`submitSync`: `GET /devices`, one `sync` batch to `PUT /messages/{own aci}`, one 409 / 410 retry).
///
/// Invariants:
/// - Called only after the group batch was accepted and the row marked `sent`; never for a typing signal, a story or
///   Note to Self.
/// - Never for a view-once attachment (MSGR-11.229-IOS): the copy would hand every own device the per-file key of a
///   photo meant to be opened once, by its recipients only. Nothing is lost — the sender keeps no copy of a view-once
///   photo (MSGR-5.5-IOS: "the sender never keeps the original"), a receiving device stores nothing from an attachment
///   copy anyway, and the 1:1 `sendAttachment` path sends no own-device copy at all. Answered as `.notNeeded`.
/// - Best effort, like `syncSent`: it never throws and never fails the group send; its outcome is returned to tests.
extension MessageSender {
    /// Sends this account's other devices their copy of `document`, which went to group `groupID` at `timestamp`.
    @discardableResult
    func syncGroupSent(_ document: ContentDocument, groupID: String, timestamp: Int64) async -> SyncOutcome {
        if case let .attachment(_, _, attachments, _, _) = document, attachments.contains(where: \.viewOnce) {
            return .notNeeded
        }
        let sync = ContentDocument.groupSentSync(groupId: groupID.lowercased(), timestamp: timestamp, content: document)
        do throws(MessageSendFailure) {
            return try await submitSync(encoded: sync.encoded(), timestamp: timestamp) ? .sent : .notNeeded
        } catch {
            return .failed(error)
        }
    }
}
