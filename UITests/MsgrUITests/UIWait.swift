import Foundation

/// Upper bounds for UI waits that return as soon as their condition holds (`waitForExistence`,
/// `waitForNonExistence`, predicate expectations, the layout pollers). The UI gate runs three
/// simulator clones at once (#79), and on a loaded host the suite's old 5 s bound failed on Clone 3
/// for screens that then appeared (CallMinimize, BackupSetup; #81). A larger bound costs nothing on a
/// passing run: the wait still returns the moment its condition holds.
///
/// Never use this for a wait that must time out to pass, such as
/// `XCTAssertFalse(viewer.waitForExistence(timeout: 2))`: there the duration IS the assertion, so it
/// keeps its own literal.
enum UIWait {
    /// The bound every former 5 s wait uses.
    static let standard: TimeInterval = 15
}
