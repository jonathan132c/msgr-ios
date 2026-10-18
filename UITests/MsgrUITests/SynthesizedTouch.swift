import XCTest

/// One finger moving along several straight segments (MSGR-4.12-IOS), for a gesture XCUITest's public API cannot
/// express: its drags are a single segment, so a finger can never go down into the keyboard and back up again — the
/// CANCELLED interactive dismissal. Built from XCTest's own event types (`XCPointerEventPath`,
/// `XCSynthesizedEventRecord`, the ones its public drags are made of). They are not public API, so they are looked up
/// by name, and a missing one THROWS (the test fails loudly) rather than silently skipping the gesture. UI-test target
/// only; nothing here reaches the app.
@MainActor
enum SynthesizedTouch {
    /// Where the finger is, in window points, `time` seconds after it touched down.
    struct Waypoint: Equatable {
        let point: CGPoint
        let time: TimeInterval
    }

    struct Unavailable: Error, CustomStringConvertible {
        let description: String
    }

    /// Between waypoints the finger moves in small steps, so the gesture is a smooth pan, never a jump.
    private static let step: TimeInterval = 0.02
    /// UIInterfaceOrientation.portrait: the app is portrait-only.
    private static let portrait = 1

    private typealias InitTouch = @convention(c) (AnyObject, Selector, CGPoint, Double) -> AnyObject?
    private typealias MoveTouch = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
    private typealias LiftTouch = @convention(c) (AnyObject, Selector, Double) -> Void
    private typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject?
    private typealias Synthesize = @convention(c) (
        AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?
    ) -> Bool
    /// The completion's arguments (success / error) are not read: delivery itself is the signal.
    private typealias SynthesizeAsync = @convention(c) (
        AnyObject, Selector, AnyObject, @convention(block) () -> Void
    ) -> Void

    /// Touches down at the first waypoint, moves through the others in order and lifts at the last one, calling
    /// `observe` over and over while the finger is down (each call may read the screen), and returns once XCTest
    /// reports the whole gesture delivered — a completion signal, bounded by the path's length plus 10 s.
    static func perform(_ waypoints: [Waypoint], name: String, whileRunning observe: () -> Void) throws {
        let record = try makeRecord(waypoints, name: name)
        let selector = NSSelectorFromString("eventSynthesizer")
        guard XCUIDevice.shared.responds(to: selector),
              let synthesizer = XCUIDevice.shared.perform(selector)?.takeUnretainedValue() as? NSObject
        else { throw Unavailable(description: "XCUIDevice.eventSynthesizer is not available in this XCTest") }
        let synthesize = try method(synthesizer, "synthesizeEvent:completion:", as: SynthesizeAsync.self)
        let delivered = Flag()
        let completion: @convention(block) () -> Void = { delivered.set() }
        synthesize.call(synthesizer, synthesize.selector, record, completion)
        let deadline = Date().addingTimeInterval((waypoints.last?.time ?? 0) + 10)
        while !delivered.isSet {
            guard Date() < deadline else {
                throw Unavailable(description: "\(name) was never reported delivered")
            }
            observe()
            // The completion may arrive on the main queue: let it run.
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// Set once from XCTest's completion, on whatever queue it uses.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        var isSet: Bool {
            lock.withLock { value }
        }

        func set() {
            lock.withLock { value = true }
        }
    }

    /// Touches down at the first waypoint, moves through the others in order and lifts at the last one, then returns
    /// once the whole gesture has been delivered.
    static func perform(_ waypoints: [Waypoint], name: String) throws {
        let record = try makeRecord(waypoints, name: name)
        let synthesize = try method(record, "synthesizeWithError:", as: Synthesize.self)
        var error: NSError?
        guard synthesize.call(record, synthesize.selector, &error) else {
            throw Unavailable(description: "synthesizing \(name) failed: \(error.map(String.init(describing:)) ?? "")")
        }
    }

    private static func makeRecord(_ waypoints: [Waypoint], name: String) throws -> NSObject {
        guard let first = waypoints.first, let last = waypoints.last, waypoints.count > 1 else {
            throw Unavailable(description: "a touch path needs at least two waypoints")
        }
        let path = try initialize(
            "XCPointerEventPath", "initForTouchAtPoint:offset:", as: InitTouch.self
        ) { $0($1, $2, first.point, first.time) }
        let move = try method(path, "moveToPoint:atOffset:", as: MoveTouch.self)
        var previous = first
        for waypoint in waypoints.dropFirst() {
            let steps = max(1, Int(((waypoint.time - previous.time) / step).rounded(.up)))
            for index in 1 ... steps {
                let fraction = CGFloat(index) / CGFloat(steps)
                let point = CGPoint(
                    x: previous.point.x + (waypoint.point.x - previous.point.x) * fraction,
                    y: previous.point.y + (waypoint.point.y - previous.point.y) * fraction
                )
                move.call(path, move.selector, point, previous.time + (waypoint.time - previous.time) * fraction)
            }
            previous = waypoint
        }
        let lift = try method(path, "liftUpAtOffset:", as: LiftTouch.self)
        lift.call(path, lift.selector, last.time + step)

        let record = try initialize(
            "XCSynthesizedEventRecord", "initWithName:interfaceOrientation:", as: InitRecord.self
        ) { $0($1, $2, name as NSString, portrait) }
        let add = NSSelectorFromString("addPointerEventPath:")
        guard record.responds(to: add) else { throw Unavailable(description: "XCSynthesizedEventRecord.\(add)") }
        record.perform(add, with: path)
        return record
    }

    private struct Method<Function> {
        let call: Function
        let selector: Selector
    }

    private static func method<Function>(
        _ object: NSObject,
        _ name: String,
        as _: Function.Type
    ) throws -> Method<Function> {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector), let implementation = object.method(for: selector) else {
            throw Unavailable(description: "\(type(of: object)).\(name) is not available in this XCTest")
        }
        return Method(call: unsafeBitCast(implementation, to: Function.self), selector: selector)
    }

    /// `[[Class alloc] init…]`, the initializer called through `body`.
    private static func initialize<Function>(
        _ className: String,
        _ initializer: String,
        as function: Function.Type,
        _ body: (Function, AnyObject, Selector) -> AnyObject?
    ) throws -> NSObject {
        guard let type = NSClassFromString(className) as? NSObject.Type,
              let allocated = type.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject
        else { throw Unavailable(description: "\(className) is not available in this XCTest") }
        let initialize = try method(allocated, initializer, as: function)
        guard let object = body(initialize.call, allocated, initialize.selector) as? NSObject else {
            throw Unavailable(description: "\(className).\(initializer) returned nil")
        }
        return object
    }
}
