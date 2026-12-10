@preconcurrency import ScreenCaptureKit
import CoreGraphics

/// Settings every capture in this app shares, so the three places that build an `SCStreamConfiguration` cannot drift
/// apart on the one thing that matters most here: alpha.
enum StreamDefaults {
    /// `SCStreamConfiguration.backgroundColor` is `unowned(unsafe)` — it does not keep the colour alive — so it has
    /// to be one that lives as long as the process.
    static let clear = CGColor(gray: 0, alpha: 0)

    /// A see-through overlay must show what the window draws, including nothing where it has not drawn: alpha is
    /// pinned here instead of relying on the defaults, so a capture can never start backing empty areas with white and
    /// turn a window that is repainting into a white block.
    static func keepAlpha(_ c: SCStreamConfiguration) {
        c.shouldBeOpaque = false
        c.backgroundColor = clear
    }
}
