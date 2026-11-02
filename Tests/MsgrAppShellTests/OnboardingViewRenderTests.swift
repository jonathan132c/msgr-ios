#if canImport(AppKit)
    import AppKit
    @testable import MsgrAppShell
    import SwiftUI
    import XCTest

    /// MSGR-4.19-IOS: the onboarding screens hosted in an AppKit window on macOS, one step at a time. The simulator UI
    /// tests drive the flow end to end; these prove every step lays out and draws, and that each step (and the
    /// available state of the username step) changes what is drawn.
    @MainActor
    final class OnboardingViewRenderTests: XCTestCase {
        private static let screen = CGSize(width: 390, height: 844)

        private func draw(_ view: some View, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
            let host = NSHostingView(rootView: view)
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: Self.screen),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            host.display()
            let bitmap = try XCTUnwrap(
                host.bitmapImageRepForCachingDisplay(in: host.bounds),
                "the screen did not draw",
                file: file,
                line: line
            )
            host.cacheDisplay(in: host.bounds, to: bitmap)
            XCTAssertEqual(bitmap.size, Self.screen, file: file, line: line)
            return try XCTUnwrap(bitmap.tiffRepresentation, file: file, line: line)
        }

        func testEveryStepDrawsAndDiffers() async throws {
            // The empty field is drawn from its own model: a drawn view's `.task(id: nicknameEntry)` restarts on the
            // edit below and would race the test's own check (bumping the check generation so the test's answer is
            // dropped as stale and Next stays disabled).
            let empty = try draw(OnboardingView(model: OnboardingModelTests.model().model))

            let model = OnboardingModelTests.model().model
            model.nicknameEntry = "mara"
            await model.checkAvailability()
            XCTAssertTrue(model.canAdvance, "the checked username did not enable Next")
            let available = try draw(OnboardingView(model: model))
            XCTAssertNotEqual(empty, available, "an available username drew nothing new")

            await model.next()
            XCTAssertEqual(model.step, .profile)
            let profile = try draw(OnboardingView(model: model))
            XCTAssertNotEqual(available, profile)

            model.skip()
            XCTAssertEqual(model.step, .findContacts)
            let contacts = try draw(OnboardingView(model: model))
            XCTAssertNotEqual(profile, contacts)
        }

        func testTheGateDrawsWhileCheckingAndOnboarding() async throws {
            let gate = OnboardingGate(readStatus: { .needed }, makeModel: { _ in OnboardingModelTests.model().model })
            _ = try draw(OnboardingRootView(gate: gate))
            await gate.resolve()
            _ = try draw(OnboardingRootView(gate: gate))
            XCTAssertTrue(gate.blocksTabs)
        }
    }
#endif
