import Foundation
import Testing
@testable import SeethruCore

@Suite struct CaptureRateControllerTests {
    private let base = Date(timeIntervalSince1970: 10_000)
    private func at(_ s: TimeInterval) -> Date { base.addingTimeInterval(s) }

    @Test func dropsToSlowAfterStillDelayAndCooldown() {
        var r = CaptureRateController()
        #expect(r.fps == 60)
        // Still for 1.5s: not long enough yet.
        #expect(r.evaluate(lastChange: at(0), at: at(1.5)) == false)
        #expect(r.fps == 60)
        // Still for 2.1s: drops to 10 fps.
        #expect(r.evaluate(lastChange: at(0), at: at(2.1)) == true)
        #expect(r.isSlow)
        #expect(r.fps == 10)
        // Repeated evaluation while still does not re-trigger reconfiguration.
        #expect(r.evaluate(lastChange: at(0), at: at(5.0)) == false)
    }

    @Test func wakesImmediatelyOnMotionAndRespectsCooldownBeforeSlowingAgain() {
        var r = CaptureRateController()
        #expect(r.evaluate(lastChange: at(0), at: at(2.5)) == true)
        #expect(r.fps == 10)

        // Motion happens behind/inside the window -> immediate jump back to 60 fps.
        #expect(r.evaluate(lastChange: at(4.0), at: at(4.1)) == true)
        #expect(r.fps == 60)

        // Even after 2.1s of stillness (at 6.2s), cooldown since last rate change (4.1s -> 2.1s < 3s) holds 60 fps.
        #expect(r.evaluate(lastChange: at(4.0), at: at(6.2)) == false)
        #expect(r.fps == 60)

        // Past both stillDelay and slowCooldown (at 7.2s) -> drops back to 10 fps.
        #expect(r.evaluate(lastChange: at(4.0), at: at(7.2)) == true)
        #expect(r.fps == 10)
    }

    @Test func userActivityWakesImmediatelyAndDelaysNextSlowdown() {
        var r = CaptureRateController()
        // Activity while already fast does not reconfigure, but defers slowdown by slowCooldown.
        #expect(r.wake(at: at(1.0)) == false)
        #expect(r.evaluate(lastChange: at(0), at: at(3.5)) == false)
        #expect(r.fps == 60)

        // Once cooldown passes, drops to slow.
        #expect(r.evaluate(lastChange: at(0), at: at(4.2)) == true)
        #expect(r.fps == 10)

        // User click/scroll wakes immediately from slow -> fast.
        #expect(r.wake(at: at(5.0)) == true)
        #expect(r.fps == 60)
    }
}

@Suite struct PIDBundleIDCacheTests {
    @Test func cachesLookupResultsIncludingNilAndEvictsOnDemand() {
        final class Counter: @unchecked Sendable {
            var calls: [Int32] = []
        }
        let counter = Counter()
        let cache = PIDBundleIDCache(observeTerminations: false) { pid in
            counter.calls.append(pid)
            return pid == 100 ? "com.example.app" : nil
        }

        #expect(cache.bundleID(for: 100) == "com.example.app")
        #expect(cache.bundleID(for: 100) == "com.example.app")
        #expect(cache.bundleID(for: 200) == nil)
        #expect(cache.bundleID(for: 200) == nil)
        // Each PID queried only once even when the result is nil.
        #expect(counter.calls == [100, 200])

        // After eviction (e.g. process terminated), next access re-queries.
        cache.evict(pid: 100)
        #expect(cache.bundleID(for: 100) == "com.example.app")
        #expect(counter.calls == [100, 200, 100])
    }
}
