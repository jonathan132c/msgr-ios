#if os(iOS)
    import Foundation

    /// One local cadence for both voice and video: two seconds of 440/480 Hz tone, four seconds of silence.
    /// A complete PCM WAV buffer loops without a timer, download or bundled asset. Short ramps avoid clicks.
    enum RingbackTone {
        static let sampleRate = 16000
        static let toneSeconds = 2
        static let cadenceSeconds = 6

        /// The bytes never change, so they are generated once per process (lazily, thread-safe) instead of on
        /// every call's CallKit activation, which builds its player under the ringback lock.
        static let wave: Data = makeWave()

        private static func makeWave() -> Data {
            let frames = sampleRate * cadenceSeconds
            let toneFrames = sampleRate * toneSeconds
            let rampFrames = sampleRate / 100
            var data = Data()
            func word(_ value: UInt16) {
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
            }
            func doubleWord(_ value: UInt32) {
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
            }
            data.append(contentsOf: "RIFF".utf8)
            doubleWord(UInt32(36 + frames * 2))
            data.append(contentsOf: "WAVEfmt ".utf8)
            doubleWord(16)
            word(1) // PCM
            word(1) // mono
            doubleWord(UInt32(sampleRate))
            doubleWord(UInt32(sampleRate * 2))
            word(2)
            word(16)
            data.append(contentsOf: "data".utf8)
            doubleWord(UInt32(frames * 2))
            for frame in 0 ..< frames {
                var sample: Int16 = 0
                if frame < toneFrames {
                    let time = Double(frame) / Double(sampleRate)
                    let ramp = min(1, Double(min(frame, toneFrames - 1 - frame)) / Double(rampFrames))
                    let value = sin(2 * .pi * 440 * time) + sin(2 * .pi * 480 * time)
                    sample = Int16(value * ramp * 5000)
                }
                word(UInt16(bitPattern: sample))
            }
            return data
        }
    }
#endif
