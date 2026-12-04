import CoreGraphics

/// Where the 78 pt focus square shows (MSGR-31.2-IOS), in the viewfinder's own coordinates, and whether a long press
/// locked focus and exposure there.
public struct CameraFocus: Equatable, Sendable {
    /// The point in the viewfinder (points, top-left origin).
    public let point: CGPoint
    /// Locked by a long press: the square stays until the next tap.
    public let isLocked: Bool
    /// Tells two taps at the same point apart, so an older tap's timer never hides a newer square.
    let serial: Int
}

/// Focus and exposure (MSGR-31.2-IOS): a tap sets both at the point and shows the focus square for one second; a long
/// press locks them there until the next tap. The second runs on the model's injected clock (`sleep`), so the timer's
/// expiry and the explicit lock are pinned separately.
public extension CameraModel {
    /// How long a tap's focus square stays.
    static let focusSquareDuration: Duration = .seconds(1)

    /// A tap on the viewfinder at `point` in a viewfinder `size`: sets focus + exposure there, shows the square for
    /// `focusSquareDuration`. A tap ends any lock.
    func tapFocus(at point: CGPoint, in size: CGSize) async {
        guard canFocus else { return }
        let serial = place(at: point, locked: false)
        focusTask = Task { [weak self, sleep] in
            await sleep(Self.focusSquareDuration)
            guard !Task.isCancelled else { return }
            self?.hideFocus(serial: serial)
        }
        await capture.focus(at: Self.normalized(point, in: size), locked: false)
    }

    /// A long press at `point`: locks focus + exposure there; the square stays until the next tap.
    func lockFocus(at point: CGPoint, in size: CGSize) async {
        guard canFocus else { return }
        place(at: point, locked: true)
        await capture.focus(at: Self.normalized(point, in: size), locked: true)
    }

    /// `point` as the 0…1 fraction of `size` the capture device takes.
    static func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(
            x: min(max(point.x / size.width, 0), 1),
            y: min(max(point.y / size.height, 0), 1)
        )
    }

    /// Focus works only on a live viewfinder: access granted and nothing under review.
    private var canFocus: Bool {
        permission == .authorized && review == nil
    }

    @discardableResult
    private func place(at point: CGPoint, locked: Bool) -> Int {
        focusTask?.cancel()
        focusTask = nil
        let serial = (focus?.serial ?? 0) + 1
        focus = CameraFocus(point: point, isLocked: locked, serial: serial)
        return serial
    }

    private func hideFocus(serial: Int) {
        guard let focus, focus.serial == serial, !focus.isLocked else { return }
        self.focus = nil
    }
}
