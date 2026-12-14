#if DEBUG
    import Foundation
    import MsgrAPI
    import MsgrProtocol
    import MsgrRegistration
    import MsgrStorage
    import Observation
    import SwiftUI

    /// DEBUG builds only (MSGR-32.14-IOS): `-msgr-ui-test-history-import transfer|start-fresh|corrupt`, honoured ONLY
    /// together with `-msgr-ui-test-initial-sync` (the linked iPad whose "phone" is in-process). It seeds the
    /// PRODUCTION `HistoryImportCoordinator` with a scripted provisioning channel whose first frame is the phone's
    /// decision — sealed by the production sealer to the contract vector's link-session key — and an in-process
    /// fetcher that serves an archive built with the published contract primitives (`HistoryUITestArchive`). The
    /// archive's conversations ARE the initial-state vector's (conv-alice, conv-group, note-to-self), so its messages
    /// land in EXISTING conversations. No network, no relay. Compiled out of Release.
    enum UITestHistoryImport {
        static let argument = "-msgr-ui-test-history-import"
        static let probeIdentifier = "ui-test-history-import-state"
        static let aliceAci = "11111111-1111-4111-8111-111111111111"
        static let bobAci = "22222222-2222-4222-8222-222222222222"
        /// The text a UI test looks for in the conversation.
        static let marker = "History: hello from the phone"

        enum Mode: String {
            case transfer
            case startFresh = "start-fresh"
            case corrupt
        }

        static func mode(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Mode? {
            guard UITestLaunchMode.isActive(arguments: arguments), UITestInitialSync.mode(arguments) != nil,
                  let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1)
            else { return nil }
            return Mode(rawValue: arguments[index + 1])
        }

        static var isRequested: Bool {
            mode() != nil
        }

        /// What the probe shows: the coordinator's state and, once the importer ran, whether the initial-state
        /// completion marker already existed at that moment.
        @MainActor
        @Observable
        final class Probe {
            private(set) var label = "waiting"
            @ObservationIgnored private var afterMarker: Bool?

            func record(_ state: HistoryImportState) {
                label = afterMarker.map { "\(state.probeLabel) afterMarker=\($0)" } ?? state.probeLabel
            }

            func recordMarker(_ present: Bool) {
                afterMarker = present
            }
        }

        @MainActor static let probe = Probe()

        /// The coordinator of a launch that asked for one, over the launch's throwaway database and attachment store.
        @MainActor
        static func makeCoordinator(
            database: LaunchDatabase,
            attachments: EncryptedAttachmentStore
        ) -> HistoryImportCoordinator? {
            guard let mode = mode() else { return nil }
            let binding = HistoryTransferEnvelope.Binding(
                aci: "00000000-0000-4000-8000-000000000001", deviceId: 2, linkCode: "L"
            )
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let built: HistoryUITestArchive.Built? = switch mode {
            case .startFresh:
                HistoryUITestArchive.startFresh(binding: binding)
            case .transfer, .corrupt:
                HistoryUITestArchive.transfer(
                    binding: binding, conversations: conversations, messages: messages(now: now), now: now,
                    corrupt: mode == .corrupt
                )
            }
            guard let built else { return nil }
            let handoff = HistoryHandoff(
                channel: Channel(decision: built.decision), key: built.key, binding: binding, linkStartedAt: now - 1000
            )
            let fetcher = Fetcher(parts: built.parts)
            let probe = probe
            let coordinator = HistoryImportCoordinator(handoff: handoff) { linkStartedAt in
                guard let opened = try? database.database() else { return nil }
                probe.recordMarker((try? LinkedStateImportStore(database: opened).isInitialSyncComplete()) ?? false)
                return HistoryImporter(
                    fetcher: fetcher,
                    attachments: attachments,
                    store: HistoryImportStore(database: opened),
                    now: { Int64(Date().timeIntervalSince1970 * 1000) },
                    linkStartedAt: linkStartedAt
                )
            }
            coordinator.observer = { probe.record($0) }
            coordinator.start()
            return coordinator
        }

        /// The initial-state vector's conversations, as the phone's manifest names them.
        static let conversations: [HistoryArchiveManifest.Conversation] = [
            .init(id: "conv-alice", kind: "direct", title: "Alice Liddell", peerAci: aliceAci),
            .init(id: "conv-group", kind: "group", title: "Book club", peerAci: nil),
            .init(id: "note-to-self", kind: "noteToSelf", title: nil, peerAci: nil),
        ]

        static func messages(now: Int64) -> [HistoryArchiveManifest.Message] {
            let day: Int64 = 86_400_000
            return [
                .init(
                    id: "m1", conversationId: "conv-alice", timestamp: now - 3 * day, direction: "incoming",
                    senderAci: aliceAci, body: marker
                ),
                .init(
                    id: "m2", conversationId: "conv-alice", timestamp: now - 3 * day + 1000, direction: "outgoing",
                    senderAci: nil, body: "History: reply from the phone"
                ),
                .init(
                    id: "m3", conversationId: "conv-group", timestamp: now - 2 * day, direction: "incoming",
                    senderAci: bobAci, body: "History: group hello"
                ),
                .init(
                    id: "m4", conversationId: "note-to-self", timestamp: now - day, direction: "outgoing",
                    senderAci: nil, body: "History: note to self"
                ),
            ]
        }

        /// The scripted socket: its one frame is the phone's decision.
        struct Channel: ProvisioningChannel {
            let decision: ProvisioningEnvelopeBody
            var address: String {
                "ui-test-history"
            }

            func envelope() async throws(ProvisioningSocketFailure) -> ProvisioningEnvelopeBody {
                decision
            }

            func cancel() {}
        }

        /// The in-process relay: ciphertext by attachment id, each download a fresh temporary file.
        struct Fetcher: HistoryArchiveFetching {
            let parts: [String: Data]

            func download(attachmentId: String) async throws(HistoryFetchFailure) -> URL {
                guard let data = parts[attachmentId] else { throw HistoryFetchFailure() }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString.lowercased())
                do {
                    try data.write(to: url, options: [.atomic, .completeFileProtection])
                } catch {
                    throw HistoryFetchFailure()
                }
                return url
            }
        }
    }

    extension HistoryImportState {
        /// The probe's word for a state; no id, key or byte.
        var probeLabel: String {
            switch self {
            case .waiting: "waiting"
            case .holding: "holding"
            case .importing: "importing"
            case .timedOut: "timedOut"
            case .stopped: "stopped"
            case .closed: "closed"
            case .refused: "refused"
            case .startFresh: "startFresh"
            case let .finished(outcome):
                switch outcome {
                case .imported: "imported"
                case .startFresh: "startFresh"
                case .expired: "expired"
                case .downloadFailed: "downloadFailed"
                case .digestMismatch: "digestMismatch"
                case .decryptFailed: "decryptFailed"
                case .malformed: "malformed"
                case .alreadyImported: "alreadyImported"
                case .initialStateMissing: "initialStateMissing"
                case .storeFailed: "storeFailed"
                }
            }
        }
    }

    /// The invisible probe a history UI test waits on (never a fixed sleep).
    @MainActor
    struct UITestHistoryImportProbeView: View {
        var body: some View {
            Color.clear
                .frame(width: 8, height: 8)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel(UITestHistoryImport.probe.label)
                .accessibilityIdentifier(UITestHistoryImport.probeIdentifier)
        }
    }
#endif
