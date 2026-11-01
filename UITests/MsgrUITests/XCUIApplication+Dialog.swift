import XCTest

extension XCUIApplication {
    /// Cancels the front-most confirmation dialog. iOS 26 on iPhone draws a confirmation dialog WITHOUT its
    /// cancel-role button (tapping outside the sheet is the Cancel, and any accessibility identifier on that button
    /// never reaches the hierarchy); earlier runtimes show a tappable "Cancel" button. The nightly runs iOS 26.2
    /// while `make uitest` runs the iOS 17 floor, so every dialog cancel goes through here.
    func cancelDialog() {
        let cancel = buttons["Cancel"]
        if cancel.exists {
            cancel.tap()
        } else {
            coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        }
    }
}
