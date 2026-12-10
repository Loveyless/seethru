import Testing
@testable import SeethruCore

@Suite struct FrameSamplerTests {
    private func sample(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8 = 255) -> FrameSampler.Sample {
        FrameSampler.Sample(r: r, g: g, b: b, a: a)
    }

    @Test func oneColourIsFlat() {
        #expect(FrameSampler.verdict(Array(repeating: sample(255, 255, 255), count: 64)) == .flat)
        #expect(FrameSampler.verdict(Array(repeating: sample(18, 18, 20), count: 64)) == .flat)
    }

    @Test func noiseWithinToleranceIsStillFlat() {
        #expect(FrameSampler.verdict([sample(250, 250, 250), sample(253, 248, 251)]) == .flat)
    }

    @Test func oneDarkSampleIsContent() {
        #expect(FrameSampler.verdict([sample(255, 255, 255), sample(255, 255, 255), sample(20, 20, 20)]) == .content)
    }

    @Test func aTransparentFrameIsEmpty() {
        // What a window with nothing drawn looks like once ScreenCaptureKit is told not to fill it with white. No
        // window is transparent for its whole frame, so this must never be drawn as if it were the window.
        #expect(FrameSampler.verdict([sample(0, 0, 0, 0), sample(0, 0, 0, 0)]) == .empty)
        #expect(FrameSampler.verdict([sample(3, 2, 1, 0), sample(1, 1, 1, 1)]) == .empty)
    }

    @Test func aBlackOpaqueFrameIsFlatNotEmpty() {
        #expect(FrameSampler.verdict([sample(0, 0, 0), sample(0, 0, 0)]) == .flat)
    }

    @Test func anUnreadableFrameIsNotAFailure() {
        // Never act on "could not read it": DRM windows and protected content must be left alone.
        #expect(FrameSampler.verdict([]) == .unknown)
        #expect(FrameSampler.verdict([]) != .flat)
    }
}
