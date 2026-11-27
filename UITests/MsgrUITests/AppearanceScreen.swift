import XCTest

/// MSGR-25.4-IOS: the shared helpers of the appearance UI tests — the launch, the DEBUG appearance probe, Block
/// screenshots off (sensitive screens capture black while it is on) and a MEASURED render: the mean luminance of a
/// background strip in a real screenshot, so an assertion is a render change, never an element's presence.
enum AppearanceScreen {
    /// The probe's identifier (`UITestAppearanceProbeView`) and the launch argument that installs it.
    static let probeIdentifier = "ui-test-appearance"
    static let probeArgument = "-msgr-ui-test-appearance-probe"

    /// A light render's background strip is above this mean luminance (light `background` #F6F7F4 ≈ 0.97).
    static let lightFloor = 0.5
    /// A dark render's background strip is below this mean luminance (dark `background` #0F1315 ≈ 0.07).
    static let darkCeiling = 0.3

    /// Sets the simulator's system appearance, then launches the registered app on `fixture` with the probe.
    @MainActor
    static func launch(
        appearance: XCUIDevice.Appearance,
        fixture: String = "conversation",
        extra: [String] = []
    ) -> XCUIApplication {
        XCUIDevice.shared.appearance = appearance
        let app = MsgrLaunch.app(arguments: [
            "-msgr-ui-test-keychain", "registered", "-msgr-ui-test-chats", fixture, probeArgument,
        ] + extra)
        XCTAssertTrue(app.staticTexts["title-chats"].waitForExistence(timeout: UIWait.standard), "Chats never appeared")
        return app
    }

    @MainActor
    static func probe(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: probeIdentifier).firstMatch
    }

    /// Waits, bounded, on the probe's own value — the color scheme the app resolved — reaching `scheme`.
    @MainActor
    static func waitForScheme(_ scheme: String, in app: XCUIApplication) -> Bool {
        let probe = probe(in: app)
        guard probe.waitForExistence(timeout: UIWait.standard) else { return false }
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", scheme), object: probe)
        return XCTWaiter.wait(for: [reached], timeout: UIWait.standard) == .completed
    }

    /// The tab bar's background strip (its leading 8 pt, clear of every tab button).
    @MainActor
    static func tabBarStrip(in app: XCUIApplication) -> CGRect {
        let bar = app.tabBars.firstMatch.frame
        return CGRect(x: bar.minX + 1, y: bar.minY + 4, width: 6, height: max(bar.height - 30, 8))
    }

    /// The screen's background strip: the leading 2–8 pt (inside every screen's content inset), below the status bar
    /// and header, above the bottom 140 pt (tab bar, composer, home indicator).
    @MainActor
    static func backgroundStrip(in app: XCUIApplication) -> CGRect {
        let window = app.windows.firstMatch.frame
        return CGRect(x: window.minX + 2, y: window.minY + 130, width: 6, height: max(window.height - 270, 40))
    }

    /// Mean luminance (0…1) of `rect` (points) in a fresh screenshot.
    @MainActor
    static func luminance(of rect: CGRect) -> Double? {
        LuminanceBitmap(XCUIScreen.main.screenshot().image)?.meanLuminance(in: rect)
    }

    /// Re-screenshots until `rect`'s mean luminance satisfies `holds`, bounded by `UIWait.standard`; the last value.
    @MainActor
    static func waitForLuminance(of rect: CGRect, _ holds: @escaping (Double) -> Bool) -> (Bool, Double?) {
        var last: Double?
        let predicate = NSPredicate { _, _ in
            last = luminance(of: rect)
            return last.map(holds) ?? false
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        return (XCTWaiter.wait(for: [expectation], timeout: UIWait.standard) == .completed, last)
    }

    /// A pixel reads light at or above this luminance (light `background` ≈ 0.97, a system-dimmed light screen ≈ 0.75,
    /// dark `background` ≈ 0.07).
    static let lightPixel = 0.55
    /// AC3's "light across the whole surface": at least this share of ALL the surface's pixels read light …
    static let surfaceLightShare = 0.5
    /// … and at least this share of every cell of a grid laid over it (≈ 90 pt cells, at most 3 × 6), so no region —
    /// a header, a sheet's lower half, a card — can stay dark while the rest carries the average. A cell of a dark
    /// background reads light only where glyphs are (well under this); a light cell keeps it even beside an accent
    /// button or an outgoing bubble.
    static let cellLightShare = 0.2

    /// The whole window: a full screen's surface.
    @MainActor
    static func screenSurface(in app: XCUIApplication) -> CGRect {
        app.windows.firstMatch.frame
    }

    /// Asserts `surface` (default: the whole window) renders light across all of it — the light-pixel share of the
    /// surface and of every grid cell, re-measured on fresh screenshots until it holds, bounded by `UIWait.standard` —
    /// and attaches the screenshot that was judged as `appearance-light-<name>` (the walkthrough's artifact).
    @MainActor
    static func assertLight(
        _ name: String,
        surface: CGRect? = nil,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let rect = surface ?? screenSurface(in: app)
        var judged: XCUIScreenshot?
        var last: LightCoverage?
        let predicate = NSPredicate { _, _ in
            let shot = XCUIScreen.main.screenshot()
            judged = shot
            last = LuminanceBitmap(shot.image)?.lightCoverage(in: rect, threshold: lightPixel)
            return last?.holds(surface: surfaceLightShare, cell: cellLightShare) ?? false
        }
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: nil)
        let light = XCTWaiter.wait(for: [expectation], timeout: UIWait.standard) == .completed
        if let judged {
            let attachment = XCTAttachment(screenshot: judged)
            attachment.name = "appearance-light-\(name)"
            attachment.lifetime = .keepAlways
            XCTContext.runActivity(named: "light: \(name)") { $0.add(attachment) }
        }
        XCTAssertTrue(
            light,
            "\(name) does not read light across its surface \(rect): \(last?.summary ?? "no measurement")",
            file: file,
            line: line
        )
    }

    /// The smallest rectangle holding every frame (an attachment menu's rows, a dialog's title and buttons).
    @MainActor
    static func union(_ elements: [XCUIElement]) -> CGRect {
        elements.filter(\.exists).map(\.frame).reduce(CGRect.null) { $0.union($1) }
    }

    /// Settings > Privacy > Block screenshots off, then Back to Settings. Each step waits on its own element.
    @MainActor
    static func turnOffBlockScreenshots(in app: XCUIApplication) {
        app.tabBars.buttons["tab-settings"].tap()
        let privacy = app.buttons["settings-row-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: UIWait.standard), "Privacy row never appeared")
        privacy.tap()
        XCTAssertTrue(app.staticTexts["title-privacy"].waitForExistence(timeout: UIWait.standard), "no Privacy")
        let toggle = app.descendants(matching: .any).matching(identifier: "privacy-row-block-screenshots").firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: UIWait.standard), "Block screenshots row never appeared")
        let bottom = app.windows.firstMatch.frame.maxY - 80
        for _ in 0 ..< 3 where !toggle.isHittable || toggle.frame.maxY > bottom {
            app.swipeUp()
        }
        if toggle.value as? String == "1" {
            toggle.tap()
        }
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [off], timeout: UIWait.standard), .completed, "Block screenshots stayed on")
        app.buttons["privacy-back"].tap()
        XCTAssertTrue(app.tabBars.buttons["tab-chats"].waitForExistence(timeout: UIWait.standard), "no Settings")
    }

    /// Returns to the Chats tab's list.
    @MainActor
    static func showChats(in app: XCUIApplication) {
        app.tabBars.buttons["tab-chats"].tap()
        XCTAssertTrue(app.textFields["chats-search"].waitForExistence(timeout: UIWait.standard), "no chat list")
    }
}

/// A screenshot decoded once into sRGB RGBA bytes, addressed in points.
struct LuminanceBitmap {
    let width: Int
    let height: Int
    let scale: CGFloat
    let bytes: [UInt8]

    init?(_ image: UIImage) {
        guard let cgImage = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        width = cgImage.width
        height = cgImage.height
        scale = image.scale
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: cgImage.width,
                height: cgImage.height,
                bitsPerComponent: 8,
                bytesPerRow: cgImage.width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            return true
        }
        guard drawn else { return nil }
        bytes = buffer
    }

    /// The mean of (0.2126 R + 0.7152 G + 0.0722 B) / 255 over every pixel inside `rect`, or nil when it is empty.
    func meanLuminance(in rect: CGRect) -> Double? {
        let minX = max(Int(rect.minX * scale), 0)
        let maxX = min(Int(rect.maxX * scale), width)
        let minY = max(Int(rect.minY * scale), 0)
        let maxY = min(Int(rect.maxY * scale), height)
        guard minX < maxX, minY < maxY else { return nil }
        var total = 0.0
        for y in minY ..< maxY {
            for x in minX ..< maxX {
                let offset = (y * width + x) * 4
                total += 0.2126 * Double(bytes[offset]) + 0.7152 * Double(bytes[offset + 1])
                    + 0.0722 * Double(bytes[offset + 2])
            }
        }
        return total / 255 / Double((maxX - minX) * (maxY - minY))
    }

    /// The share of pixels at or above `threshold` luminance over `rect` (points) and over each cell of a grid of
    /// ≈ 90 pt cells (at most 3 columns × 6 rows), sampling every point (one pixel per `scale`), or nil when `rect` is
    /// empty or off the screenshot.
    func lightCoverage(in rect: CGRect, threshold: Double) -> LightCoverage? {
        let screen = CGRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        let bounds = rect.intersection(screen)
        guard !bounds.isNull, bounds.width >= 1, bounds.height >= 1 else { return nil }
        let columns = min(3, max(1, Int(bounds.width / 90)))
        let rows = min(6, max(1, Int(bounds.height / 90)))
        var light = [Int](repeating: 0, count: columns * rows)
        var counted = [Int](repeating: 0, count: columns * rows)
        let step = max(Int(scale), 1)
        let limit = threshold * 255
        for y in stride(from: Int(bounds.minY * scale), to: Int(bounds.maxY * scale), by: step) {
            let row = min(Int((CGFloat(y) / scale - bounds.minY) / bounds.height * CGFloat(rows)), rows - 1)
            for x in stride(from: Int(bounds.minX * scale), to: Int(bounds.maxX * scale), by: step) {
                let fraction = (CGFloat(x) / scale - bounds.minX) / bounds.width
                let column = min(Int(fraction * CGFloat(columns)), columns - 1)
                let offset = (y * width + x) * 4
                let value = 0.2126 * Double(bytes[offset]) + 0.7152 * Double(bytes[offset + 1])
                    + 0.0722 * Double(bytes[offset + 2])
                let cell = row * columns + column
                counted[cell] += 1
                if value >= limit {
                    light[cell] += 1
                }
            }
        }
        let total = counted.reduce(0, +)
        guard total > 0 else { return nil }
        let cells = zip(light, counted).map { $1 == 0 ? 1 : Double($0) / Double($1) }
        return LightCoverage(surface: Double(light.reduce(0, +)) / Double(total), cells: cells, columns: columns)
    }
}

/// How much of a surface reads light: over the whole surface and per grid cell (row-major, `columns` wide).
struct LightCoverage {
    let surface: Double
    let cells: [Double]
    let columns: Int

    /// Whether the whole surface and every cell reach their shares.
    func holds(surface minimum: Double, cell cellMinimum: Double) -> Bool {
        surface >= minimum && (cells.min() ?? 0) >= cellMinimum
    }

    /// "surface 0.83, darkest cell 0.41 (row 2, column 1)", for a failure message.
    var summary: String {
        let darkest = cells.indices.min { cells[$0] < cells[$1] } ?? 0
        let share = cells.isEmpty ? 0 : cells[darkest]
        return String(
            format: "surface %.2f, darkest cell %.2f (row %d, column %d)",
            surface, share, darkest / columns + 1, darkest % columns + 1
        )
    }
}
