#if DEBUG
    import Foundation
    import MsgrAPI
    @testable import MsgrAppShell
    import MsgrProtocol
    import XCTest

    /// MSGR-32.14-IOS: the DEBUG-only in-process phone behind `-msgr-ui-test-history-import` is honoured only with the
    /// initial-sync stub, speaks the PRODUCTION decision seal and importer, and names the initial-state vector's own
    /// conversations — so the focused UI run exercises the path the app ships.
    @MainActor
    final class UITestHistoryImportTests: XCTestCase {
        private let base = [UITestLaunchMode.argument, UITestInitialSync.argument, "complete"]

        func testTheModeNeedsTheUITestLaunchTheInitialSyncStubAndAKnownValue() {
            XCTAssertEqual(
                UITestHistoryImport.mode(base + [UITestHistoryImport.argument, "transfer"]), .transfer
            )
            XCTAssertEqual(
                UITestHistoryImport.mode(base + [UITestHistoryImport.argument, "start-fresh"]), .startFresh
            )
            XCTAssertEqual(UITestHistoryImport.mode(base + [UITestHistoryImport.argument, "corrupt"]), .corrupt)
            XCTAssertNil(UITestHistoryImport.mode(base + [UITestHistoryImport.argument, "other"]))
            XCTAssertNil(UITestHistoryImport.mode([UITestHistoryImport.argument, "transfer"]), "no UI-test launch")
            XCTAssertNil(
                UITestHistoryImport.mode([UITestLaunchMode.argument, UITestHistoryImport.argument, "transfer"]),
                "never without the initial-sync stub"
            )
        }

        func testTheArchiveNamesTheInitialStateVectorsConversations() throws {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/linked-initial-state-vector.json")
            let vector = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let snapshot = try XCTUnwrap(vector["snapshot"] as? String)
            let document = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(snapshot.utf8)) as? [String: Any]
            )
            let ids = (document["conversations"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }

            for conversation in UITestHistoryImport.conversations {
                XCTAssertTrue(ids.contains(conversation.id), "\(conversation.id) is an initial-state conversation")
            }
            let messages = UITestHistoryImport.messages(now: 1_800_000_000_000)
            let known = Set(UITestHistoryImport.conversations.map(\.id))
            XCTAssertTrue(messages.allSatisfy { known.contains($0.conversationId) })
            XCTAssertTrue(messages.contains { $0.body == UITestHistoryImport.marker })
        }

        func testTheScriptedPhoneSpeaksTheProductionDecisionAndServesTheArchive() async throws {
            let binding = HistoryTransferEnvelope.Binding(
                aci: "00000000-0000-4000-8000-000000000001", deviceId: 2, linkCode: "L"
            )
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            let built = try XCTUnwrap(
                HistoryUITestArchive.transfer(
                    binding: binding, conversations: UITestHistoryImport.conversations,
                    messages: UITestHistoryImport.messages(now: now), now: now, corrupt: false
                )
            )
            let plaintext = try XCTUnwrap(built.key.open(built.decision, expecting: binding))
            XCTAssertEqual(plaintext.decision, .transfer)
            let archive = try XCTUnwrap(plaintext.archive)

            let channel = UITestHistoryImport.Channel(decision: built.decision)
            let frame = try await channel.envelope()
            XCTAssertEqual(frame, built.decision)
            let fetcher = UITestHistoryImport.Fetcher(parts: built.parts)
            let url = try await fetcher.download(attachmentId: archive.indexAttachmentId)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertEqual(try Data(contentsOf: url), built.parts[archive.indexAttachmentId])
            do throws(HistoryFetchFailure) {
                _ = try await fetcher.download(attachmentId: "00000000-0000-4000-8000-0000000000ee")
                XCTFail("an id the relay does not hold is a failed download")
            } catch {
                XCTAssertEqual(error, HistoryFetchFailure())
            }
        }

        func testTheProbeNamesEveryStateWithoutAnyPayload() {
            XCTAssertEqual(HistoryImportState.finished(.imported(messages: 4, media: 0)).probeLabel, "imported")
            XCTAssertEqual(HistoryImportState.startFresh.probeLabel, "startFresh")
            XCTAssertEqual(HistoryImportState.finished(.digestMismatch).probeLabel, "digestMismatch")
            XCTAssertEqual(HistoryImportState.finished(.decryptFailed).probeLabel, "decryptFailed")
            XCTAssertEqual(HistoryImportState.holding.probeLabel, "holding")
            let probe = UITestHistoryImport.Probe()
            probe.record(.holding)
            XCTAssertEqual(probe.label, "holding", "no marker fact before an importer ran")
            probe.recordMarker(true)
            probe.record(.finished(.imported(messages: 4, media: 0)))
            XCTAssertEqual(probe.label, "imported afterMarker=true")
        }
    }
#endif
