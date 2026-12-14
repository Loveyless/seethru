import CoreGraphics
import Testing
@testable import SeethruCore

@Suite struct SpacePanelPolicyTests {
    private let mainScreen = [CGRect(x: 0, y: 0, width: 1470, height: 956)]

    @Test func windowSlidOffScreenDuringSpaceSwipeIsNotVisible() {
        // Real bounds seen during a 3-finger Space swipe: x=1494 on a 1470-wide display.
        let offScreen = CGRect(x: 1494, y: 735, width: 270, height: 162)
        #expect(!SpacePanelPolicy.isWindowOnScreen(bounds: offScreen, screens: mainScreen))
        #expect(!SpacePanelPolicy.isWindowOnScreen(bounds: nil, screens: mainScreen))
    }

    @Test func partiallyOrFullyVisibleWindowIsOnScreen() {
        let onScreen = CGRect(x: 0, y: 735, width: 270, height: 162)
        let edge = CGRect(x: 1460, y: 735, width: 270, height: 162)
        #expect(SpacePanelPolicy.isWindowOnScreen(bounds: onScreen, screens: mainScreen))
        #expect(SpacePanelPolicy.isWindowOnScreen(bounds: edge, screens: mainScreen))
    }

    @Test func detectsOverlayOrCoverStrandedOnAnotherSpace() {
        // AppKit keeps `isVisible == true` when a panel is stuck on an inactive Space; `isOnActiveSpace` is false.
        #expect(SpacePanelPolicy.needsReattach(
            shown: true,
            overlayVisible: true,
            overlayOnActiveSpace: false,
            covers: [(visible: true, onActiveSpace: true)]
        ))
        #expect(SpacePanelPolicy.needsReattach(
            shown: true,
            overlayVisible: true,
            overlayOnActiveSpace: true,
            covers: [(visible: true, onActiveSpace: false)]
        ))
        #expect(SpacePanelPolicy.needsReattach(
            shown: true,
            overlayVisible: false,
            overlayOnActiveSpace: true,
            covers: [(visible: true, onActiveSpace: true)]
        ))
        #expect(!SpacePanelPolicy.needsReattach(
            shown: true,
            overlayVisible: true,
            overlayOnActiveSpace: true,
            covers: [(visible: true, onActiveSpace: true)]
        ))
        #expect(!SpacePanelPolicy.needsReattach(
            shown: false,
            overlayVisible: false,
            overlayOnActiveSpace: false,
            covers: []
        ))
    }

    @Test func detectsMissingCoversWhenWindowHasVisibleRects() {
        #expect(SpacePanelPolicy.coversNeedSync(shown: true, coverCount: 0, visibleRectCount: 1))
        #expect(!SpacePanelPolicy.coversNeedSync(shown: true, coverCount: 1, visibleRectCount: 1))
        #expect(!SpacePanelPolicy.coversNeedSync(shown: false, coverCount: 0, visibleRectCount: 1))
        #expect(!SpacePanelPolicy.coversNeedSync(shown: true, coverCount: 0, visibleRectCount: 0))
    }
}
