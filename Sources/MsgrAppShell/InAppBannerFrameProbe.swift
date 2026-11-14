#if DEBUG && canImport(UIKit)
    import SwiftUI
    import UIKit

    /// Records presentation-layer entry frames and the first onscreen banner observation. Measurements are paired
    /// with XCUITest screenshots; neither a model timestamp nor accessibility presence closes the timing proof.
    struct InAppBannerFrameProbe: UIViewRepresentable {
        let messageID: String
        let held: Bool

        func makeUIView(context _: Context) -> FrameView {
            FrameView()
        }

        func updateUIView(_ view: FrameView, context _: Context) {
            view.observe(messageID, held: held)
        }

        final class FrameView: UIView {
            private var link: CADisplayLink?
            private var messageID: String?
            private var recorded = false
            private var held = false

            func observe(_ messageID: String, held: Bool) {
                guard self.messageID != messageID || self.held != held else { return }
                self.messageID = messageID
                self.held = held
                recorded = false
                start()
            }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                if window == nil {
                    link?.invalidate()
                    link = nil
                } else {
                    start()
                }
            }

            private func start() {
                guard window != nil, link == nil, !recorded else { return }
                // Named `displayLinkFired`, never `frame`: that selector is UIView's own `frame` getter.
                let link = CADisplayLink(target: self, selector: #selector(displayLinkFired))
                self.link = link
                link.add(to: .main, forMode: .common)
            }

            @objc private func displayLinkFired() {
                guard let window, !bounds.isEmpty else { return }
                let presentation = layer.presentation() ?? layer
                let windowLayer = window.layer.presentation() ?? window.layer
                let rect = windowLayer.convert(presentation.bounds, from: presentation)
                var opacity: Double = 1
                var parent: CALayer? = presentation
                while let visible = parent {
                    opacity *= Double(visible.opacity)
                    parent = visible.superlayer
                }
                let fixture = UITestInAppBanner.shared
                fixture.recordEntryFrame(y: rect.minY, opacity: opacity)
                if !recorded, opacity > 0.01, window.bounds.contains(rect), rect.maxY > window.safeAreaInsets.top {
                    recordVisibleFrame(in: window)
                }
                if recorded, !fixture.isRecordingEntry {
                    link?.invalidate()
                    link = nil
                }
            }

            private func recordVisibleFrame(in window: UIWindow) {
                recorded = true
                UITestInAppBanner.shared.recordLayout()
                if held, ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-banner-advance-while-held") {
                    let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
                    let bytes = renderer.pngData { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
                    }
                    UITestInAppBanner.shared.recordHeldFrame(bytes)
                }
            }
        }
    }
#endif
