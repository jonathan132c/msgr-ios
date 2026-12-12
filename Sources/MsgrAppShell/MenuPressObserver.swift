#if canImport(UIKit)
    import MsgrDesign
    import SwiftUI
    import UIKit

    /// UIKit presents native menu actions in a window of the originating scene. Observe the original
    /// item under the finger without changing the menu's layout, hit testing or dismissal.
    struct MenuPressInstallation: UIViewRepresentable {
        func makeUIView(context _: Context) -> UIView {
            MenuWindowAnchor()
        }

        func updateUIView(_: UIView, context _: Context) {}
    }

    private final class MenuWindowAnchor: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: UIWindow.didBecomeVisibleNotification, object: nil)
            guard let scene = window?.windowScene else { return }
            scene.windows.forEach(MenuPressObserver.install)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowShown(_:)), name: UIWindow.didBecomeVisibleNotification, object: nil
            )
        }

        @objc private func windowShown(_ notification: Notification) {
            guard let shown = notification.object as? UIWindow,
                  shown.windowScene === window?.windowScene else { return }
            MenuPressObserver.install(on: shown)
        }
    }

    final class MenuPressObserver: UIGestureRecognizer {
        private weak var trackedTouch: UITouch?
        private weak var activePaint: MsgrNativePressPaint?
        private var tracksActionMovement = false

        private var presentationObserver: CFRunLoopObserver?
        private let sourceMenus = NSHashTable<UIContextMenuInteraction>.weakObjects()
        #if DEBUG
            private var delayedHandoffStart: CFTimeInterval?
            private var observedPresentationDelay: CFTimeInterval?
        #endif
        private weak var menuPan: UIPanGestureRecognizer?
        private let pendingPans = NSHashTable<UIPanGestureRecognizer>.weakObjects()
        private weak var presentingMenu: UIContextMenuInteraction?

        static func install(on window: UIWindow) {
            guard window.gestureRecognizers?.contains(where: { $0 is MenuPressObserver }) != true else { return }
            let observer = MenuPressObserver(target: nil, action: nil)
            observer.cancelsTouchesInView = false
            observer.delaysTouchesBegan = false
            observer.delaysTouchesEnded = false
            window.addGestureRecognizer(observer)
            NotificationCenter.default.addObserver(
                observer, selector: #selector(sourceUnavailable(_:)), name: UIWindow.didBecomeHiddenNotification,
                object: window
            )
            if let scene = window.windowScene {
                NotificationCenter.default.addObserver(
                    observer, selector: #selector(sourceUnavailable(_:)), name: UIScene.willDeactivateNotification,
                    object: scene
                )
            }
        }

        override func canPrevent(_: UIGestureRecognizer) -> Bool {
            false
        }

        override func canBePrevented(by _: UIGestureRecognizer) -> Bool {
            false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with _: UIEvent) {
            guard trackedTouch == nil, let touch = touches.first else { return }
            // UIKit can transfer the native pan back to this observer with a new touch on
            // the menu background. Keep following that selection until the finger lifts.
            let menuIsVisible = (presentingMenu?.menuAppearance ?? .unknown) != .unknown
            let continuesMenuPan = menuPan != nil || (menuIsVisible && pendingPans.anyObject != nil)
            #if DEBUG
                if !continuesMenuPan, presentationObserver == nil {
                    observedPresentationDelay = nil
                }
            #endif
            // UIKit can start the transferred touch before the menu has finished presenting.
            if presentationObserver == nil {
                stopFollowingMenu()
            }
            update(target: touch.view)
            tracksActionMovement = continuesMenuPan || activePaint != nil
            trackedTouch = touch
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            let menuIsVisible = (presentingMenu?.menuAppearance ?? .unknown) != .unknown
            guard tracksActionMovement || menuIsVisible, let touch = trackedTouch, touches.contains(touch),
                  let scene = touch.window?.windowScene else { return }
            let windows = scene.windows.reversed().sorted { $0.windowLevel > $1.windowLevel }
            update(target: windows.lazy.compactMap { $0.hitTest(touch.location(in: $0), with: event) }.first)
        }

        private func update(target: UIView?) {
            if let target, let (item, id) = Self.action(at: target) {
                press(item, id: id)
            } else {
                activePaint?.isPressed = false
                activePaint = nil
            }
        }

        private func press(_ item: UIView, id identifier: String) {
            let id = identifier.hasPrefix("message-react-") ? "message-reaction-palette" : identifier
            #if DEBUG
                if UITestPressProbe.isRequested {
                    UITestPressProbe.shared.recordMenuAction(
                        id, followsPan: menuPan != nil, presentationDelay: observedPresentationDelay
                    )
                }
            #endif
            let paint = MsgrNativePressPaint.attached(to: item, identifier: id)
            guard activePaint !== paint else { return }
            activePaint?.isPressed = false
            activePaint = paint
            paint.isPressed = true
        }

        override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent) {
            guard let touch = trackedTouch, touches.contains(touch) else { return }
            stopFollowingMenu()
            finish(touches)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent) {
            guard let touch = trackedTouch, touches.contains(touch) else { return }
            finish(touches)
            guard let window = touch.window else { return }
            // UIKit can cancel before the interaction reports a menu appearance. Resolve candidates
            // under this finger once, including overlapping views in a SwiftUI host.
            Self.collectMenus(at: touch.location(in: window), in: window, into: sourceMenus)
            guard sourceMenus.anyObject != nil, presentationObserver == nil else { return }
            #if DEBUG
                observedPresentationDelay = nil
                delayedHandoffStart = UITestPressProbe.isRequested
                    && ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-delay-menu-presentation")
                    ? CACurrentMediaTime() : nil
            #endif
            // Follow presentation and input as UIKit runs. This observer neither schedules frames
            // nor wakes an idle run loop while the menu is pending.
            let observer = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
            ) { [weak self] observer, _ in
                guard let self else {
                    CFRunLoopObserverInvalidate(observer)
                    return
                }
                MainActor.assumeIsolated { self.observePresentation() }
            }
            presentationObserver = observer
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }

        private func observePresentation() {
            guard let scene = (view as? UIWindow)?.windowScene, sourceMenus.anyObject != nil else {
                stopFollowingMenu()
                return
            }
            #if DEBUG
                if let delayedHandoffStart, CACurrentMediaTime() - delayedHandoffStart < 1.5 {
                    return
                }
            #endif
            guard let menu = sourceMenus.allObjects.first(where: { $0.menuAppearance != .unknown }) else {
                if presentingMenu != nil {
                    stopFollowingMenu()
                }
                return
            }
            presentingMenu = menu
            // UIKit installs its selection recognizers in the presented hierarchy. The action
            // views can arrive in a later layout pass than the source interaction's appearance.
            let hasActions = scene.windows.contains { window in
                Self.firstInHierarchy(window) { item in
                    item.accessibilityIdentifier.map(Self.isMenuAction) == true ? true : nil
                } == true
            }
            guard hasActions else { return }
            #if DEBUG
                observedPresentationDelay = delayedHandoffStart.map { CACurrentMediaTime() - $0 }
            #endif
            observeSelectionPans(in: scene)
        }

        private func observeSelectionPans(in scene: UIWindowScene) {
            // During the handoff UIKit begins a pan in the presented scene. Observe its positions and
            // terminal state without changing its delegate or participating in gesture arbitration.
            for window in scene.windows.reversed() {
                let pan: UIPanGestureRecognizer? = Self.firstInHierarchy(window) { item in
                    for case let pan as UIPanGestureRecognizer in item.gestureRecognizers ?? [] {
                        if pan.state == .began || pan.state == .changed {
                            return pan
                        }
                        // A stationary finger can begin sliding long after menu presentation.
                        if pan.state == .possible, !pendingPans.contains(pan) {
                            pendingPans.add(pan)
                            pan.addTarget(self, action: #selector(pendingPanBegan(_:)))
                        }
                    }
                    return nil
                }
                if let pan {
                    follow(pan)
                    return
                }
            }
            if pendingPans.anyObject != nil {
                finishObservingPresentation()
            }
        }

        private func finishObservingPresentation() {
            if let presentationObserver {
                CFRunLoopObserverInvalidate(presentationObserver)
                self.presentationObserver = nil
            }
            sourceMenus.removeAllObjects()
        }

        @objc private func pendingPanBegan(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .began || pan.state == .changed else { return }
            guard let presentingMenu, presentingMenu.menuAppearance != .unknown else {
                stopFollowingMenu()
                return
            }
            follow(pan)
        }

        private func follow(_ pan: UIPanGestureRecognizer) {
            clearPendingPans()
            finishObservingPresentation()
            menuPan = pan
            pan.addTarget(self, action: #selector(menuPanChanged(_:)))
            menuPanChanged(pan)
        }

        private func clearPendingPans() {
            for pan in pendingPans.allObjects {
                pan.removeTarget(self, action: #selector(pendingPanBegan(_:)))
            }
            pendingPans.removeAllObjects()
        }

        @objc private func menuPanChanged(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .began || pan.state == .changed,
                  let scene = (view as? UIWindow)?.windowScene
            else {
                stopFollowingMenu()
                return
            }
            for window in scene.windows.reversed() {
                if let (item, id) = Self.menuTarget(at: pan.location(in: window), in: window) {
                    press(item, id: id)
                    return
                }
            }
            update(target: nil)
        }

        @objc private func sourceUnavailable(_: Notification) {
            stopFollowingMenu()
        }

        private func stopFollowingMenu() {
            #if DEBUG
                if menuPan != nil, UITestPressProbe.isRequested {
                    UITestPressProbe.shared.finishMenuTracking()
                }
            #endif
            finishObservingPresentation()
            clearPendingPans()
            menuPan?.removeTarget(self, action: #selector(menuPanChanged(_:)))
            menuPan = nil
            presentingMenu = nil
            activePaint?.isPressed = false
            activePaint = nil
        }

        private func finish(_ touches: Set<UITouch>) {
            guard let touch = trackedTouch, touches.contains(touch) else { return }
            activePaint?.isPressed = false
            state = .failed
        }

        override func reset() {
            activePaint?.isPressed = false
            activePaint = nil
            trackedTouch = nil
            tracksActionMovement = false
            super.reset()
        }
    }

    /// Resolve identifiers and native paint bounds without changing UIKit hit testing.
    extension MenuPressObserver {
        static func action(at target: UIView) -> (UIView, String)? {
            let ancestors = sequence(first: target, next: \.superview)
            if let cell = ancestors.first(where: { $0 is UICollectionViewCell }) as? UICollectionViewCell {
                // Padding and label can be siblings. Use the identifier from this cell and the
                // bounds UIKit assigned to its complete action, wherever the finger landed.
                if let id = actionIdentifier(in: cell) {
                    return (cell.contentView, id)
                }
                // iOS 26 can omit identifiers on the nested horizontal reaction palette.
                let collections = ancestors.compactMap { $0 as? UICollectionView }
                if collections.first?.indexPath(for: cell) != nil {
                    for outer in collections.dropFirst() where outer.visibleCells.contains(where: isMessageActionRow) {
                        return (cell, "message-reaction-palette")
                    }
                }
            }
            for item in ancestors {
                if let id = item.accessibilityIdentifier, isMenuAction(id) {
                    return item.accessibilityTraits.contains(.notEnabled) ? nil : (item, id)
                }
            }
            return nil
        }

        private static func actionIdentifier(in item: UIView) -> String? {
            guard !item.isHidden, item.alpha > 0, !(item is UICollectionView),
                  !item.accessibilityTraits.contains(.notEnabled) else { return nil }
            if let id = item.accessibilityIdentifier, isMenuAction(id) {
                return id
            }
            for case let element as UIAccessibilityElement in item.accessibilityElements ?? [] {
                guard !element.accessibilityTraits.contains(.notEnabled) else { continue }
                if let id = element.accessibilityIdentifier, isMenuAction(id) {
                    return id
                }
            }
            return item.subviews.lazy.compactMap { actionIdentifier(in: $0) }.first
        }

        private static func isMessageActionRow(_ view: UIView) -> Bool {
            view.accessibilityIdentifier?.hasPrefix("message-menu-") == true
                || view.subviews.contains(where: isMessageActionRow)
        }

        private static func isMenuAction(_ id: String) -> Bool {
            id.hasPrefix("msgr-menu-") || id.hasPrefix("msgr-alert-")
                || id.hasPrefix("message-menu-") || id.hasPrefix("message-react-")
                || id.hasPrefix("linked-devices-history-") || id == "linked-devices-link-confirm"
                || id == "linked-devices-link-cancel" || id == "linked-devices-unlink-confirm"
                || id == "contact-profile-block-confirm" || id == "linked-devices-unlink-this-ipad-confirm"
                || id == "conversation-menu-block" || id == "story-viewer-go-to-chat"
        }

        private static func collectMenus(
            at point: CGPoint, in item: UIView, into menus: NSHashTable<UIContextMenuInteraction>
        ) {
            guard !item.isHidden, item.alpha > 0, item.bounds.contains(point) else { return }
            for case let menu as UIContextMenuInteraction in item.interactions {
                menus.add(menu)
            }
            for child in item.subviews {
                collectMenus(at: child.convert(point, from: item), in: child, into: menus)
            }
        }

        private static func firstInHierarchy<T>(_ view: UIView, matching match: (UIView) -> T?) -> T? {
            guard !view.isHidden, view.alpha > 0 else { return nil }
            if let result = match(view) {
                return result
            }
            for child in view.subviews.reversed() {
                if let result = firstInHierarchy(child, matching: match) {
                    return result
                }
            }
            return nil
        }

        static func menuTarget(at point: CGPoint, in item: UIView) -> (UIView, String)? {
            guard !item.isHidden, item.alpha > 0, item.bounds.contains(point), !(item is MsgrNativePressPaint) else {
                return nil
            }
            if let id = item.accessibilityIdentifier, isMenuAction(id) {
                return item.accessibilityTraits.contains(.notEnabled) ? nil : action(at: item)
            }
            for child in item.subviews.reversed() {
                if let target = menuTarget(at: child.convert(point, from: item), in: child) {
                    return target
                }
            }
            guard let cell = item as? UICollectionViewCell else { return nil }
            return action(at: cell)
        }
    }
#endif
