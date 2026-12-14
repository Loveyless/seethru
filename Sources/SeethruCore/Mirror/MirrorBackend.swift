import AppKit
import ApplicationServices
import PrivateAPI

/// Mirror backend: shows a see-through live copy of the window and parks the original off-screen.
/// Needs Screen Recording (capture) and Accessibility (moving the original).
@MainActor
public final class MirrorBackend: OpacityBackend {
    /// Both permissions are required up front. Plain transparency only uses Screen Recording; click-through and
    /// always-on-top park the original off-screen, which uses Accessibility.
    public let capabilities: BackendCapabilities = [.alwaysOnTop, .clickThrough]
    public let requiredPermissions: [PermissionKind] = [.screenRecording, .accessibility]
    public var onWindowLost: (@MainActor (WindowID, BackendError?) -> Void)?

    private let resolver: any AXWindowIDResolving
    private let journal: HiddenWindowJournal
    private let hub = BackdropHub()
    private let coordinator: StackCoordinator
    private var sessions: [WindowID: any OverlaySession] = [:]
    private var starting: [WindowID: (value: Double, options: WindowOptions)] = [:]

    public init(resolver: any AXWindowIDResolving = DynamicAXWindowIDResolver(), journal: HiddenWindowJournal = HiddenWindowJournal()) {
        self.resolver = resolver
        self.journal = journal
        self.coordinator = StackCoordinator(hub: hub)
    }

    public func setOpacity(_ window: WindowInfo, value: Double, options: WindowOptions) async throws {
        if value >= 0.999 && options == .none {
            restore(window.id)
            return
        }
        let wantsParked = options.clickThrough || options.alwaysOnTop
        if let s = sessions[window.id] {
            if s.isParked == wantsParked {
                s.update(alpha: value, options: options)
                return
            }
            restore(window.id) // switching between in-place and parked: start over
        }
        if starting[window.id] != nil { // a start is in flight (slider drag): remember the latest value
            starting[window.id] = (value, options)
            return
        }
        starting[window.id] = (value, options)
        let session: any OverlaySession = wantsParked
            ? MirrorSession(window: window, alpha: value, options: options, resolver: resolver, journal: journal, hub: hub)
            : InPlaceSession(window: window, alpha: value, hub: hub, coordinator: coordinator)
        session.onEnded = { [weak self] id, error in
            self?.sessions[id] = nil
            self?.onWindowLost?(id, error)
        }
        do {
            try await session.start()
        } catch {
            starting[window.id] = nil
            throw error
        }
        guard let latest = starting.removeValue(forKey: window.id),
              !(latest.value >= 0.999 && latest.options == .none) else {
            // Cancelled or reset back to opaque while the stream was starting up.
            session.stop()
            return
        }
        sessions[window.id] = session
        session.update(alpha: latest.value, options: latest.options)
    }

    public func restore(_ id: WindowID) {
        starting.removeValue(forKey: id)
        sessions.removeValue(forKey: id)?.stop()
    }

    public func restoreAll() {
        let all = sessions.values
        sessions.removeAll()
        starting.removeAll()
        all.forEach { $0.stop() }
        journal.clear()
    }

    /// Launch-time sweep: if a previous run died while windows were parked off-screen, bring them back.
    /// Returns the number of windows recovered.
    @discardableResult
    public static func recoverHiddenWindows(journal: HiddenWindowJournal = HiddenWindowJournal(),
                                            resolver: any AXWindowIDResolving = DynamicAXWindowIDResolver()) -> Int {
        guard AXIsProcessTrusted() else { return 0 }
        var recovered = 0
        for e in journal.entries {
            guard let w = AXWindow.find(pid: e.pid, number: e.windowNumber, resolver: resolver) else { continue }
            var target = CGPoint(x: e.originX, y: e.originY)
            if !ScreenGeometry.isVisible(CGRect(origin: target, size: CGSize(width: 200, height: 100))) { target = CGPoint(x: 80, y: 80) }
            if w.setPosition(target) { recovered += 1 }
        }
        journal.clear()
        return recovered
    }
}
