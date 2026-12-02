#if canImport(UIKit)
    import SwiftUI
    import UIKit

    /// A UIKit item retains its own shared outline during press and release. Drawing it into a layer
    /// lets UIKit relayout a native menu during a SwiftUI update without nesting another hosting view.
    public final class MsgrNativePressPaint: UIView {
        private static let raisedColor = MsgrColor.dynamicUIColor(MsgrColor.raised)

        override public static var layerClass: AnyClass {
            CAShapeLayer.self
        }

        private var traceID: String?
        private var progress: CGFloat = 0
        private var velocity: CGFloat = 0
        private var started: CFTimeInterval = 0
        private var lastFrame: CFTimeInterval = 0
        private weak var refresh: CADisplayLink?

        public var isPressed = false {
            didSet {
                guard oldValue != isPressed else { return }
                recordState()
                started = CACurrentMediaTime()
                lastFrame = started
                if reducesMotion || window == nil {
                    settle()
                    return
                }
                if isPressed {
                    // A tap can end before the first display callback. Commit the spring's first
                    // sample now so release inherits visible paint and its outward velocity.
                    let frameRate = window?.windowScene?.screen.maximumFramesPerSecond ?? 60
                    step(toward: 1, elapsed: 1 / Double(max(1, frameRate)))
                }
                guard refresh == nil else { return }
                let link = CADisplayLink(target: self, selector: #selector(advance(_:)))
                refresh = link
                link.add(to: .main, forMode: .common)
            }
        }

        public static func attached(to target: UIView, identifier: String?) -> MsgrNativePressPaint {
            if let existing = target.subviews.first(where: { $0 is MsgrNativePressPaint }) as? MsgrNativePressPaint {
                existing.traceID = identifier
                return existing
            }
            let paint = MsgrNativePressPaint(frame: target.bounds)
            paint.traceID = identifier
            paint.isUserInteractionEnabled = false
            paint.accessibilityElementsHidden = true
            paint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            paint.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (paint: MsgrNativePressPaint, _) in
                paint.setNeedsLayout()
            }
            target.insertSubview(paint, at: 0)
            paint.recordState()
            paint.drawOutline()
            return paint
        }

        override public func layoutSubviews() {
            super.layoutSubviews()
            drawOutline()
        }

        private var reducesMotion: Bool {
            #if DEBUG
                UIAccessibility.isReduceMotionEnabled || MsgrPressDebug.forceReduceMotion
            #else
                UIAccessibility.isReduceMotionEnabled
            #endif
        }

        @objc private func advance(_ link: CADisplayLink) {
            let time = link.targetTimestamp
            guard window != nil, !reducesMotion, time - started < MsgrPressMotion.spring.settlingDuration else {
                settle()
                return
            }
            step(toward: isPressed ? 1 : 0, elapsed: max(0, time - lastFrame))
            lastFrame = time
        }

        private func step(toward target: CGFloat, elapsed: TimeInterval) {
            MsgrPressMotion.spring.update(value: &progress, velocity: &velocity, target: target, deltaTime: elapsed)
            drawOutline()
        }

        private func settle() {
            refresh?.invalidate()
            refresh = nil
            progress = isPressed ? 1 : 0
            velocity = 0
            drawOutline()
        }

        private func drawOutline() {
            guard let shapeLayer = layer as? CAShapeLayer else { return }
            let alpha = min(1, max(0, progress))
            let outline = MsgrPressOutline(
                outline: MsgrPressMotion.raisedOutline, outset: MsgrPressMotion.outset * progress,
                traceID: traceID, pressed: isPressed, opacity: alpha
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shapeLayer.path = outline.path(in: bounds).cgPath
            shapeLayer.fillColor = Self.raisedColor.resolvedColor(with: traitCollection).cgColor
            shapeLayer.opacity = Float(alpha)
            CATransaction.commit()
        }

        private func recordState() {
            #if DEBUG
                if let traceID, MsgrPressDebug.isTracing {
                    MsgrPressDebug.recordPressState?(traceID, isPressed)
                }
            #endif
        }
    }
#endif
