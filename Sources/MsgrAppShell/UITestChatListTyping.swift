#if DEBUG
    import Foundation
    import MsgrChatsFeature
    import MsgrCore
    import MsgrProtocol
    import MsgrStorage

    /// DEBUG builds only (MSGR-22.4-IOS): a UI-test launch builds no delivery (no socket, no EnvelopeProcessor), so
    /// `-msgr-ui-test-typing <scenario>` stands in for the decoded typing documents by feeding a `TypingState` directly
    /// — one whose clock is held, so no entry expires mid-test — and the rows read it through the production seam
    /// (`LiveChatListTyping`), the stored Typing indicators preference included. The production feed (the live
    /// EnvelopeProcessor into `AppEnvironment.typing`) is proven by MsgrProtocolTests' TypingGroupRoutingTests and the
    /// shell's ChatListTypingWiringTests.
    ///
    /// Scenarios over the `artboard` fixture: `mara` (Mara Okafor's 1:1), `group-1` / `group-2` / `group-3` (Ines, then
    /// Jonas, then Ama in Tenants Union), `three-rows` (Mara, Jonas Reyes and Priya Lal at once), `three-offscreen`
    /// (Mara plus `filler-18` and `filler-19`, which start off screen under `-msgr-ui-test-typing-filler 20`),
    /// `request` (the pending message request `request-unknown`, with Jonas Reyes as the control). The chat list's
    /// probe (`UITestChatListTypingProbeView`) lists the rows whose typing timeline runs.
    /// `-msgr-ui-test-typing-filler <n>` appends n older conversations so Mara's row can scroll off screen;
    /// `-msgr-ui-test-typing-indicators off` stores the Typing indicators preference off;
    /// `-msgr-ui-test-typing-flags muted|blocked` marks Mara's conversation. Compiled out of Release.
    enum UITestChatListTyping {
        static let argument = "-msgr-ui-test-typing"
        static let indicatorsArgument = "-msgr-ui-test-typing-indicators"
        static let flagsArgument = "-msgr-ui-test-typing-flags"
        static let fillerArgument = "-msgr-ui-test-typing-filler"

        /// The fixture typers' acis and names (the artboard's group has no stored roster, so the names are the
        /// fixture's own).
        static let names: [String: String] = [
            mara: "Mara Okafor", ines: "Ines Duarte", jonas: "Jonas Reyes", ama: "Ama Mensah", priya: "Priya Lal",
        ]
        static let mara = "a0000000-0000-4000-8000-000000000001"
        static let ines = "a0000000-0000-4000-8000-000000000002"
        static let jonas = "a0000000-0000-4000-8000-000000000003"
        static let ama = "a0000000-0000-4000-8000-000000000004"
        static let priya = "a0000000-0000-4000-8000-000000000005"
        static let fillerTyper18 = "a0000000-0000-4000-8000-000000000018"
        static let fillerTyper19 = "a0000000-0000-4000-8000-000000000019"

        /// Which conversation each typer types in, per scenario, in start order.
        static func starts(scenario: String) -> [(conversationID: String, aci: String)] {
            let group = "tenants-union"
            switch scenario {
            case "mara": return [("mara-okafor", mara)]
            case "group-1": return [(group, ines)]
            case "group-2": return [(group, ines), (group, jonas)]
            case "group-3": return [(group, ines), (group, jonas), (group, ama)]
            case "three-rows": return [("mara-okafor", mara), ("jonas-reyes", jonas), ("priya-lal", priya)]
            // Mara (pinned, on screen) and the two OLDEST filler rows (off screen under `-msgr-ui-test-typing-filler
            // 20`); a 1:1 row's copy never reads a member name, so the fillers' acis need no name.
            case "three-offscreen":
                return [("mara-okafor", mara), ("filler-18", fillerTyper18), ("filler-19", fillerTyper19)]
            // The artboard's pending message request types, with Jonas Reyes as the control.
            case "request": return [(ChatListFixture.requestID, priya), ("jonas-reyes", jonas)]
            default: return []
            }
        }

        /// Whether this launch asked for a typing scenario.
        static func isRequested(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            value(argument, arguments: arguments) != nil
        }

        /// The value following `name` in `arguments`, or nil.
        static func value(_ name: String, arguments: [String]) -> String? {
            guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }

        /// The chat list's typing seam for a UI-test launch: the production `LiveChatListTyping` over a held-clock
        /// state, fed with the scenario (nil without `-msgr-ui-test-typing`).
        static func seam(
            environment: AppEnvironment,
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> LiveChatListTyping? {
            guard let scenario = value(argument, arguments: arguments) else { return nil }
            seedFlags(environment: environment, arguments: arguments)
            let state = held
            let starts = starts(scenario: scenario)
            Task {
                for start in starts {
                    await state.started(conversationID: start.conversationID, aci: start.aci)
                }
            }
            let preferences = environment.preferences
            return LiveChatListTyping(
                state: state,
                typingIndicators: { preferences.current().typingIndicators },
                memberName: { _, aci in names[aci] }
            )
        }

        /// The UI-test launch's typing state: entries never expire (the clock is held) and nothing sleeps for real.
        static let held = TypingState(now: { Date(timeIntervalSince1970: 0) }, sleep: { _ in })

        /// Stores the preference / Mara's flags the launch asks for, in the throwaway store.
        private static func seedFlags(environment: AppEnvironment, arguments: [String]) {
            if value(indicatorsArgument, arguments: arguments) == "off" {
                var preferences = environment.preferences.current()
                preferences.typingIndicators = false
                try? environment.preferences.save(preferences)
            }
            guard let database = try? environment.database.database() else { return }
            if let count = value(fillerArgument, arguments: arguments).flatMap(Int.init) {
                seedFiller(count: count, store: ConversationStore(database: database))
            }
            guard let flag = value(flagsArgument, arguments: arguments) else { return }
            switch flag {
            case "muted": try? MessageStore(database: database).setMuted(true, conversationID: "mara-okafor")
            case "blocked": try? ConversationStore(database: database).setBlocked(true, conversationID: "mara-okafor")
            default: break
            }
        }

        /// Appends `count` older direct conversations (`filler-0` …) below the artboard's seven, so the list is long
        /// enough to scroll Mara's pinned row off screen.
        private static func seedFiller(count: Int, store: ConversationStore) {
            for index in 0 ..< count {
                let id = "filler-\(index)"
                try? store.insertConversation(
                    NewConversation(
                        id: id,
                        kind: .direct,
                        title: "Filler \(index)",
                        unreadCount: 0,
                        isMessageRequest: false
                    )
                )
                try? store.insertMessage(
                    NewMessage(
                        id: "\(id)-1",
                        conversationID: id,
                        timestamp: 1_600_000_000_000 - Int64(index),
                        body: "Old"
                    )
                )
            }
        }
    }
#endif
