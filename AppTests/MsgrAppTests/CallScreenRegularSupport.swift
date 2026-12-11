@testable import MsgrCallFeature
import MsgrDesign
import SwiftUI
import UIKit
import XCTest

// The fakes and hosts CallScreenRegularTests (MSGR-32.9-IOS) drives the call screen with.

/// Hosts the call screen in an iPad-sized window (the artboard's 1180 x 820) with a size class forced on it.
@MainActor
enum CallScreenHosting {
    static func makeModel(session: CountingCallSession, renderers: CallScreenFakeRenderers) -> CallModel {
        CallModel(
            callId: "regular-call",
            peerName: "Mara Okafor",
            tintIndex: 3,
            direction: .outgoing,
            isVideo: true,
            videoSurface: renderers.surface,
            controls: session
        )
    }

    /// With `throughContainer` the size class is a container's override trait collection (a child of a split view
    /// gets its traits that way); otherwise a window-level trait override.
    static func host(_ model: CallModel, sizeClass: UIUserInterfaceSizeClass, throughContainer: Bool) -> UIWindow {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            preconditionFailure("the host app has no window scene")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1180, height: 820)
        window.traitOverrides.horizontalSizeClass = sizeClass
        let screen = UIHostingController(
            rootView: CallScreenView(model: model) {}.environment(\.msgrBlockScreenshots, false)
        )
        if throughContainer {
            let container = SizeClassContainer(child: screen)
            container.loadViewIfNeeded()
            container.setSizeClass(sizeClass)
            window.rootViewController = container
        } else {
            window.rootViewController = screen
        }
        window.makeKeyAndVisible()
        return window
    }

    /// Changes the size class the way a resize does and runs the layout pass that hands it to the screen.
    static func flip(_ window: UIWindow, to sizeClass: UIUserInterfaceSizeClass) {
        if let container = window.rootViewController as? SizeClassContainer {
            container.setSizeClass(sizeClass)
        } else {
            window.traitOverrides.horizontalSizeClass = sizeClass
        }
        window.setNeedsLayout()
        window.layoutIfNeeded()
    }
}

@MainActor
extension XCTestCase {
    /// Waits, bounded, until `condition` holds over what the probe has reported so far (re-checked on each report).
    func waitUntil(
        _ description: String,
        _ log: CallScreenProbeLog,
        timeout: TimeInterval = 10,
        _ condition: @escaping () -> Bool
    ) async {
        guard !condition() else { return }
        let met = expectation(description: description)
        log.onChange = {
            if condition() {
                log.onChange = nil
                met.fulfill()
            }
        }
        await fulfillment(of: [met], timeout: timeout)
    }
}

/// A window root that gives its one child a horizontal size class, as a split view's resize does.
final class SizeClassContainer: UIViewController {
    private let child: UIViewController

    init(child: UIViewController) {
        self.child = child
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        preconditionFailure("never decoded")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(child.view)
        child.didMove(toParent: self)
    }

    func setSizeClass(_ sizeClass: UIUserInterfaceSizeClass) {
        setOverrideTraitCollection(UITraitCollection(horizontalSizeClass: sizeClass), forChild: child)
    }
}

/// Collects `CallScreenProbe`'s reports for one test.
@MainActor
final class CallScreenProbeLog {
    struct Element {
        let label: String
        let selected: Bool
        let frame: CGRect
    }

    var layouts: [(layout: CallScreenProbe.Layout, model: ObjectIdentifier)] = []
    var elements: [String: Element] = [:]
    /// Every element that left the screen, in order.
    var gone: [String] = []
    var onChange: (() -> Void)?

    init() {
        CallScreenProbe.onLayout = { [weak self] layout, model in
            self?.layouts.append((layout, model))
            self?.onChange?()
        }
        CallScreenProbe.onElement = { [weak self] id, label, selected, frame in
            self?.elements[id] = Element(label: label, selected: selected, frame: frame)
            self?.onChange?()
        }
        // Only the tile's own either/or markers are dropped on removal: an id both layouts draw would race the
        // incoming layout's report.
        CallScreenProbe.onElementGone = { [weak self] id in
            self?.gone.append(id)
            if id == "call-self-video" || id == "call-self-initials" {
                self?.elements[id] = nil
                self?.onChange?()
            }
        }
    }

    func has(_ ids: [String]) -> Bool {
        ids.allSatisfy { elements[$0] != nil }
    }

    func element(_ id: String) throws -> Element {
        try XCTUnwrap(elements[id], "the probe never reported \(id)")
    }

    func resetElements() {
        elements = [:]
    }
}

/// A fake call session that records every call the screen could make on it (a size-class flip must make none).
final class CountingCallSession: CallSessionControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String] = []

    var recorded: [String] {
        lock.withLock { calls }
    }

    private func record(_ call: String) {
        lock.withLock { calls.append(call) }
    }

    func setMuted(_ muted: Bool) async {
        record("setMuted(\(muted))")
    }

    func end() async {
        record("end")
    }

    func accept() async {
        record("accept")
    }

    func setCameraEnabled(_ enabled: Bool) async {
        record("setCameraEnabled(\(enabled))")
    }

    func flipCamera() async {
        record("flipCamera")
    }
}

/// Stands in for the WebRTC renderers: a flat fill per feed, counting each request.
final class CallScreenFakeRenderers: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [CallVideoFeed] = []

    func count(of feed: CallVideoFeed) -> Int {
        lock.withLock { requests.filter { $0 == feed }.count }
    }

    var surface: CallVideoSurface {
        CallVideoSurface { [self] feed in
            lock.withLock { requests.append(feed) }
            return AnyView(feed == .remote ? MsgrColor.surface : MsgrColor.accent)
        }
    }
}
