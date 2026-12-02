#if canImport(UIKit)
    import MsgrDesign
    import SwiftUI
    import UIKit

    /// Observes touches delivered to the existing tab item. UIKit still handles selection, including cancellation.
    final class TabBarPressObserver: UIGestureRecognizer {
        private weak var trackedTouch: UITouch?
        private weak var paintedItem: UIView?
        private weak var activePaint: MsgrNativePressPaint?

        static func install(on bar: UITabBar) {
            guard bar.gestureRecognizers?.contains(where: { $0 is TabBarPressObserver }) != true else { return }
            let observer = TabBarPressObserver(target: nil, action: nil)
            observer.cancelsTouchesInView = false
            observer.delaysTouchesBegan = false
            observer.delaysTouchesEnded = false
            bar.addGestureRecognizer(observer)
        }

        override func canPrevent(_: UIGestureRecognizer) -> Bool {
            false
        }

        override func canBePrevented(by _: UIGestureRecognizer) -> Bool {
            false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with _: UIEvent) {
            guard trackedTouch == nil, let touch = touches.first, let bar = view as? UITabBar else { return }
            guard let (item, identifier) = Self.itemView(containing: touch.view, in: bar) else {
                state = .failed
                return
            }
            trackedTouch = touch
            beginPress(on: item, identifier: identifier)
        }

        func beginPress(on item: UIView, identifier: String?) {
            paintedItem = item
            activePaint = MsgrNativePressPaint.attached(to: item, identifier: identifier)
            activePaint?.isPressed = true
        }

        override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent) {
            guard let touch = trackedTouch, touches.contains(touch), let item = paintedItem else { return }
            activePaint?.isPressed = item.point(inside: touch.location(in: item), with: nil)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent) {
            finish(touches)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent) {
            finish(touches)
        }

        override func reset() {
            trackedTouch = nil
            activePaint?.isPressed = false
        }

        private func finish(_ touches: Set<UITouch>) {
            guard let touch = trackedTouch, touches.contains(touch) else { return }
            endPress()
            state = .failed
        }

        func endPress() {
            activePaint?.isPressed = false
        }

        private static func itemView(containing target: UIView?, in bar: UITabBar) -> (UIView, String?)? {
            let items = bar.items ?? []
            let identifiers = Set(items.compactMap(\.accessibilityIdentifier))
            let useMetadata: Bool
            #if DEBUG
                useMetadata = !ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-tab-hit-geometry")
            #else
                useMetadata = true
            #endif
            var candidate = target
            var control: UIControl?
            var geometryMatch: (UIView, String?)?
            while let item = candidate, item !== bar {
                if useMetadata {
                    if let id = item.accessibilityIdentifier, identifiers.contains(id) {
                        return (item, id)
                    }
                    // UIKit can forward identifiers to Accessibility without storing them on the hit view.
                    let controlLabel = (item as? UIControl)?.accessibilityLabel
                    if let label = controlLabel, let match = items.first(where: { $0.title == label }) {
                        return (item, match.accessibilityIdentifier)
                    }
                }
                if let itemControl = item as? UIControl {
                    control = itemControl
                }
                if let index = itemIndex(of: item, in: bar, count: items.count) {
                    geometryMatch = (item, items[index].accessibilityIdentifier)
                }
                candidate = item.superview
            }
            return geometryMatch ?? control.map { ($0, nil) }
        }

        /// Resolve the hit view against the currently laid-out row without assuming equal-width slots.
        private static func itemIndex(of item: UIView, in bar: UITabBar, count: Int) -> Int? {
            guard count > 0, let parent = item.superview else { return nil }
            let peers = parent.subviews.filter { peer in
                !peer.isHidden && peer.alpha > 0 && !peer.bounds.isEmpty
            }
            // The floating bar can place decoration alongside the item views.
            let kind = type(of: item)
            let sameKind = peers.filter { type(of: $0) == kind }
            let controls = peers.filter { $0 is UIControl }
            let interactive = peers.filter(\.isUserInteractionEnabled)
            let rows = [controls, sameKind, interactive]
            guard let row = rows.first(where: { $0.count == count && $0.contains(item) }) else { return nil }
            let rtl = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let sorted = row.sorted { rtl ? $0.frame.midX > $1.frame.midX : $0.frame.midX < $1.frame.midX }
            // Neighboring item bounds can overlap. The touch's own view has already resolved that overlap.
            guard zip(sorted, sorted.dropFirst()).allSatisfy({ pair in
                let first = pair.0.frame
                let second = pair.1.frame
                return first.midX != second.midX && first.minY < second.maxY && second.minY < first.maxY
            }) else { return nil }
            return sorted.firstIndex(of: item)
        }
    }

#endif
