@testable import MsgrAppShell
import MsgrDesign
import MsgrStorage
import SwiftUI
import UIKit
import XCTest

@MainActor
final class InAppBannerLayoutTests: XCTestCase {
    func testPhoneCardGeometryTypographyAndTargets() async throws {
        let clock = InAppBannerTestClock()
        let model = InAppBannerModel(clock: clock.clock)
        // `accessibilityReduceMotion` is read-only in the environment: the banner's DEBUG seam places the card at
        // rest at once, so geometry is measured without an entry transition in flight.
        InAppBannerMotion.uiTestReducesMotion = true
        defer { InAppBannerMotion.uiTestReducesMotion = false }
        model.updateContext(InAppBannerContext(active: true, tabsVisible: true, requiresAuthentication: false))
        let message = InAppBannerMessage(
            messageID: "layout", conversationID: "mara", title: "Mara Okafor with a very long conversation name",
            avatar: Data([0, 1]), preview: "A two line message about coffee and the draft agreement this afternoon"
        )
        model.receive(messageID: "layout", lookup: { (message, true) }, revalidate: { model.context })
        await model.settled()
        let settled = expectation(description: "rendered banner has laid out its targets and artwork")
        let protected = expectation(description: "the overlay registered its own sensitive bar")
        var frames: [String: CGRect] = [:]
        var fulfilled = false
        var registered = false
        let requiredFrames = ["card", "open", "dismiss", "avatar", "close-artwork", "handle", "title", "time", "body"]
        let view = InAppBannerView(model: model, onLayout: { latest in
            frames = latest
            if !fulfilled, requiredFrames.allSatisfy({
                latest[$0]?.isEmpty == false
            }) {
                fulfilled = true
                settled.fulfill()
            }
        })
        .padding(.horizontal, InAppBannerMetric.sideInset)
        .padding(.top, InAppBannerMetric.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.msgrBlockScreenshots, false)
        .environment(\.dynamicTypeSize, .large)
        .onPreferenceChange(MsgrSensitiveBarKey.self) { sensitive in
            if sensitive, !registered {
                registered = true
                protected.fulfill()
            }
        }
        let window = try phoneWindow()
        window.overrideUserInterfaceStyle = .dark
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer {
            model.dismiss()
            window.isHidden = true
        }
        await fulfillment(of: [settled, protected], timeout: 5)
        try verifyFrames(frames)
        try await verifyRenderedTypography(in: window, frames: frames, message: message)
    }

    /// A window outside the host app's scene is never laid out or rendered on iOS 17: attach it to that scene.
    private func phoneWindow() throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        return window
    }

    private func verifyFrames(_ frames: [String: CGRect]) throws {
        let card = try XCTUnwrap(frames["card"])
        XCTAssertEqual(card.minX, 10, accuracy: 0.5)
        XCTAssertEqual(card.minY, 54, accuracy: 0.5)
        XCTAssertEqual(card.width, 370, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames["avatar"]).width, 40, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames["close-artwork"]).height, 36, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames["handle"]).width, 36, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(frames["handle"]).height, 4, accuracy: 0.5)
        for target in ["open", "dismiss"] {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(frames[target]).height, 44)
        }
        let data = try JSONSerialization.data(withJSONObject: frames.mapValues {
            ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height]
        }, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "rendered-banner-phone-frames"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Compare pixels from the actual banner labels with independently hosted reference Text. This catches
    /// a missing/wrong .font on a label even when the font helpers and tokens themselves are correct.
    private func verifyRenderedTypography(
        in window: UIWindow, frames: [String: CGRect], message: InAppBannerMessage
    ) async throws {
        let actual = snapshot(window)
        let references = try [
            TypographyReference(
                id: "title", text: XCTUnwrap(message.title), face: MsgrFont.bodySemiBold, size: 15,
                lines: 1, spacing: 0, color: MsgrColor.text, frame: XCTUnwrap(frames["title"])
            ),
            TypographyReference(
                id: "time", text: "now", face: MsgrFont.bodyRegular, size: 12,
                lines: 1, spacing: 0, color: MsgrColor.muted, frame: XCTUnwrap(frames["time"])
            ),
            TypographyReference(
                id: "body", text: XCTUnwrap(message.preview), face: MsgrFont.bodyRegular, size: 14,
                lines: 2, spacing: 2, color: MsgrColor.muted, frame: XCTUnwrap(frames["body"])
            ),
        ]
        let expected = await referenceSnapshot(in: window, references: references)
        for item in references {
            let registered = try XCTUnwrap(UIFont(name: item.face, size: item.size))
            XCTAssertEqual(registered.fontName, item.face, "reference must not use a fallback face")
            let drawn = try crop(actual, to: item.frame)
            let target = try crop(expected, to: item.frame)
            let error = try inkDifference(drawn, target)
            XCTAssertLessThan(error, 0.10, "rendered \(item.id) differs from \(item.face) \(item.size) pt")
            attach(UIImage(cgImage: drawn), name: "rendered-banner-\(item.id)")
            attach(UIImage(cgImage: target), name: "reference-banner-\(item.id)")
            let details = "\(item.id): \(item.face), \(item.size) pt, line limit \(item.lines)"
            let measurement = XCTAttachment(string: "\(details), normalized pixel error \(error)")
            measurement.name = "rendered-banner-\(item.id)-typography"
            measurement.lifetime = .keepAlways
            add(measurement)
        }
    }

    private func referenceSnapshot(in window: UIWindow, references: [TypographyReference]) async -> UIImage {
        let ready = expectation(description: "independent typography reference has laid out")
        var signalled = false
        let reference = ZStack(alignment: .topLeading) {
            MsgrColor.surface
            ForEach(references) { item in
                Text(verbatim: item.text)
                    .font(.custom(item.face, fixedSize: item.size))
                    .foregroundStyle(item.color)
                    .lineSpacing(item.spacing).lineLimit(item.lines).truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .frame(width: item.frame.width, height: item.frame.height, alignment: .topLeading)
                    .offset(x: item.frame.minX, y: item.frame.minY)
            }
        }
        .frame(width: window.bounds.width, height: window.bounds.height, alignment: .topLeading)
        .ignoresSafeArea()
        .environment(\.dynamicTypeSize, .large)
        .inAppBannerFrame("reference")
        .onPreferenceChange(InAppBannerLayoutKey.self) { latest in
            if !signalled, latest["reference"]?.size == window.bounds.size {
                signalled = true
                ready.fulfill()
            }
        }
        window.rootViewController = UIHostingController(rootView: reference)
        await fulfillment(of: [ready], timeout: 5)
        return snapshot(window)
    }

    private func snapshot(_ window: UIWindow) -> UIImage {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            // Synchronously flush this hierarchy's rendered updates after its own layout signal.
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
    }

    private func crop(_ image: UIImage, to frame: CGRect) throws -> CGImage {
        let pixels = frame.applying(CGAffineTransform(scaleX: image.scale, y: image.scale)).integral
        return try XCTUnwrap(image.cgImage?.cropping(to: pixels))
    }

    private func inkDifference(_ actual: CGImage, _ expected: CGImage) throws -> Double {
        guard actual.width == expected.width, actual.height == expected.height else {
            XCTFail("rendered and reference label crops must have matching dimensions")
            return .infinity
        }
        let drawn = try rgba(actual)
        let target = try rgba(expected)
        var difference = 0.0
        var ink = 0.0
        for pixel in stride(from: 0, to: target.count, by: 4) {
            for channel in 0 ..< 3 {
                difference += abs(Double(drawn[pixel + channel]) - Double(target[pixel + channel]))
                ink += abs(Double(target[pixel + channel]) - Double(target[channel]))
            }
        }
        XCTAssertGreaterThan(ink, 1000, "reference must contain visible text")
        return difference / max(1, ink)
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    private func attach(_ image: UIImage, name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private struct TypographyReference: Identifiable {
    let id: String
    let text: String
    let face: String
    let size: CGFloat
    let lines: Int
    let spacing: CGFloat
    let color: Color
    let frame: CGRect
}
