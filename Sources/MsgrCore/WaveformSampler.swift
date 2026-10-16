/// The voice message's waveform (MSGR-5.5-IOS): decoded samples reduced to the bubble's fixed number of bars, computed
/// once per message and stored, never recomputed on every draw.
///
/// Invariants: the result always has exactly `count` bars (zeros when there are no samples or only silence); each bar
/// is the root-mean-square of one contiguous, equal share of the samples, normalized so the loudest bar is 255.
public enum WaveformSampler {
    /// How many bars a voice bubble draws (design/msgr/Conversation.dc.html).
    public static let barCount = 24

    /// `count` bars (0 ... 255) for `samples` (any range; only magnitudes matter).
    public static func bars(from samples: [Float], count: Int = barCount) -> [UInt8] {
        guard count > 0 else { return [] }
        guard !samples.isEmpty else { return Array(repeating: 0, count: count) }
        var levels = [Float](repeating: 0, count: count)
        for index in 0 ..< count {
            let start = index * samples.count / count
            let end = (index + 1) * samples.count / count
            guard end > start else { continue }
            var sum: Float = 0
            for sample in samples[start ..< end] where sample.isFinite {
                sum += sample * sample
            }
            levels[index] = (sum / Float(end - start)).squareRoot()
        }
        guard let loudest = levels.max(), loudest > 0 else { return Array(repeating: 0, count: count) }
        return levels.map { UInt8(clamping: Int(($0 / loudest * 255).rounded())) }
    }
}
