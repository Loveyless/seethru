import Foundation
import Testing
@testable import SeethruCore

@Suite struct CaptureWatchdogTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func needsAFlatSecondBeforeRebuilding() {
        var w = CaptureWatchdog()
        #expect(w.observe(flat: true, at: at(0)) == .idle)
        #expect(w.observe(flat: true, at: at(0.5)) == .idle)
        #expect(w.observe(flat: true, at: at(1.1)) == .recover)
    }

    @Test func contentResetsTheClock() {
        var w = CaptureWatchdog()
        #expect(w.observe(flat: true, at: at(0)) == .idle)
        #expect(w.observe(flat: false, at: at(0.9)) == .idle)
        #expect(w.observe(flat: true, at: at(1.0)) == .idle)
        #expect(w.observe(flat: true, at: at(2.1)) == .recover)
    }

    @Test func aWindowThatReallyIsOneColourIsLeftAlone() {
        var w = CaptureWatchdog()
        #expect(w.observe(flat: true, at: at(0)) == .idle)
        #expect(w.observe(flat: true, at: at(1.1)) == .recover)
        w.recoveryFinished(stillFlat: true)
        // Still flat: no second blink, no matter how long it stays that way.
        #expect(w.observe(flat: true, at: at(5)) == .idle)
        #expect(w.observe(flat: true, at: at(500)) == .idle)
        // Content came back on its own: watch again.
        #expect(w.observe(flat: false, at: at(501)) == .idle)
        #expect(w.observe(flat: true, at: at(502)) == .idle)
        #expect(w.observe(flat: true, at: at(503.1)) == .recover)
    }

    @Test func keepsTryingWhenRecoveryBringsContentBackButItGoesFlatAgain() {
        var w = CaptureWatchdog()
        #expect(w.observe(flat: true, at: at(0)) == .idle)
        #expect(w.observe(flat: true, at: at(1.1)) == .recover)
        w.recoveryFinished(stillFlat: false)
        #expect(w.observe(flat: true, at: at(2)) == .idle)
        #expect(w.observe(flat: true, at: at(3.1)) == .recover)
        w.recoveryFinished(stillFlat: false)
        // Third time within the window is over budget: accept it.
        #expect(w.observe(flat: true, at: at(4)) == .idle)
        #expect(w.observe(flat: true, at: at(5.1)) == .idle)
    }

    @Test func resetStartsOver() {
        var w = CaptureWatchdog()
        w.recoveryBudget = 1
        #expect(w.observe(flat: true, at: at(0)) == .idle)
        #expect(w.observe(flat: true, at: at(1.1)) == .recover)
        w.recoveryFinished(stillFlat: false)
        #expect(w.observe(flat: true, at: at(2)) == .idle)
        #expect(w.observe(flat: true, at: at(3.1)) == .idle) // over budget
        w.reset()
        #expect(w.observe(flat: true, at: at(10)) == .idle)
        #expect(w.observe(flat: true, at: at(11.1)) == .recover)
    }
}
