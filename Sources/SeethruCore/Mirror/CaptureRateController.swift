import Foundation

/// Decides when a ScreenCaptureKit stream can drop from 60 fps to 10 fps and when it must snap back to 60 fps.
///
/// Dropping to 10 fps is cautious (2s of stillness and at least 3s between slowdowns) because reconfiguring a stream
/// costs a frame. Waking up to 60 fps is immediate on user input, geometry change, or real visual motion so video,
/// scrolling, and dragging never start sluggish.
struct CaptureRateController: Equatable {
    static let fastFPS: Int32 = 60
    static let slowFPS: Int32 = 10

    var stillDelay: TimeInterval = 2
    var slowCooldown: TimeInterval = 3

    private(set) var isSlow = false
    private var lastRateChange = Date.distantPast

    var fps: Int32 { isSlow ? Self.slowFPS : Self.fastFPS }

    /// Evaluates whether the stream should toggle between 60 fps and 10 fps based on when motion was last observed.
    /// Returns true if `isSlow` changed and the caller should reconfigure the stream.
    @discardableResult
    mutating func evaluate(lastChange: Date, at now: Date) -> Bool {
        let still = now.timeIntervalSince(lastChange) > stillDelay
        if still {
            guard !isSlow, now.timeIntervalSince(lastRateChange) > slowCooldown else { return false }
            isSlow = true
            lastRateChange = now
            return true
        } else {
            guard isSlow else { return false }
            isSlow = false
            lastRateChange = now
            return true
        }
    }

    /// Wakes the stream to 60 fps immediately on user input or geometry changes and defers the next slowdown.
    /// Returns true if the stream was slow and now needs reconfiguration.
    @discardableResult
    mutating func wake(at now: Date) -> Bool {
        lastRateChange = now
        guard isSlow else { return false }
        isSlow = false
        return true
    }

    mutating func reset(at now: Date = .distantPast) {
        isSlow = false
        lastRateChange = now
    }
}
