@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.2-IOS (AC7): the zoom pills show only the lenses the device has.
final class CameraLensPillsTests: XCTestCase {
    /// A phone with only the 1× and 2 lenses has no `.5` pill.
    func testNoUltraWideOmitsTheHalfPill() {
        let pills = CameraLensPills.pills(for: [.wide, .telephoto])
        XCTAssertEqual(pills.map(\.title), ["1×", "2"])
        XCTAssertFalse(pills.contains { $0.title == ".5" })
        XCTAssertEqual(CameraLensPills.selected(in: pills, zoomFactor: 1)?.title, "1×", "1× is the default")
    }

    /// The companion case: the mapping, not a fixed list — an ultra-wide adds `.5`, in zoom order.
    func testAnUltraWideAddsTheHalfPillInZoomOrder() {
        let pills = CameraLensPills.pills(for: [.telephoto, .ultraWide, .wide])
        XCTAssertEqual(pills.map(\.title), [".5", "1×", "2"])
        XCTAssertEqual(pills.map(\.zoomFactor), [0.5, 1, 2])
        XCTAssertEqual(CameraLensPills.selected(in: pills, zoomFactor: 1)?.title, "1×")
    }

    func testTheOneXPillIsAlwaysPresent() {
        XCTAssertEqual(CameraLensPills.pills(for: []).map(\.title), ["1×"])
        XCTAssertEqual(CameraLensPills.pills(for: [.ultraWide]).map(\.title), [".5", "1×"])
    }

    func testEachPillCarriesItsZoomLabelAndIdentifier() {
        let pills = CameraLensPills.pills(for: CameraLens.allCases)
        XCTAssertEqual(pills.map(\.accessibilityLabel), ["Zoom .5×", "Zoom 1×", "Zoom 2×"])
        XCTAssertEqual(pills.map(\.identifier), ["camera-zoom-0.5", "camera-zoom-1", "camera-zoom-2"])
    }

    func testThePinchRangeSpansThePills() {
        XCTAssertEqual(CameraLensPills.zoomRange(for: CameraLensPills.pills(for: CameraLens.allCases)), 0.5 ... 2)
        XCTAssertEqual(CameraLensPills.zoomRange(for: CameraLensPills.pills(for: [.wide])), 1 ... 2)
    }
}
