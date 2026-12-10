import Foundation

/// Watches one window capture for frames that stop containing the window.
///
/// ScreenCaptureKit can keep a stream running while what it sends is one flat fill: the app re-created its surface, the
/// capture child died, the window was replaced under the same number. The overlay then sits on a blank window until
/// something rebuilds the capture — exactly what "Reset all" followed by setting the opacity again does by hand, which
/// is what users end up doing. This asks for the same recovery once frames have been flat for `flatDelay`.
///
/// A window can genuinely be one colour (a blank document, a white page filling the frame), and rebuilding that twice
/// a minute would only make it blink. So a recovery that does not bring content back accepts the flat frame and stays
/// quiet until content shows up by itself; the recovery budget is there for a capture that keeps going flat again.
struct CaptureWatchdog {
    enum Step: Equatable {
        case idle
        /// Frames have been flat long enough: unocclude the window and rebuild the capture.
        case recover
    }

    /// How long frames have to stay flat before a rebuild is worth its blink.
    var flatDelay: TimeInterval = 1
    /// Recoveries allowed inside `recoveryWindow`.
    var recoveryBudget = 2
    var recoveryWindow: TimeInterval = 60

    private var flatSince: Date?
    private var recoveries: [Date] = []
    private var accepted = false

    mutating func observe(flat: Bool, at now: Date) -> Step {
        guard flat else {
            flatSince = nil
            accepted = false
            recoveries.removeAll()
            return .idle
        }
        guard !accepted else { return .idle }
        let since = flatSince ?? now
        flatSince = since
        guard now.timeIntervalSince(since) >= flatDelay else { return .idle }
        recoveries = recoveries.filter { now.timeIntervalSince($0) < recoveryWindow }
        guard recoveries.count < recoveryBudget else {
            accepted = true
            return .idle
        }
        recoveries.append(now)
        flatSince = nil
        return .recover
    }

    /// The rebuild is done. `stillFlat` means the window really is one colour, so stop fighting it.
    mutating func recoveryFinished(stillFlat: Bool) {
        if stillFlat { accepted = true }
        flatSince = nil
    }

    /// A fresh capture was started for other reasons (resume after sleep, window back on screen): start over.
    mutating func reset() {
        flatSince = nil
        recoveries.removeAll()
        accepted = false
    }
}
