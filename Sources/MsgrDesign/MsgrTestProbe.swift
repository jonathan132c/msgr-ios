import SwiftUI

// The DEBUG test probe of the iPad split view (MSGR-32.12-IOS): hosted tests read what a screen rendered and run the
// action a button holds, without a private accessibility API.
//
// A view marks itself with `.msgrTestAction(id, perform:)` (the EXACT closure its Button holds),
// `.msgrTestValue(id, v)` (a rendered value: a title, a count, the ids of the rows drawn) and
// `.msgrTestFrame(id)` (its measured frame in window coordinates; `.msgrTestFrame(id, when:)`, MSGR-11.270-IOS,
// measures only the instances of a list a test reads, so the rest carry no `GeometryReader`). Each records only while
// `MsgrTestProbe.isRecording` is set, so the app and every other test never touch the registry, and a test's
// `reset()` starts from nothing. In Release the three modifiers return the view unchanged and the registry does not
// exist, so the nightly archive compiles and ships none of it.
//
// An entry belongs to the view instance that wrote it: a view that goes away drops only its own entry, so a screen
// that is rebuilt (a new conversation column appearing before the old one disappears) never erases its successor's.
// Nothing here reads or stores message content: the values are what a test chose to record (titles, counts, ids).
#if DEBUG
    @MainActor
    public enum MsgrTestProbe {
        /// Whether the modifiers record. Off by default; a hosted test turns it on for its own window.
        public static var isRecording = false
        /// The registered actions by id: the closure the control's Button holds.
        public private(set) static var actions: [String: @MainActor () -> Void] = [:]
        /// The registered rendered values by id.
        public private(set) static var values: [String: String] = [:]
        /// The measured frames by id (window / global coordinates).
        public private(set) static var frames: [String: CGRect] = [:]
        /// Called after any entry changes, so a test waits on the effect's own signal instead of a sleep.
        public static var onChange: (() -> Void)?
        /// The view instance that wrote each entry, per kind: a control can carry an action, a value and a frame under
        /// ONE id, and each is dropped only by the instance that wrote it.
        private static var actionOwners: [String: UUID] = [:]
        private static var valueOwners: [String: UUID] = [:]
        private static var frameOwners: [String: UUID] = [:]

        /// Runs the action registered under `id`; false when none is.
        @discardableResult
        public static func activate(_ id: String) -> Bool {
            guard let action = actions[id] else { return false }
            action()
            return true
        }

        /// Forgets everything recorded (not `isRecording`, not `onChange`).
        public static func reset() {
            actions = [:]
            values = [:]
            frames = [:]
            actionOwners = [:]
            valueOwners = [:]
            frameOwners = [:]
        }

        static func record(action id: String, owner: UUID, _ action: @escaping @MainActor () -> Void) {
            guard isRecording else { return }
            actionOwners[id] = owner
            actions[id] = action
            onChange?()
        }

        static func record(value: String, for id: String, owner: UUID) {
            guard isRecording, values[id] != value || valueOwners[id] != owner else { return }
            valueOwners[id] = owner
            values[id] = value
            onChange?()
        }

        static func record(frame: CGRect, for id: String, owner: UUID) {
            guard isRecording, frames[id] != frame || frameOwners[id] != owner else { return }
            frameOwners[id] = owner
            frames[id] = frame
            onChange?()
        }

        static func forget(action id: String, owner: UUID) {
            guard isRecording, actionOwners[id] == owner else { return }
            actionOwners[id] = nil
            actions[id] = nil
            onChange?()
        }

        static func forget(value id: String, owner: UUID) {
            guard isRecording, valueOwners[id] == owner else { return }
            valueOwners[id] = nil
            values[id] = nil
            onChange?()
        }

        static func forget(frame id: String, owner: UUID) {
            guard isRecording, frameOwners[id] == owner else { return }
            frameOwners[id] = nil
            frames[id] = nil
            onChange?()
        }
    }

    public extension View {
        /// Registers `perform` (the control's own action) under `id` while the probe records, and drops it when the
        /// view goes away.
        func msgrTestAction(_ id: String, perform: @escaping @MainActor () -> Void) -> some View {
            modifier(MsgrTestActionModifier(id: id, perform: perform))
        }

        /// Records `value` (what this view rendered) under `id` while the probe records.
        func msgrTestValue(_ id: String, _ value: String) -> some View {
            modifier(MsgrTestValueModifier(id: id, value: value))
        }

        /// Records this view's frame in global coordinates under `id` while the probe records, and drops it when the
        /// view goes away.
        func msgrTestFrame(_ id: String) -> some View {
            modifier(MsgrTestFrameModifier(id: id))
        }

        /// MSGR-11.270-IOS: `msgrTestFrame(_:)` for a view only some instances of a list need measured (the newest
        /// row). While `included` is false the view carries NO `GeometryReader`, so a long list does not run an
        /// `onChange(of: frame)` per row on every scroll frame; when it turns false the recorded frame is forgotten,
        /// and a changed `id` hands the entry to a new owner. Both autoclosures are evaluated here, in DEBUG; the
        /// Release overload evaluates neither, so no id string is built per row.
        func msgrTestFrame(_ id: @autoclosure () -> String, when included: @autoclosure () -> Bool) -> some View {
            modifier(MsgrConditionalTestFrameModifier(id: included() ? id() : nil))
        }
    }

    private struct MsgrConditionalTestFrameModifier: ViewModifier {
        let id: String?

        /// The probe sits on a clear background of the content, so it measures the content's own bounds, exactly as
        /// the unconditional modifier does. `.id(id)` gives a changed id a fresh owner (and a fresh `@State`).
        func body(content: Content) -> some View {
            content.background {
                if let id {
                    Color.clear.msgrTestFrame(id).id(id)
                }
            }
        }
    }

    private struct MsgrTestActionModifier: ViewModifier {
        let id: String
        let perform: @MainActor () -> Void
        @State private var owner = UUID()

        func body(content: Content) -> some View {
            content
                .onAppear { MsgrTestProbe.record(action: id, owner: owner, perform) }
                // The closure captures the screen's state as of this render; a later one replaces it.
                .task(id: MsgrTestProbe.isRecording) { MsgrTestProbe.record(action: id, owner: owner, perform) }
                .onDisappear { MsgrTestProbe.forget(action: id, owner: owner) }
        }
    }

    private struct MsgrTestValueModifier: ViewModifier {
        let id: String
        let value: String
        @State private var owner = UUID()

        func body(content: Content) -> some View {
            content
                .onAppear { MsgrTestProbe.record(value: value, for: id, owner: owner) }
                .onChange(of: value) { _, value in MsgrTestProbe.record(value: value, for: id, owner: owner) }
                .onDisappear { MsgrTestProbe.forget(value: id, owner: owner) }
        }
    }

    private struct MsgrTestFrameModifier: ViewModifier {
        let id: String
        @State private var owner = UUID()

        /// A background `GeometryReader` records on every appearance AND on every change: `onGeometryChange` alone did
        /// not report a view that was removed and inserted again at the same frame (the request banner).
        func body(content: Content) -> some View {
            content
                .background {
                    GeometryReader { proxy in
                        let frame = proxy.frame(in: .global)
                        Color.clear
                            .onAppear { MsgrTestProbe.record(frame: frame, for: id, owner: owner) }
                            .onChange(of: frame) { _, frame in
                                MsgrTestProbe.record(frame: frame, for: id, owner: owner)
                            }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .onDisappear { MsgrTestProbe.forget(frame: id, owner: owner) }
        }
    }
#else
    public extension View {
        /// Release: no probe — the view unchanged.
        func msgrTestAction(_: String, perform _: @escaping @MainActor () -> Void) -> Self {
            self
        }

        /// Release: no probe — the view unchanged.
        func msgrTestValue(_: String, _: String) -> Self {
            self
        }

        /// Release: no probe — the view unchanged.
        func msgrTestFrame(_: String) -> Self {
            self
        }

        /// Release: no probe — the view unchanged, and neither autoclosure is ever evaluated (MSGR-11.270-IOS).
        func msgrTestFrame(_: @autoclosure () -> String, when _: @autoclosure () -> Bool) -> Self {
            self
        }
    }
#endif
