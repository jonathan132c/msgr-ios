import SwiftUI

/// Both rectangles belong to the overlay's single local coordinate projection; no independently cached sizes.
struct ConversationSentinelProjection: Equatable {
    enum State: String {
        case missing, foreign, duplicate, present
    }

    let owner: ObjectIdentifier
    let viewport: CGRect
    let sentinel: CGRect?
    let state: State

    var sample: ConversationScrollState.Sample? {
        guard state == .present, let sentinel, viewport.width > 0, viewport.height > 0,
              sentinel.width > 0, sentinel.height > 0,
              Self.isFinite(viewport), Self.isFinite(sentinel) else { return nil }
        let distance = sentinel.maxY - viewport.maxY
        guard distance.isFinite else { return nil }
        return ConversationScrollState.Sample(viewportHeight: viewport.height, distanceToBottom: distance)
    }

    /// A missing lazy anchor leaves its owning viewport measurable; this never manufactures a sample.
    var missingViewportHeight: CGFloat? {
        guard state == .missing, sentinel == nil, viewport.width > 0, viewport.height > 0,
              Self.isFinite(viewport) else { return nil }
        return viewport.height
    }

    private static func isFinite(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.width, rect.height, rect.maxX, rect.maxY].allSatisfy(\.isFinite)
    }
}

@MainActor
final class ConversationSentinelDelivery {
    private weak var coordinator: ConversationScrollCoordinator?
    private var initialized = false
    private var last: ConversationScrollState.Sample?

    func deliver(_ projection: ConversationSentinelProjection, to coordinator: ConversationScrollCoordinator) {
        guard projection.owner == ObjectIdentifier(coordinator) else { return }
        // Height changes must arrive even when consecutive missing anchors both produce nil samples.
        coordinator.observeMissingViewport(projection)
        if accepts(projection.sample, for: coordinator) {
            coordinator.observe(projection.sample)
        }
    }

    func accepts(_ sample: ConversationScrollState.Sample?, for coordinator: ConversationScrollCoordinator) -> Bool {
        if self.coordinator !== coordinator {
            reset(); self.coordinator = coordinator
        }
        guard !initialized || last != sample else { return false }
        initialized = true
        last = sample
        return true
    }

    /// No sample is manufactured; only the next real action can deliver one.
    func reset() {
        coordinator = nil
        initialized = false
        last = nil
    }
}

private struct ConversationSentinelAnchor {
    let owner: ObjectIdentifier
    let bounds: Anchor<CGRect>
}

private struct ConversationSentinelAnchorKey: PreferenceKey {
    static var defaultValue: [ConversationSentinelAnchor] {
        []
    }

    static func reduce(value: inout [ConversationSentinelAnchor], nextValue: () -> [ConversationSentinelAnchor]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    @ViewBuilder
    func conversationSentinelObservation(_ coordinator: ConversationScrollCoordinator) -> some View {
        #if os(iOS)
            if #available(iOS 26, *) {
                anchorPreference(key: ConversationSentinelAnchorKey.self, value: .bounds) {
                    [ConversationSentinelAnchor(owner: ObjectIdentifier(coordinator), bounds: $0)]
                }
            } else {
                conversationLegacySentinel(coordinator)
            }
        #else
            conversationLegacySentinel(coordinator)
        #endif
    }

    private func conversationLegacySentinel(_ coordinator: ConversationScrollCoordinator) -> some View {
        onGeometryChange(for: ConversationScrollState.Sample?.self) { sentinel in
            ConversationScrollState.Sample(sentinel: sentinel)
        } action: { sample in coordinator.observe(sample) }
    }

    @ViewBuilder
    func conversationSentinelViewport(_ coordinator: ConversationScrollCoordinator) -> some View {
        #if os(iOS)
            if #available(iOS 26, *) {
                modifier(ConversationSentinelViewport(coordinator: coordinator))
            } else {
                self
            }
        #else
            self
        #endif
    }
}

#if os(iOS)
    @available(iOS 26, *)
    @MainActor
    private struct ConversationSentinelViewport: ViewModifier {
        let coordinator: ConversationScrollCoordinator
        @State private var delivery = ConversationSentinelDelivery()

        func body(content: Content) -> some View {
            content.overlayPreferenceValue(ConversationSentinelAnchorKey.self) { anchors in
                GeometryReader { _ in
                    Color.clear
                        .onGeometryChange(for: ConversationSentinelProjection.self) { viewport in
                            let owner = ObjectIdentifier(coordinator)
                            let rect = CGRect(origin: .zero, size: viewport.size)
                            let state: ConversationSentinelProjection.State = anchors.count > 1 ? .duplicate
                                : anchors.isEmpty ? .missing : anchors[0].owner == owner ? .present : .foreign
                            let sentinel = state == .present ? viewport[anchors[0].bounds] : nil
                            return ConversationSentinelProjection(
                                owner: owner, viewport: rect, sentinel: sentinel, state: state
                            )
                        } action: { projection in
                            coordinator.trace("projection state=\(projection.state.rawValue) viewport=\(projection.viewport) sentinel=\(String(describing: projection.sentinel))")
                            delivery.deliver(projection, to: coordinator)
                        }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .onDisappear { delivery.reset() }
        }
    }
#endif
