import MsgrDesign
import MsgrSecurity
import MsgrStorage
import MsgrStoriesFeature
import SwiftUI
import UIKit
import XCTest

@MainActor
final class StoriesRenderTests: XCTestCase {
    func testArtboardTitleUsesRegisteredDisplayFaceAndProducesRenderAttachment() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        try StoriesFixture.seed(into: database)
        let model = StoriesModel(makeStore: {
            StoryStore(database: database, now: { StoriesFixture.now })
        }, ownInitials: "RO", now: { StoriesFixture.now })
        let laidOut = expectation(description: "seeded story observation reached the rendered hierarchy")
        laidOut.assertForOverFulfill = false
        // The phase is read inside a View body, so Observation re-renders it when the store's snapshot lands; a
        // `.background { }` closure here would be evaluated once, at construction, while the phase is still loading.
        let view = StoriesView(model: model)
            .environment(\.dynamicTypeSize, .large)
            .background(ReadySignal(model: model) { laidOut.fulfill() })
        let window = try phoneWindow()
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            model.stop()
        }
        await fulfillment(of: [laidOut], timeout: 5)
        window.layoutIfNeeded()
        XCTAssertEqual(model.sections.new.map(\.name), ["Mara Okafor", "Tenants Union", "Jonas Reyes"])
        XCTAssertEqual(model.sections.viewed.map(\.name), ["Dad", "Priya Lal"])
        let title = try XCTUnwrap(Self.label("title-stories", in: window))
        XCTAssertEqual(title.text, "Stories")
        XCTAssertEqual(title.font.fontName, MsgrFont.displayBold)
        XCTAssertEqual(title.font.pointSize, 32, accuracy: 0.1)
        XCTAssertGreaterThan(title.frame.height, 0)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Stories-390x844"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func phoneWindow() throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.overrideUserInterfaceStyle = .dark
        window.traitOverrides.preferredContentSizeCategory = .large
        return window
    }

    private static func label(_ id: String, in view: UIView) -> UILabel? {
        if let label = view as? UILabel, label.accessibilityIdentifier == id {
            return label
        }
        return view.subviews.lazy.compactMap { Self.label(id, in: $0) }.first
    }
}

/// Appears once the model's observed phase is ready; its body is what makes the phase an observed dependency.
private struct ReadySignal: View {
    let model: StoriesModel
    let onReady: () -> Void

    var body: some View {
        if model.phase == .ready {
            Color.clear.onAppear(perform: onReady)
        }
    }
}
