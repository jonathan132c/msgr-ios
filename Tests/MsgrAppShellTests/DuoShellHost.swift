import AppKit
@testable import MsgrAppShell
import SwiftUI
import XCTest

/// Collects `AdaptiveShellProbe`'s reports for one `DuoShellLayoutTests` case (MSGR-32.11-IOS) and waits on them.
/// Every wait is on the probe's own callbacks, bounded: a probe that never fires fails the wait, never passes it.
@MainActor
final class DuoShellProbe {
    private(set) var layouts: [(layout: AdaptiveShellProbe.Layout, state: ObjectIdentifier)] = []
    private(set) var sidebar: CGRect?
    private(set) var rows: [String: CGRect] = [:]
    private(set) var frames: [AdaptiveShellProbe.Element: CGRect] = [:]
    private var onChange: (() -> Void)?

    init() {
        AdaptiveShellProbe.onLayout = { [weak self] layout, state in
            self?.layouts.append((layout, ObjectIdentifier(state)))
            self?.onChange?()
        }
        AdaptiveShellProbe.onSidebarFrame = { [weak self] frame in
            self?.sidebar = frame
            self?.onChange?()
        }
        AdaptiveShellProbe.onSidebarRow = { [weak self] identifier, frame in
            self?.rows[identifier] = frame
            self?.onChange?()
        }
        AdaptiveShellProbe.onFrame = { [weak self] element, frame in
            self?.frames[element] = frame
            self?.onChange?()
        }
    }

    /// Detaches every hook (they are global statics: a test must leave none behind).
    static func uninstall() {
        AdaptiveShellProbe.onLayout = nil
        AdaptiveShellProbe.onSidebarFrame = nil
        AdaptiveShellProbe.onSidebarRow = nil
        AdaptiveShellProbe.onFrame = nil
    }

    /// Forgets the sidebar's frames, so a later wait needs a fresh report from the sidebar coming back.
    func forgetSidebar() {
        sidebar = nil
        rows = [:]
    }

    /// Waits until `condition` holds, re-checking at each probe report; fails the test at the 10 s bound.
    func wait(_ test: XCTestCase, _ description: String, until condition: @escaping @MainActor () -> Bool) async {
        guard !condition() else { return }
        let met = test.expectation(description: description)
        met.assertForOverFulfill = false
        onChange = {
            if condition() {
                met.fulfill()
            }
        }
        await test.fulfillment(of: [met], timeout: 10)
        onChange = nil
    }

    /// The regular layout is drawn, every column and control reported, and the sidebar rows named in `rowIDs` too.
    func hasRegularFrames(rows rowIDs: [String]) -> Bool {
        layouts.last?.layout == .regular
            && (sidebar?.width ?? 0) > 0
            && [.contentColumn, .detailColumn, .detailPlaceholder, .toggle].allSatisfy { (frames[$0]?.width ?? 0) > 0 }
            && rowIDs.allSatisfy { (rows[$0]?.height ?? 0) > 0 }
    }
}

/// A borderless window that can still become key.
private final class DuoKeyWindow: NSWindow {
    override var canBecomeKey: Bool {
        true
    }
}

/// An `NSWindow` hosting the shell's adaptive root at `size` points, the size class overridden through the environment
/// (the SwiftUI-level equivalent of a trait override: the shell reads `\.horizontalSizeClass`, never the screen size).
/// External routes are off, so the layout under test never reaches a store.
@MainActor
func hostDuoShell(
    size: CGSize, sizeClass: UserInterfaceSizeClass, state: ShellState, destinations: ShellDestinations
) -> NSWindow {
    let shell = AdaptiveShellView(state: state, destinations: destinations, routesExternalEvents: false)
        .environment(\.horizontalSizeClass, sizeClass)
    let host = NSHostingView(rootView: shell.frame(width: size.width, height: size.height, alignment: .topLeading))
    // Borderless, so `.global` frames start at the content's own origin (a title bar would offset them); a key window
    // is the only one that hands a click to SwiftUI's controls.
    let window = DuoKeyWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    host.layoutSubtreeIfNeeded()
    return window
}

/// A real left click at `point` (top-left origin, points) of the window's content.
@MainActor
func clickDuoShell(_ point: CGPoint, in window: NSWindow, height: CGFloat) {
    guard let content = window.contentView else { return }
    let location = content.convert(CGPoint(x: point.x, y: content.isFlipped ? point.y : height - point.y), to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        guard let event = NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { continue }
        window.sendEvent(event)
    }
}

/// The item labels of the first `NSTabView` under `view`, if SwiftUI's macOS `TabView` is backed by one.
@MainActor
func tabLabels(in view: NSView) -> [String]? {
    if let tabView = view as? NSTabView {
        return tabView.tabViewItems.map(\.label)
    }
    for subview in view.subviews {
        if let labels = tabLabels(in: subview) {
            return labels
        }
    }
    return nil
}
