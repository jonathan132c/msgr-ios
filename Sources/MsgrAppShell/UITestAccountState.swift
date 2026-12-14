#if DEBUG
    import Foundation
    import MsgrAPI
    import MsgrDesign
    import MsgrProtocol
    import MsgrStorage
    import Observation
    import SwiftUI

    /// DEBUG builds only (MSGR-32.4-IOS): `-msgr-ui-test-account-state vector`, honoured ONLY together with
    /// `-msgr-ui-test-initial-sync` (the linked iPad whose "phone" is in-process). It exercises the PRODUCTION start
    /// gate
    /// and publisher with no relay:
    /// - the publisher is the production `AccountStatePublisher` over the launch's throwaway store, started through
    ///   `AppEnvironment.startAccountStatePublisher` (the real completion marker, the real `initialStateProgress`
    /// feed),
    ///   but its sender only records the KIND of each document it would have sent (`sent=` of the probe, never
    /// content);
    /// - once the gate has started it, the in-process phone delivers the vector's `sentSync text` ("hi"), and on a tap
    /// of
    ///   `ui-test-account-state-edit` its `sentSync edit` ("fixed"), through `AccountStateUITestRelay` — the production
    ///   decoder, routing and `MessageStore.apply`, so the chat list and the open conversation update live.
    /// Compiled out of Release; nothing here is reachable from the delivery path.
    enum UITestAccountState {
        static let argument = "-msgr-ui-test-account-state"
        static let probeIdentifier = "ui-test-account-state"
        static let editIdentifier = "ui-test-account-state-edit"
        /// The vector's peer (`Tests/Fixtures/linked-account-state-vectors.json` `peerAci`).
        static let peerAci = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

        /// Whether this launch asked for the stub: the argument AND the initial-sync stub that makes the device linked.
        static func isRequested(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            guard UITestLaunchMode.isActive(arguments: arguments), UITestInitialSync.mode(arguments) != nil,
                  let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1)
            else { return false }
            return arguments[index + 1] == "vector"
        }

        /// What the probe shows; kinds and counts only, never a body, name or aci.
        @MainActor
        @Observable
        final class Probe {
            private(set) var started = false
            private(set) var applied = 0
            private(set) var sent: [String] = []
            private(set) var conversationID = "none"

            var value: String {
                "started=\(started ? 1 : 0) applied=\(applied) sent=\(sent.joined(separator: ",")) "
                    + "conversation=\(conversationID)"
            }

            func recordStarted() {
                started = true
            }

            func recordApplied(conversationID id: String?) {
                applied += 1
                if let id {
                    conversationID = id
                }
            }

            func recordSent(_ kind: String) {
                sent.append(kind)
            }
        }

        @MainActor static let probe = Probe()
        /// The process's one running stub (the edit button reads it).
        @MainActor private(set) static var shared: Stub?

        /// The sender that records instead of sending.
        struct RecordingSender: AccountStateSyncing {
            let record: @Sendable (String) -> Void
            let aci: String

            func syncAccountState(_ state: ContentDocument.AccountState) async -> MessageSender.SyncOutcome {
                record(state.kind)
                return .sent
            }

            func ownAci() async -> String? {
                aci
            }

            func accountStateTimestamp() async -> Int64 {
                Int64(Date().timeIntervalSince1970 * 1000)
            }
        }

        /// Builds and starts the stub for a launch that asked for one; nil otherwise.
        @MainActor
        static func startIfRequested(
            database: LaunchDatabase,
            credential: DeviceCredential,
            progress: InitialStateProgressFeed
        ) -> Stub? {
            guard isRequested(), let opened = try? database.database() else { return nil }
            let probe = probe
            let sender = RecordingSender(
                record: { kind in Task { @MainActor in probe.recordSent(kind) } },
                aci: credential.aci
            )
            let (publisher, start) = AppEnvironment.startAccountStatePublisher(
                sender: sender, database: opened, credential: credential, progress: progress
            )
            let stub = Stub(
                publisher: publisher,
                messages: MessageStore(database: opened),
                conversations: ConversationStore(database: opened),
                ownAci: credential.aci
            )
            shared = stub
            Task {
                await start.value
                guard await publisher.isStarted else { return }
                await MainActor.run { probe.recordStarted() }
                await stub.deliver(AccountStateUITestRelay.sentText)
            }
            return stub
        }

        /// The in-process phone. It also OWNS the launch's publisher, as `DeliveryModel.Parts.accountState` does in
        /// production: the publisher observes `[weak self]`, so without an owner it is released once the launch task
        /// ends and no later local change (a folder made here) is ever published.
        final class Stub: @unchecked Sendable {
            let publisher: AccountStatePublisher
            private let messages: MessageStore
            private let conversations: ConversationStore
            private let ownAci: String

            init(
                publisher: AccountStatePublisher,
                messages: MessageStore,
                conversations: ConversationStore,
                ownAci: String
            ) {
                self.publisher = publisher
                self.messages = messages
                self.conversations = conversations
                self.ownAci = ownAci
            }

            /// Applies one vector document, then tells the probe.
            func deliver(_ json: String) async {
                let applied = AccountStateUITestRelay.apply(json, messages: messages, ownAci: ownAci)
                guard applied else { return }
                let conversation = try? conversations.openOrCreateDirectConversation(aci: UITestAccountState.peerAci)
                await MainActor.run { UITestAccountState.probe.recordApplied(conversationID: conversation) }
            }
        }
    }

    /// The probe a UI test waits on (never a fixed sleep) and the button that delivers the phone's edit.
    @MainActor
    struct UITestAccountStateProbeView: View {
        var body: some View {
            VStack(spacing: 0) {
                Color.clear
                    .frame(width: 8, height: 8)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel("account state")
                    .accessibilityValue(UITestAccountState.probe.value)
                    .accessibilityIdentifier(UITestAccountState.probeIdentifier)
                Button("Edit") {
                    Task { await UITestAccountState.shared?.deliver(AccountStateUITestRelay.sentEdit) }
                }
                .buttonStyle(MsgrPressStyle())
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier(UITestAccountState.editIdentifier)
            }
            // Beside (never over) the initial-sync release button, which shares this overlay's corner.
            .padding(.trailing, 64)
        }
    }
#endif
