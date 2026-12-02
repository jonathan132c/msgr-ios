#if DEBUG
    import Foundation
    import MsgrConversationFeature
    import MsgrDesign
    import MsgrStorage
    import SwiftUI
    #if canImport(UIKit)
        import UIKit
    #endif

    @MainActor @Observable
    final class UITestPressProbe {
        static let shared = UITestPressProbe()
        nonisolated static let primaryArgument = "-msgr-ui-test-press-primary"

        nonisolated static let tracesInteractionPath = ProcessInfo.processInfo.arguments.contains(primaryArgument)
            && ProcessInfo.processInfo.arguments.contains(MsgrPressDebug.argument)

        private(set) var encodedTraces: [String: String] = [:]
        @ObservationIgnored private var traces: [String: Trace] = [:]
        @ObservationIgnored private var trackedMenuActions: Set<String> = []
        @ObservationIgnored private var frames: [String: CGRect] = [:]
        private(set) var activations = 0
        private(set) var boundaryActivations = 0
        private(set) var inviteShareURL: URL?
        private(set) var captures: [String: String] = [:]
        private var fillBounds: [String: CGRect] = [:]
        private var pendingCaptures: Set<String> = []

        struct Sample: Codable, Equatable {
            let paint: MsgrPressDebug.Sample
            let frames: [String: CGRect]
        }

        struct Interaction: Codable, Equatable, Sendable {
            let bounds: CGRect
            let edgeMembership: [Bool]
        }

        struct Trace: Encodable {
            var states: [Bool] = []
            var samples: [Sample] = []
            var gesture = 0
            var hitGesture = 0
            var menuPresentationDelay: TimeInterval?
            var restingHit: Interaction?
            var heldHit: Interaction?

            var isRestored: Bool {
                guard states.last == false, let paint = samples.last?.paint else { return false }
                return !paint.pressed && paint.painted == paint.nominal
            }
        }

        static var isRequested: Bool {
            UITestLaunchMode.isActive() && ProcessInfo.processInfo.arguments.contains(MsgrPressDebug.argument)
        }

        static var showsPrimaryFixture: Bool {
            isRequested && ProcessInfo.processInfo.arguments.contains(primaryArgument)
        }

        static func install(arguments: [String], reduceMotion: Bool) {
            MsgrPressDebug.forceReduceMotion = reduceMotion
            guard UITestLaunchMode.isActive(arguments: arguments), arguments.contains(MsgrPressDebug.argument) else {
                return
            }
            MsgrPressDebug.record = shared.record
            MsgrPressDebug.recordBounds = shared.recordBounds
            MsgrPressDebug.recordPressState = shared.recordPressState
            #if canImport(UIKit)
                if UITestLaunchMode.chatsFixture(arguments: arguments) == .group {
                    UITestGroupInviteShare.intercept = { shared.inviteShareURL = $0 }
                }
            #endif
        }

        nonisolated static func seedScreenshotPreference(
            _ database: MsgrDatabase, fixture: UITestLaunchMode.ChatsFixture?, arguments: [String]
        ) throws(MsgrStorageError) {
            guard arguments.contains(MsgrPressDebug.argument), fixture == .conversation else { return }
            let store = PreferencesStore(database: database)
            var preferences = try store.read()
            preferences.blockScreenshots = false
            try store.write(preferences)
        }

        func record(_ paints: [MsgrPressDebug.Sample]) {
            var changed: Set<String> = []
            for paint in paints where recordPaint(paint) {
                changed.insert(paint.identifier)
            }
            for identifier in changed {
                publish(identifier)
            }
        }

        private func recordPaint(_ paint: MsgrPressDebug.Sample) -> Bool {
            var trace = traces[paint.identifier] ?? Trace()
            let sample = Sample(paint: paint, frames: frames)
            guard trace.samples.last != sample else { return false }
            if paint.pressed, trace.samples.last?.paint.pressed == false {
                if trace.samples.contains(where: \.paint.pressed) {
                    trace.samples = Array(trace.samples.suffix(1))
                }
            }
            if trace.samples.count == 96 {
                trace.samples.remove(at: 48)
            }
            trace.samples.append(sample)
            traces[paint.identifier] = trace
            if paint.pressed, paint.painted == paint.nominal.insetBy(dx: -1, dy: -1) {
                capture(paint.identifier, phase: "held")
            } else if !paint.pressed, paint.painted == paint.nominal {
                if trace.samples.contains(where: \.paint.pressed) {
                    capture(paint.identifier, phase: "restored")
                } else {
                    capture(paint.identifier, phase: "rest")
                }
            }
            return true
        }

        func recordBounds(_ identifier: String, _ frame: CGRect) {
            fillBounds[identifier] = frame
            capture(identifier, phase: "rest")
        }

        func recordPressState(_ identifier: String, _ pressed: Bool) {
            var trace = traces[identifier] ?? Trace()
            guard trace.states.last != pressed else { return }
            if pressed {
                trace.gesture += 1
                trace.states = [false, true]
                if trace.samples.last?.paint.pressed == false {
                    trace.samples = Array(trace.samples.suffix(1))
                }
            } else {
                trace.states.append(false)
            }
            traces[identifier] = trace
            if MsgrPressDebug.forceReduceMotion {
                if pressed {
                    capture(identifier, phase: "first-held")
                } else if trace.gesture > 0 {
                    capture(identifier, phase: "first-restored")
                }
            }
            publish(identifier)
        }

        private func publish(_ identifier: String) {
            guard !trackedMenuActions.contains(identifier), let trace = traces[identifier], trace.isRestored,
                  trace.gesture == 0 || trace.samples.contains(where: \.paint.pressed) else { return }
            publish(trace, for: identifier)
        }

        func recordMenuAction(_ identifier: String, followsPan: Bool, presentationDelay: TimeInterval?) {
            traces[identifier, default: Trace()].menuPresentationDelay = presentationDelay
            if followsPan {
                trackedMenuActions.insert(identifier)
            }
        }

        /// A selected item can disappear before its return spring draws. Publish the retained samples
        /// when tracking ends so the accessibility overlay stays stable during selection.
        func finishMenuTracking() {
            for id in trackedMenuActions {
                if let trace = traces[id] {
                    publish(trace, for: id)
                }
            }
            trackedMenuActions.removeAll()
        }

        private func publish(_ trace: Trace, for identifier: String) {
            guard let data = try? JSONEncoder().encode(trace),
                  let json = String(bytes: data, encoding: .utf8)
            else { return }
            encodedTraces[identifier] = json
        }

        private func capture(_ identifier: String, phase: String) {
            #if canImport(UIKit)
                guard ["press-primary", "conversation-timer-button", "linked-device-unlink-2"].contains(identifier),
                      let frame = fillBounds[identifier], !frame.isEmpty
                else { return }
                let id = "\(identifier)-\(phase)"
                guard captures[id] == nil, pendingCaptures.insert(id).inserted else { return }
                // Take the reference images independently of the first refresh samples.
                let isReference = phase == "held" || phase == "restored"
                let refreshes = isReference && MsgrPressDebug.forceReduceMotion ? 3 : 1
                PressFrameCapture
                    .schedule(frame: frame.insetBy(dx: -2, dy: -2), refreshes: refreshes) { [weak self] png in
                        self?.pendingCaptures.remove(id)
                        self?.captures[id] = png?.base64EncodedString()
                    }
            #endif
        }

        func recordFrame(_ frame: CGRect, for identifier: String) {
            frames[identifier] = frame
            recordPrimaryGeometry()
        }

        private func recordPrimaryGeometry() {
            if let paint = traces["press-primary"]?.samples.last?.paint {
                record([paint])
            }
        }

        func activate() {
            activations += 1
        }

        func activateBoundary() {
            boundaryActivations += 1
        }

        func recordInteractionPath(_ path: Path, pressed: Bool) {
            guard !path.isEmpty else { return }
            var trace = traces["press-primary"] ?? Trace()
            if pressed {
                trace.hitGesture += 1
                trace.heldHit = Self.measure(path)
            } else {
                trace.restingHit = Self.measure(path)
            }
            traces["press-primary"] = trace
            publish("press-primary")
        }

        private static func measure(_ path: Path) -> Interaction {
            let rect = path.boundingRect
            let samples = [
                CGPoint(x: rect.minX + 0.5, y: rect.midY),
                CGPoint(x: rect.maxX - 0.5, y: rect.midY),
                CGPoint(x: rect.midX, y: rect.minY + 0.5),
                CGPoint(x: rect.midX, y: rect.maxY - 0.5),
                CGPoint(x: rect.minX - 0.5, y: rect.midY),
                CGPoint(x: rect.maxX + 0.5, y: rect.midY),
                CGPoint(x: rect.midX, y: rect.minY - 0.5),
                CGPoint(x: rect.midX, y: rect.maxY + 0.5),
                CGPoint(x: rect.minX + 0.5, y: rect.minY + 0.5),
                CGPoint(x: rect.maxX - 0.5, y: rect.minY + 0.5),
                CGPoint(x: rect.minX + 0.5, y: rect.maxY - 0.5),
                CGPoint(x: rect.maxX - 0.5, y: rect.maxY - 0.5),
            ].map { path.contains($0) }
            return Interaction(bounds: path.boundingRect, edgeMembership: samples)
        }
    }

    struct UITestPressTraceView: View {
        let probe = UITestPressProbe.shared

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(probe.encodedTraces.keys.sorted(), id: \.self) { identifier in
                    Text("Press trace")
                        .accessibilityIdentifier("press-trace-\(identifier)")
                        .accessibilityValue(probe.encodedTraces[identifier] ?? "")
                }
                ForEach(probe.captures.keys.sorted(), id: \.self) { identifier in
                    Text("Press render")
                        .accessibilityIdentifier("press-render-\(identifier)")
                        .accessibilityValue(probe.captures[identifier] ?? "")
                }
                Text("Activation count")
                    .accessibilityIdentifier("press-activations")
                    .accessibilityValue(String(probe.activations))
                Text("Boundary activation count")
                    .accessibilityIdentifier("press-boundary-activations")
                    .accessibilityValue(String(probe.boundaryActivations))
                Text("Invite share request")
                    .accessibilityIdentifier("press-invite-share-request")
                    .accessibilityValue(probe.inviteShareURL?.absoluteString ?? "None")
            }
            .font(MsgrFont.scaled(MsgrFont.bodyRegular, size: 1))
            .foregroundStyle(MsgrColor.transparent)
            .allowsHitTesting(false)
        }
    }

    #if canImport(UIKit)
        @MainActor
        private final class PressFrameCapture: NSObject {
            let frame: CGRect
            let completion: (Data?) -> Void
            private var refreshes: Int

            private init(frame: CGRect, refreshes: Int, completion: @escaping (Data?) -> Void) {
                self.frame = frame
                self.refreshes = refreshes
                self.completion = completion
            }

            static func schedule(frame: CGRect, refreshes: Int, completion: @escaping (Data?) -> Void) {
                let target = PressFrameCapture(frame: frame, refreshes: refreshes, completion: completion)
                let link = CADisplayLink(target: target, selector: #selector(refresh(_:)))
                link.add(to: .main, forMode: .common)
            }

            @objc private func refresh(_ link: CADisplayLink) {
                refreshes -= 1
                guard refreshes == 0 else { return }
                // Capture on the scheduled refresh regardless of the paint it shows.
                link.invalidate()
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                guard let window = scenes.compactMap(\.keyWindow).first else {
                    completion(nil)
                    return
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let renderer = UIGraphicsImageRenderer(bounds: frame, format: format)
                var didDraw = false
                let png = renderer.pngData { _ in
                    didDraw = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                completion(didDraw ? png : nil)
            }
        }
    #endif

    struct UITestPrimaryPressFixture: View {
        var body: some View {
            VStack(spacing: 0) {
                boundary("Above", id: "press-above")
                    .msgrRecordPressFrame("press-above")
                HStack(spacing: 0) {
                    boundary("Left", id: "press-left").frame(width: MsgrMetric.minHitTarget)
                    PrimaryButton(title: "Continue", identifier: "press-primary", isEnabled: true) {
                        UITestPressProbe.shared.activate()
                    }
                    .frame(width: 240)
                    .msgrRecordPressFrame("button")
                    boundary("Right", id: "press-right").frame(width: MsgrMetric.minHitTarget)
                }
                boundary("Below", id: "press-below")
                    .msgrRecordPressFrame("press-below")
            }
            .frame(width: 240 + 2 * MsgrMetric.minHitTarget)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MsgrColor.background.ignoresSafeArea())
        }

        private func boundary(_ title: String, id: String) -> some View {
            Button(action: UITestPressProbe.shared.activateBoundary) {
                Text(title)
                    .foregroundStyle(MsgrColor.text)
                    .frame(maxWidth: .infinity, minHeight: MsgrMetric.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityIdentifier(id)
        }
    }

    extension View {
        @ViewBuilder
        func msgrRecordPressFrame(_ identifier: String) -> some View {
            if UITestPressProbe.showsPrimaryFixture {
                onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .global)
                } action: { frame in
                    UITestPressProbe.shared.recordFrame(frame, for: identifier)
                }
            } else {
                self
            }
        }
    }
#endif
