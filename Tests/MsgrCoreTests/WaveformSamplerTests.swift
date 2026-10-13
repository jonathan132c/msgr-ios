import MsgrCore
import XCTest

/// A voice bubble always draws exactly 24 bars, each the RMS of its share of the samples, the loudest at 255.
final class WaveformSamplerTests: XCTestCase {
    func testAlways24BarsForAnySampleCount() {
        for count in [0, 1, 7, 24, 25, 1000, 44100] {
            let samples = (0 ..< count).map { Float(($0 % 10) - 5) / 5 }
            XCTAssertEqual(WaveformSampler.bars(from: samples).count, 24, "\(count) samples")
        }
        XCTAssertEqual(WaveformSampler.barCount, 24)
    }

    func testSilenceIsFlatAndTheLoudestBarIsFullHeight() {
        XCTAssertEqual(WaveformSampler.bars(from: [Float](repeating: 0, count: 480)), [UInt8](repeating: 0, count: 24))
        // The second half twice as loud as the first: bars 12 ... 23 are 255, bars 0 ... 11 half that.
        let samples = [Float](repeating: 0.25, count: 240) + [Float](repeating: -0.5, count: 240)
        let bars = WaveformSampler.bars(from: samples)
        XCTAssertEqual(Array(bars[12...]), [UInt8](repeating: 255, count: 12))
        XCTAssertEqual(Array(bars[..<12]), [UInt8](repeating: 128, count: 12))
    }

    func testNonFiniteSamplesAreIgnored() {
        let bars = WaveformSampler.bars(from: [.nan, .infinity, 1, 1], count: 2)
        XCTAssertEqual(bars, [0, 255])
    }
}
