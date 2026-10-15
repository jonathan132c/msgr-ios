#if DEBUG
    import AVFoundation
    import CoreGraphics
    import Foundation
    import ImageIO
    import UniformTypeIdentifiers

    /// DEBUG builds only: the bytes the `-msgr-ui-test-chats conversation-attachments` launch seals into its throwaway
    /// attachment store (MSGR-5.5-IOS) — a small generated JPEG for the view-once photo and the "fixture audio file", a
    /// deterministic 42-second AAC `.m4a` written with `AVAudioFile` at launch. Generated, so no media binary ships and
    /// nothing exists in Release.
    enum UITestFixtureMedia {
        /// The voice message's length.
        static let voiceMilliseconds: Int64 = 42000

        /// A 320 x 240 gradient JPEG.
        static func photo() -> Data {
            let width = 320
            let height = 240
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return Data() }
            for column in stride(from: 0, to: width, by: 8) {
                context.setFillColor(red: CGFloat(column) / CGFloat(width), green: 0.6, blue: 0.4, alpha: 1)
                context.fill(CGRect(x: column, y: 0, width: 8, height: height))
            }
            let output = NSMutableData()
            guard let image = context.makeImage(),
                  let destination = CGImageDestinationCreateWithData(
                      output as CFMutableData,
                      UTType.jpeg.identifier as CFString,
                      1,
                      nil
                  )
            else { return Data() }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
            return output as Data
        }

        /// 42 s of a tone whose loudness rises and falls (so the waveform has a shape), AAC in an `.m4a`.
        static func voice() -> Data {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("msgr-ui-test-voice-\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            // The AVAudioFile must be gone (its moov atom written) before the bytes are read back.
            guard writeTone(to: url) else { return Data() }
            return (try? Data(contentsOf: url)) ?? Data()
        }

        private static func writeTone(to url: URL) -> Bool {
            let sampleRate = 16000.0
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
            ]
            guard let file = try? AVAudioFile(forWriting: url, settings: settings),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16000),
                  let channel = buffer.floatChannelData?[0]
            else { return false }
            let total = Int(sampleRate) * Int(voiceMilliseconds / 1000)
            var written = 0
            while written < total {
                let count = min(Int(buffer.frameCapacity), total - written)
                for index in 0 ..< count {
                    let time = Double(written + index) / sampleRate
                    let envelope = 0.2 + 0.7 * abs(sin(time * .pi / 7))
                    channel[index] = Float(envelope * sin(2 * .pi * 220 * time))
                }
                buffer.frameLength = AVAudioFrameCount(count)
                guard (try? file.write(from: buffer)) != nil else { return false }
                written += count
            }
            return true
        }
    }
#endif
