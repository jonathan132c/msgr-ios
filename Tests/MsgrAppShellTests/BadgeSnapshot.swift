import AppKit
import MsgrDesign
import SwiftUI
import XCTest

@MainActor
enum BadgeSnapshot {
    /// Read the label and value from the same hosted production button.
    static func rowAccessibility(
        _ row: some View,
        id: String,
        size: CGSize
    ) async throws -> (label: String, value: String?) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: true as NSNumber,
            with: "AXEnhancedUserInterface"
        )
        let host = NSHostingView(rootView: row.frame(width: size.width, height: size.height))
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        return try await eventually("accessibility attributes for \(id)") {
            host.layoutSubtreeIfNeeded()
            var nodes: [AnyObject] = [host]
            var seen = Set<ObjectIdentifier>()
            while let node = nodes.popLast() {
                guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
                if node.accessibilityIdentifier?() == id {
                    guard let label = node.accessibilityLabel?() ?? node.accessibilityTitle?() else { return nil }
                    let selector = NSSelectorFromString("accessibilityValue")
                    let value = node.responds(to: selector) ? node.perform(selector)?.takeUnretainedValue() : nil
                    return (label, value as? String ?? (value as? NSAttributedString)?.string)
                }
                nodes += (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            }
            return nil
        }
    }

    static func assertPicker(_ marked: AccentRender, plain: AccentRender, avatar: CGRect, name: String) throws {
        try save(plain, as: "\(name)-unverified")
        try save(marked, as: "\(name)-verified")
        let rect = CGRect(x: avatar.maxX + 5 - 18, y: avatar.maxY + 5 - 18, width: 18, height: 18)
        let image = NSImage(size: plain.size)
        image.addRepresentation(plain.bitmap)
        let reference = try referenceSeal()
        let expected = try AccentRender.draw(Image(nsImage: image).resizable().overlay(alignment: .topLeading) {
            reference.frame(width: 18, height: 18).offset(x: rect.minX, y: rect.minY)
        }, size: plain.size, scheme: .light)
        try compare(marked, with: expected, in: rect)
        try assertPlainAvatar(plain, avatar: avatar, name: name)
    }

    static func assertPlainAvatar(_ plain: AccentRender, avatar: CGRect, name: String) throws {
        let outsideTile = CGPoint(x: avatar.maxX + 2, y: avatar.maxY - 4)
        try AccentRender.assertSample(plain.rgb(at: outsideTile), is: MsgrColor.background, .light, name)
    }

    /// Compare the check and the part of the ring crossing the avatar separately from the much larger fill.
    static func assertAvatarPaints(
        _ actual: AccentRender, reference: AccentRender, plain: AccentRender, scheme: ColorScheme
    ) throws {
        let step = actual.size.width / CGFloat(actual.bitmap.pixelsWide)
        let ground = try AccentRender.swatch(MsgrColor.background, scheme)
        for (paint, area) in [
            (MsgrColor.background, CGRect(x: 55, y: 45, width: 13, height: 12)),
            (MsgrColor.onAccent, CGRect(x: 60, y: 51, width: 9, height: 7)),
        ] {
            let ink = try AccentRender.swatch(paint, scheme)
            // MSGR-27.13-IOS: in dark the check's `onAccent` (#0F1315) IS the theme background that surrounds the
            // avatar in the plain render, so this plain-vs-reference measure has nothing to see;
            // VerifiedBadgeRenderTests pins the check's ink on a contrasting backdrop in both themes.
            if paint != MsgrColor.background, ink.distance(to: ground) < 0.02 {
                continue
            }
            var count = 0
            var error = 0.0
            var plainError = 0.0
            for y in stride(from: area.minY, to: area.maxY, by: step) {
                for x in stride(from: area.minX, to: area.maxX, by: step) {
                    let point = CGPoint(x: x, y: y)
                    let target = try XCTUnwrap(reference.rgb(at: point))
                    let underlying = try XCTUnwrap(plain.rgb(at: point))
                    let contrast = underlying.distance(to: ink)
                    if contrast > 0.02, target.distance(to: ink) < contrast * 0.25 {
                        plainError += underlying.distance(to: target)
                        error += try XCTUnwrap(actual.rgb(at: point)).distance(to: target)
                        count += 1
                    }
                }
            }
            XCTAssertGreaterThan(count, 0, "the SVG reference must visibly paint the avatar")
            XCTAssertLessThan(error, 0.45 * plainError, "artboard ring or check in \(scheme)")
        }
        let leading = try XCTUnwrap(actual.rgb(at: CGPoint(x: 60, y: 50)))
        let trailing = try XCTUnwrap(actual.rgb(at: CGPoint(x: 68, y: 57)))
        XCTAssertGreaterThan(leading.red - trailing.red, 0.04, "diagonal accent fade")
    }

    /// AppKit decodes the artboard SVG masks independently of the production SwiftUI path.
    static func referenceSeal() throws -> some View {
        let outline = "M10.49 1.74Q12 .8 13.51 1.74Q15.03 2.68 16.81 2.81Q18.58 2.94 19.26 4.59"
            + "Q19.93 6.24 21.29 7.39Q22.65 8.54 22.23 10.27Q21.8 12 22.23 13.73Q22.65 15.46 21.29 16.61"
            + "Q19.93 17.76 19.26 19.41Q18.58 21.06 16.81 21.19Q15.03 21.32 13.51 22.26Q12 23.2 10.49 22.26"
            + "Q8.97 21.32 7.19 21.19Q5.42 21.06 4.74 19.41Q4.07 17.76 2.71 16.61Q1.35 15.46 1.77 13.73"
            + "Q2.2 12 1.77 10.27Q1.35 8.54 2.71 7.39Q4.07 6.24 4.74 4.59Q5.42 2.94 7.19 2.81Q8.97 2.68 10.49 1.74Z"
        func mask(_ path: String, padded: Bool = false) throws -> Image {
            let units = padded ? 26 : 24
            let origin = padded ? -1 : 0
            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='\(units * 8)' height='\(units * 8)' "
                + "viewBox='\(origin) \(origin) \(units) \(units)'>"
                + "<path \(path)/></svg>"
            return try Image(nsImage: XCTUnwrap(NSImage(data: Data(svg.utf8)))).resizable()
        }
        let ring = try mask("d='\(outline)' stroke='black' stroke-width='3'", padded: true)
        let seal = try mask("d='\(outline)'")
        let check = try mask("d='M7.6 12.3l3 3 5.8-6.2' fill='none' stroke='black' stroke-width='2.4' "
            + "stroke-linecap='round' stroke-linejoin='round'")
        return GeometryReader { geometry in
            ZStack {
                // The artboard sets overflow: visible. The ring's two tips extend beyond the viewBox.
                MsgrColor.background.mask(ring).padding(-geometry.size.width / 24)
                Rectangle().fill(MsgrColor.accentFade).mask(seal)
                MsgrColor.onAccent.mask(check)
            }
        }
    }

    static func compare(_ actual: AccentRender, with expected: AccentRender, in rect: CGRect) throws {
        var error = 0.0
        var samples = 0
        let step = actual.size.width / CGFloat(actual.bitmap.pixelsWide)
        for y in stride(from: rect.minY, to: rect.maxY, by: step) {
            for x in stride(from: rect.minX, to: rect.maxX, by: step) {
                let point = CGPoint(x: x, y: y)
                let target = try XCTUnwrap(expected.rgb(at: point))
                error += try XCTUnwrap(actual.rgb(at: point)).distance(to: target)
                samples += 1
            }
        }
        XCTAssertLessThan(error / Double(samples), 0.035, "mean channel error in the artboard seal crop")
    }

    static func saveCrop(_ render: AccentRender, bounds: CGRect, as name: String) throws {
        let scale = CGFloat(render.bitmap.pixelsWide) / render.size.width
        let pixels = bounds.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        let image = try XCTUnwrap(render.bitmap.cgImage?.cropping(to: pixels))
        try save(NSBitmapImageRep(cgImage: image), as: name)
        let measurements = "Badge bounds in points \(bounds)\nCrop in pixels \(pixels)\n"
        try measurements.write(to: directory.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
    }

    static func save(_ render: AccentRender, as name: String) throws {
        try save(render.bitmap, as: name)
    }

    private static var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/msgr-30-1-ios/snapshots")
    }

    private static func save(_ bitmap: NSBitmapImageRep, as name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
