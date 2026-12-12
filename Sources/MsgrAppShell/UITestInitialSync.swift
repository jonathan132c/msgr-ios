#if DEBUG
    import Foundation
    import MsgrDesign
    import MsgrProtocol
    import MsgrStorage
    import SwiftUI

    /// DEBUG builds only (MSGR-32.13-IOS): `-msgr-ui-test-initial-sync hold|complete` makes a registered UI-test launch
    /// a LINKED iPad (device id 2) whose "phone" is in-process: on a request it feeds the PUBLISHED linked-state
    /// vector (Tests/Fixtures/linked-initial-state-vector.json, pinned equal by UITestInitialSyncTests) to the
    /// PRODUCTION `LinkedStateImporter` over the launch's throwaway SQLCipher database — in three chunks, shuffled,
    /// one of them twice. No network, no relay. `hold` withholds the last chunk until the
    /// `ui-test-initial-sync-release` probe button is tapped, so a UI test can look at the overlay before the
    /// completion marker exists. Compiled out of Release.
    enum UITestInitialSync {
        static let argument = "-msgr-ui-test-initial-sync"
        static let snapshotId = "5b1e2c3d-4f5a-4b6c-8d7e-9f0a1b2c3d4e"
        static let timestamp: Int64 = 1_800_000_900_000
        /// The vector's `snapshot` bytes (the canonical `msgr-linked-initial-state-v1` document), in readable pieces.
        static let vector = Data([
            #"{"contacts":[{"aci":"11111111-1111-4111-8111-111111111111","#,
            #""numberHashes":["aGFzaC1hbGljZS0x","aGFzaC1hbGljZS0y"],"#,
            #""profileKey":"oaGhoaGhoaGhoaGhoaGhoaGhoaGhoaGhoaGhoaGhoaE="},"#,
            #"{"aci":"22222222-2222-4222-8222-222222222222","numberHashes":["aGFzaC1ib2I="]},"#,
            #"{"aci":"33333333-3333-4333-8333-333333333333","numberHashes":[],"username":"cara.07"}],"#,
            #""conversations":[{"blocked":false,"id":"conv-alice","kind":"direct","pinned":true,"#,
            #""recipientAci":"11111111-1111-4111-8111-111111111111","requestState":"accepted","timerSeconds":3600,"#,
            #""title":"Alice Liddell"},"#,
            #"{"blocked":true,"id":"conv-cara","kind":"direct","pinned":false,"#,
            #""recipientAci":"33333333-3333-4333-8333-333333333333","requestState":"pending","timerSeconds":0},"#,
            #"{"blocked":false,"groupId":"44444444-4444-4444-8444-444444444444","id":"conv-group","kind":"group","#,
            #""pinned":false,"requestState":"accepted","timerSeconds":86400,"title":"Book club"},"#,
            #"{"blocked":false,"id":"note-to-self","kind":"noteToSelf","pinned":true,"requestState":"accepted","#,
            #""timerSeconds":0,"title":"Note to Self"}],"#,
            #""groups":[{"description":"Tuesdays","groupId":"44444444-4444-4444-8444-444444444444","#,
            #""inviteLinkApproval":true,"inviteLinkId":"0123456789abcdef0123456789abcdef","#,
            #""key":"a2tra2tra2tra2tra2tra2tra2tra2tra2tra2tra2s=","#,
            #""members":[{"aci":"0a0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a","role":"admin"},"#,
            #"{"aci":"22222222-2222-4222-8222-222222222222","role":"member"}],"name":"Book club","#,
            #""permissions":{"addMembers":"members","editInfo":"admins","#,
            #""pinMessages":"admins","sendMessages":"members"},"#,
            #""revision":3,"timerSeconds":86400}],"#,
            #""settings":{"defaultTimerSeconds":604800,"findByNumber":"nobody","linkPreviews":false,"#,
            #""numberVisibility":"myContacts","readReceipts":false,"typingIndicators":true,"#,
            #""username":"phone.42"},"v":1}"#,
        ].joined().utf8)

        enum Mode: String {
            /// The last chunk waits for the release button.
            case hold
            /// Every chunk is delivered at once.
            case complete
        }

        static func mode(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Mode? {
            guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else {
                return nil
            }
            return Mode(rawValue: arguments[index + 1])
        }

        /// The launch's credential device id: this mode links an iPad (device 2); every other launch keeps device 1.
        static func deviceId(_ arguments: [String]) -> Int {
            mode(arguments) == nil ? 1 : 2
        }

        /// The vector cut into three consecutive ranges of one response, in the order they are delivered: 2, 0, 2
        /// again, then 1 (so the first arrival is out of order and one chunk is a duplicate).
        static func deliveryOrder() -> [ContentDocument.SnapshotChunk] {
            let size = (vector.count + 2) / 3
            let parts = (0 ..< 3).compactMap { index -> ContentDocument.SnapshotChunk? in
                let start = index * size
                let end = min(start + size, vector.count)
                return ContentDocument.SnapshotChunk(
                    timestamp: timestamp,
                    snapshotId: snapshotId,
                    index: index,
                    total: 3,
                    data: Data(vector[start ..< end])
                )
            }
            guard parts.count == 3 else { return [] }
            return [parts[2], parts[0], parts[2], parts[1]]
        }

        /// The one stub of this process, set when a model asked for it.
        private(set) nonisolated(unsafe) static var shared: Stub?

        static var isHold: Bool {
            mode() == .hold
        }

        /// The stub for a launch that asked for one, over `database`'s throwaway store; nil otherwise.
        static func requested(database: LaunchDatabase, progress: InitialStateProgressFeed) -> Stub? {
            guard let mode = mode(), let opened = try? database.database() else { return nil }
            let stub = Stub(
                importer: LinkedStateImporter(store: LinkedStateImportStore(database: opened), progress: progress),
                holdsLast: mode == .hold
            )
            shared = stub
            return stub
        }

        /// The in-process phone: answers every request with the vector.
        final class Stub: @unchecked Sendable {
            private let importer: LinkedStateImporter
            private let lock = NSLock()
            private var held: [ContentDocument.SnapshotChunk] = []
            private let holdsLast: Bool

            init(importer: LinkedStateImporter, holdsLast: Bool) {
                self.importer = importer
                self.holdsLast = holdsLast
            }

            func request() async {
                let order = UITestInitialSync.deliveryOrder()
                for chunk in order {
                    if holdsLast, chunk.index == 1 {
                        lock.withLock { held = [chunk] }
                        continue
                    }
                    await importer.receive(IncomingSnapshotChunk(chunk: chunk))
                }
            }

            /// Delivers what `hold` withheld.
            func release() async {
                let chunks = lock.withLock { () -> [ContentDocument.SnapshotChunk] in
                    defer { held = [] }
                    return held
                }
                for chunk in chunks {
                    await importer.receive(IncomingSnapshotChunk(chunk: chunk))
                }
            }
        }
    }

    /// The `hold` mode's probe button: delivers the withheld chunk through the production importer.
    struct UITestInitialSyncReleaseButton: View {
        var body: some View {
            Button("Release") {
                Task { await UITestInitialSync.shared?.release() }
            }
            .buttonStyle(MsgrPressStyle())
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier("ui-test-initial-sync-release")
        }
    }
#endif
