import AVKit
import Combine
import MsgrCore
import MsgrDesign
import SwiftUI

/// Opens a protected playback copy on demand and shares one player between the bubble and full screen.
struct VideoAttachmentView: View {
    let messageID: String
    let position: Int
    let durationMs: Int64?
    let expiresAt: Int64?
    let access: any ConversationAttachmentAccess

    @Environment(\.scenePhase) private var scenePhase
    @State private var player: AVPlayer?
    @State private var tempFile: VideoPlaybackFile?
    @State private var opening: Task<Void, Never>?
    @State private var expanded = false
    @State private var failed = false

    var body: some View {
        VStack(spacing: ConversationStyle.composerGap) {
            HStack {
                Button { play(fullScreen: true) } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel(ConversationPresenter.expandVideoTitle)
                .accessibilityIdentifier("attachment-video-expand")
                .disabled(opening != nil)
                Spacer(minLength: ConversationStyle.composerGap)
                Text(durationMs.map(VoiceDuration.text(milliseconds:)) ?? ConversationPresenter.videoText)
                    .font(ConversationStyle.captionFont)
            }
            inlinePlayback
                .frame(maxWidth: .infinity)
                .frame(height: ConversationStyle.attachmentImageMaxHeight)
            if failed {
                Text(ConversationPresenter.videoLoadFailedText).font(ConversationStyle.captionFont)
            }
        }
        .padding(.horizontal, FilmLayout.inset)
        .frame(idealWidth: FilmLayout.width, maxWidth: FilmLayout.width)
        .foregroundStyle(.white)
        .background(.black, in: RoundedRectangle(cornerRadius: ConversationStyle.quoteCornerRadius))
        .task(id: expiresAt) { await closeAtExpiry() }
        .onDisappear {
            if !expanded {
                release()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if expired {
                expanded = false
                release()
            } else if phase != .active {
                player?.pause()
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $expanded) { fullScreen }
        #else
        .sheet(isPresented: $expanded) { fullScreen }
        #endif
    }

    @ViewBuilder
    private var inlinePlayback: some View {
        if expanded {
            Color.clear
        } else if let player {
            VideoPlayer(player: player)
                .accessibilityIdentifier("attachment-video-player")
                .task(id: player.currentItem) { await observeFailure(of: player.currentItem) }
        } else if opening != nil {
            ProgressView(ConversationPresenter.preparingVideoText)
        } else {
            Button { play() } label: {
                Label(
                    failed ? ConversationPresenter.retryTitle : ConversationPresenter.playVideoTitle,
                    systemImage: "play.fill"
                )
                .frame(minHeight: ConversationStyle.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityIdentifier("attachment-video-play")
        }
    }

    private var fullScreen: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button { expanded = false } label: {
                    Image(systemName: "xmark")
                        .frame(width: ConversationStyle.minHitTarget, height: ConversationStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel(ConversationPresenter.closeTitle)
                .accessibilityIdentifier("attachment-video-close")
            }
            .padding(.horizontal, ConversationStyle.composerHorizontalPadding)
            if let player {
                VideoPlayer(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("attachment-video-full-screen-player")
                    .task(id: player.currentItem) { await observeFailure(of: player.currentItem) }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { Color.black.ignoresSafeArea() }
        .msgrSensitiveScreen(.conversation)
        .preferredColorScheme(.dark)
        .task(id: expiresAt) { await closeAtExpiry() }
    }

    private func play(fullScreen: Bool = false) {
        guard opening == nil, !expired else { return }
        if let player {
            expanded = fullScreen
            player.play()
            return
        }
        failed = false
        opening = Task {
            defer {
                if !Task.isCancelled {
                    opening = nil
                }
            }
            do {
                let url = try await Task.detached {
                    try await access.openTempFile(messageID: messageID, position: position)
                }.value
                let playbackFile = VideoPlaybackFile(url: url, access: access)
                guard !Task.isCancelled, !expired else { return }
                let asset = AVURLAsset(url: url)
                let playable = try await asset.load(.isPlayable)
                guard !Task.isCancelled, !expired else { return }
                guard playable else {
                    failed = true
                    return
                }
                let item = AVPlayerItem(asset: asset)
                let opened = AVPlayer(playerItem: item)
                tempFile = playbackFile
                player = opened
                expanded = fullScreen
                opened.play()
            } catch {
                if !Task.isCancelled {
                    failed = true
                }
            }
        }
    }

    private func observeFailure(of item: AVPlayerItem?) async {
        guard let item else { return }
        for await status in item.publisher(for: \.status, options: [.initial, .new]).values where status == .failed {
            guard !Task.isCancelled, player?.currentItem === item else { return }
            expanded = false
            release()
            failed = true
            return
        }
    }

    private var deadline: Date? {
        expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    private var expired: Bool {
        deadline.map { $0 <= Date() } ?? false
    }

    private func closeAtExpiry() async {
        guard let deadline else { return }
        do {
            try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            expanded = false
            release()
        } catch {}
    }

    private func release() {
        opening?.cancel()
        opening = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        tempFile = nil
    }

    private enum FilmLayout {
        static let width: CGFloat = 230
        static let inset = ConversationStyle.composerGap
    }
}

/// A dismissed or removed bubble owns the protected copy until its player is detached.
private final class VideoPlaybackFile: Sendable {
    private let url: URL
    private let access: any ConversationAttachmentAccess

    init(url: URL, access: any ConversationAttachmentAccess) {
        self.url = url
        self.access = access
    }

    deinit {
        Task { [access, url] in await access.closeTempFile(url) }
    }
}
