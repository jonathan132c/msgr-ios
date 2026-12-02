import XCTest

extension XCUIApplication {
    /// Cancels the front-most confirmation dialog. iOS 26 on iPhone draws a confirmation dialog WITHOUT its
    /// cancel-role button (tapping outside the sheet is the Cancel, and any accessibility identifier on that button
    /// never reaches the hierarchy); earlier runtimes show a tappable "Cancel" button. The nightly runs iOS 26.2
    /// while `make uitest` runs the iOS 17 floor, so every dialog cancel goes through here.
    func cancelDialog() {
        let cancel = buttons["Cancel"].firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            let popover = popovers.firstMatch
            XCTAssertTrue(popover.waitForExistence(timeout: UIWait.standard))
            let panel = popover.frame
            let leadingMargin = panel.minX - frame.minX
            let offset = leadingMargin > 1
                ? CGVector(dx: leadingMargin / 2, dy: panel.midY - frame.minY)
                : CGVector(dx: panel.midX - frame.minX, dy: panel.minY - frame.minY - 1)
            coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        }
    }
}
