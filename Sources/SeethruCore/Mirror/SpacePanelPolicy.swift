import CoreGraphics

/// Pure visibility and Space-reattachment rules for overlay panels, extracted so multi-Space edge cases can be
/// unit-tested without WindowServer or AppKit panels.
enum SpacePanelPolicy {
    /// Whether `bounds` (from the on-screen window list) actually intersects at least one display.
    /// During a 3-finger Space swipe macOS exposes windows from the incoming Space in `CGWindowListCopyWindowInfo`
    /// while their bounds are still off-screen; resuming captures before the window enters a display starts streams
    /// against an unknown display and binds panels to the outgoing Space.
    static func isWindowOnScreen(bounds: CGRect?, screens: [CGRect]) -> Bool {
        guard let bounds else { return false }
        return screens.contains { screen in
            let intersection = screen.intersection(bounds)
            return !intersection.isNull && intersection.width > 0 && intersection.height > 0
        }
    }

    /// Whether visible panels must be detached and re-ordered onto the active Space.
    /// `NSWindow.isVisible` stays true when a panel is stranded on an inactive Space; `isOnActiveSpace` is the signal
    /// that distinguishes panels visible on the current desktop from ones left behind on another Space.
    static func needsReattach(
        shown: Bool,
        overlayVisible: Bool,
        overlayOnActiveSpace: Bool,
        covers: [(visible: Bool, onActiveSpace: Bool)]
    ) -> Bool {
        guard shown else { return false }
        if !overlayVisible || !overlayOnActiveSpace { return true }
        return covers.contains { !$0.visible || !$0.onActiveSpace }
    }

    /// Whether the backdrop covers are missing even though part of the target window is visible on a display.
    static func coversNeedSync(shown: Bool, coverCount: Int, visibleRectCount: Int) -> Bool {
        shown && coverCount == 0 && visibleRectCount > 0
    }
}
