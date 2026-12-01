import MsgrCore
import MsgrDesign
import SwiftUI
#if os(iOS)
    import AVFoundation
    import UIKit
#endif

/// The voice note row (design/msgr/Conversation.dc.html, MSGR-5.5-IOS): a 44 pt play button (radius 15, accent-fade
/// fill, `onAccent` glyph), a 24-bar waveform (3 pt bars, 3 pt gaps, radius 2, at most 28 pt; the played portion the
/// accent fade, the rest `waveformRest`) and the chip "0:42 · 1x" that cycles the speed 1x → 1.5x → 2x. In an outgoing
/// (accent-fade) bubble the colours come from `ConversationStyle.voicePalette(outgoing: true)`: an `onAccent` tile with
/// an `accent1` glyph, played bars `onAccent`, the rest `onAccentMuted`.
///
/// Playback (iOS) decrypts the file to a protected temp file, plays it with `AVAudioPlayer` (`enableRate`), turns the
/// proximity sensor on while playing and routes to the earpiece while the phone is at the ear (speaker otherwise);
/// stopping deletes the temp file. The bars come from the store (computed once) via the model.
struct VoiceMessageRow: View {
    let messageID: String
    let position: Int
    let durationMs: Int64
    let outgoing: Bool
    /// The presenter's label ("Voice message, 0:42"), read by VoiceOver for the row.
    let label: String
    let model: ConversationModel

    #if os(iOS)
        @State private var player = VoicePlayer()
    #endif

    private var progress: Double {
        #if os(iOS)
            player.progress
        #else
            0
        #endif
    }

    private var isPlaying: Bool {
        #if os(iOS)
            player.isPlaying
        #else
            false
        #endif
    }

    var body: some View {
        HStack(spacing: ConversationStyle.voiceRowGap) {
            playButton
            waveform
            chip
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .onAppear { model.loadWaveform(messageID: messageID) }
        #if os(iOS)
            .onDisappear { player.stop() }
            .onChange(of: model.speed(for: messageID)) { _, speed in player.rate = speed.rate }
        #endif
    }

    private var palette: ConversationStyle.VoicePalette {
        ConversationStyle.voicePalette(outgoing: outgoing)
    }

    private var playButton: some View {
        Button(action: togglePlayback) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .resizable()
                .scaledToFit()
                .frame(width: ConversationStyle.systemIconSize, height: ConversationStyle.systemIconSize)
                .foregroundStyle(palette.playGlyph)
                .frame(width: ConversationStyle.voicePlaySize, height: ConversationStyle.voicePlaySize)
                .msgrPressFill(
                    palette.playFill,
                    in: RoundedRectangle(cornerRadius: ConversationStyle.voicePlayCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(isPlaying ? "Pause voice message" : "Play voice message")
        .accessibilityIdentifier("voice-play")
    }

    private var waveform: some View {
        let bars = VoiceWaveform.levels(model.waveform(for: messageID))
        let played = Int((Double(bars.count) * progress).rounded(.down))
        let palette = palette
        return HStack(alignment: .center, spacing: ConversationStyle.waveformBarGap) {
            ForEach(Array(bars.enumerated()), id: \.offset) { index, level in
                RoundedRectangle(cornerRadius: ConversationStyle.waveformBarCornerRadius, style: .continuous)
                    .fill(index < played ? palette.played : .flat(palette.rest))
                    .frame(width: ConversationStyle.waveformBarWidth, height: VoiceWaveform.height(level))
            }
        }
        .frame(height: ConversationStyle.waveformMaxHeight)
        // One VoiceOver stop for the whole waveform ("Waveform, 24 bars"), never one per bar.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(VoiceWaveform.accessibilityLabel)
        .accessibilityValue(VoiceWaveform.accessibilityValue(bars))
        .accessibilityIdentifier("voice-waveform")
    }

    private var chip: some View {
        let text = ConversationPresenter.voiceChip(durationMs: durationMs, speed: model.speed(for: messageID))
        return Button {
            model.cycleSpeed(messageID: messageID)
        } label: {
            Text(text)
                .font(ConversationStyle.voiceChipFont)
                .foregroundStyle(outgoing ? ConversationStyle.outgoingStatus : ConversationStyle.voiceChipText)
                .monospacedDigit()
                .frame(minWidth: ConversationStyle.minHitTarget, minHeight: ConversationStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(raised: ConversationStyle.bubblePressFill(outgoing: outgoing)))
        .accessibilityLabel(text)
        .accessibilityHint("Changes the playback speed")
        .accessibilityIdentifier("voice-speed-chip")
    }

    private func togglePlayback() {
        #if os(iOS)
            if player.isPlaying {
                player.stop()
                return
            }
            let rate = model.speed(for: messageID).rate
            Task {
                guard let url = await model.openFile(messageID: messageID, position: position) else { return }
                player.play(url: url, rate: rate) { finished in model.closeFile(finished) }
            }
        #endif
    }
}

/// The waveform's pure geometry: always `WaveformSampler.barCount` bars (flat until the stored bars are known), each
/// scaled between the minimum and the 28 pt maximum.
enum VoiceWaveform {
    /// The waveform's single VoiceOver element label.
    static let accessibilityLabel = "Waveform"

    /// The waveform's VoiceOver value: its bar count ("24 bars").
    static func accessibilityValue(_ bars: [UInt8]) -> String {
        "\(bars.count) bars"
    }

    static func levels(_ stored: [UInt8]?) -> [UInt8] {
        guard let stored, stored.count == WaveformSampler.barCount else {
            return [UInt8](repeating: 0, count: WaveformSampler.barCount)
        }
        return stored
    }

    static func height(_ level: UInt8) -> CGFloat {
        let span = ConversationStyle.waveformMaxHeight - ConversationStyle.waveformMinHeight
        return ConversationStyle.waveformMinHeight + span * CGFloat(level) / 255
    }
}

#if os(iOS)
    /// Plays one decrypted voice file: `AVAudioPlayer` with `enableRate`, the proximity sensor on while playing, and
    /// the route switched to the earpiece while the phone is held to the ear (`overrideOutputAudioPort(.none)` on a
    /// `.playAndRecord` session WITHOUT `.defaultToSpeaker`, so `.none` falls back to the receiver) and to the speaker
    /// otherwise (`VoicePlaybackRoute`). Hands the temp file back when playback ends.
    @MainActor
    @Observable
    final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
        private(set) var isPlaying = false
        private(set) var progress: Double = 0
        var rate: Float = 1 {
            didSet { player?.rate = rate }
        }

        @ObservationIgnored private var player: AVAudioPlayer?
        @ObservationIgnored private var file: URL?
        @ObservationIgnored private var onFinish: ((URL) -> Void)?
        @ObservationIgnored private var ticker: Timer?
        @ObservationIgnored private var proximityObserver: (any NSObjectProtocol)?

        func play(url: URL, rate: Float, onFinish: @escaping (URL) -> Void) {
            stop()
            guard let player = try? AVAudioPlayer(contentsOf: url) else {
                onFinish(url)
                return
            }
            file = url
            self.onFinish = onFinish
            self.player = player
            player.delegate = self
            player.enableRate = true
            self.rate = rate
            player.rate = rate
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(
                .playAndRecord,
                mode: .spokenAudio,
                options: VoicePlaybackRoute.categoryDefaultsToSpeaker ? [.defaultToSpeaker] : []
            )
            try? session.setActive(true)
            UIDevice.current.isProximityMonitoringEnabled = true
            proximityObserver = NotificationCenter.default.addObserver(
                forName: UIDevice.proximityStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { Self.route(nearEar: UIDevice.current.proximityState) }
            }
            Self.route(nearEar: UIDevice.current.proximityState)
            isPlaying = player.play()
            ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        }

        func stop() {
            player?.stop()
            player = nil
            ticker?.invalidate()
            ticker = nil
            if let proximityObserver {
                NotificationCenter.default.removeObserver(proximityObserver)
            }
            proximityObserver = nil
            UIDevice.current.isProximityMonitoringEnabled = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            isPlaying = false
            progress = 0
            if let file, let onFinish {
                onFinish(file)
            }
            file = nil
            onFinish = nil
        }

        private func tick() {
            guard let player, player.duration > 0 else { return }
            progress = min(player.currentTime / player.duration, 1)
        }

        /// The earpiece while the phone is at the ear, the speaker otherwise (`VoicePlaybackRoute`).
        private static func route(nearEar: Bool) {
            let port: AVAudioSession.PortOverride = switch VoicePlaybackRoute.forProximity(nearEar: nearEar) {
            case .earpiece: .none
            case .speaker: .speaker
            }
            try? AVAudioSession.sharedInstance().overrideOutputAudioPort(port)
        }

        nonisolated func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully _: Bool) {
            Task { @MainActor in self.stop() }
        }
    }
#endif
