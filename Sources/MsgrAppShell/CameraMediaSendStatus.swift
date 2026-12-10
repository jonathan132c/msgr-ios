import Foundation
import MsgrCameraFeature
import MsgrDesign
import Observation
import SwiftUI

/// The screen that opened the camera owns this state so it survives dismissal.
@MainActor
@Observable
final class CameraMediaSends {
    private struct Send {
        let kind: CameraCaptureKind
        let recipient: String?
    }

    private var active: [UUID: Send] = [:]
    var failure: String?

    var message: String? {
        guard let send = active.values.first else { return nil }
        if active.count > 1 {
            guard active.values.allSatisfy({ $0.kind == send.kind }) else { return "Sending media…" }
            return send.kind == .video ? "Sending videos…" : "Sending photos…"
        }
        let kind = send.kind == .video ? "video" : "photo"
        return send.recipient.map { "Sending \(kind) to \($0)…" } ?? "Sending \(kind)…"
    }

    func observer() -> CameraMediaSendObserver {
        let id = UUID()
        return { [weak self] update in
            guard let self else { return }
            switch update {
            case let .sending(kind, recipient):
                active[id] = Send(kind: kind, recipient: recipient)
            case .finished:
                active.removeValue(forKey: id)
            case .failed:
                if let send = active.removeValue(forKey: id) {
                    failure = send.kind == .video ? "Couldn't send video" : "Couldn't send photo"
                }
            }
        }
    }
}

struct CameraMediaSendStatus: View {
    let sends: CameraMediaSends

    var body: some View {
        Group {
            if let message = sends.message {
                chip(message) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MsgrColor.accent)
                        .accessibilityHidden(true)
                }
                .msgrSensitiveBar()
                .allowsHitTesting(false)
            } else if let failure = sends.failure {
                Button {
                    sends.failure = nil
                } label: {
                    chip(failure) {
                        Image(systemName: "exclamationmark.circle")
                            .accessibilityHidden(true)
                    }
                }
                // Gate fix carried by MSGR-11.238-IOS: the fork point's `.plain` style fails
                // `make press-style-check` (scripts/press_style_audit.py, MSGR-27.1-IOS), which every
                // Button must pass; the shared press style is the only style that audit admits.
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .accessibilityHint("Dismisses the notice")
            }
        }
        .padding(MsgrMetric.composerCornerRadius)
        .onChange(of: sends.message) { _, message in
            if let message {
                AccessibilityNotification.Announcement(message).post()
            }
        }
        .onChange(of: sends.failure) { _, failure in
            if let failure {
                AccessibilityNotification.Announcement(failure).post()
            }
        }
    }

    private func chip(_ text: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack {
            icon()
            Text(text)
                .font(MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.captionSize))
        }
        .foregroundStyle(MsgrColor.text)
        .padding(.horizontal)
        .frame(minHeight: MsgrMetric.minHitTarget)
        .background(MsgrColor.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(MsgrColor.border))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("camera-media-send-status")
    }
}
