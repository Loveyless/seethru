import AppKit

/// One timer and one window-list snapshot for every in-place session (instead of a timer and two list queries per
/// session, which made several transparent windows fight over the stacking order and lag).
///
/// A snapshot is the expensive part — `CGWindowListCopyWindowInfo` costs about 1.5 ms with 30 windows, so polling it at
/// 60 Hz is 9% of a core on a desktop where nothing is happening. The timer therefore runs at 60 Hz only while something
/// moves (a session reports a moved or resized window, or the mouse is down or dragging) and at 10 Hz otherwise, which is
/// 1.5%. A window an app moves by itself is noticed within 100 ms and followed at 60 Hz from then on.
@MainActor
final class StackCoordinator {
    private static let movingInterval: TimeInterval = 1.0 / 60
    /// After the last movement: still quick enough that a window an app moves by itself is followed without a visible
    /// jump, then slow enough to be almost free while the user just reads.
    private static let recentInterval: TimeInterval = 0.1
    private static let stillInterval: TimeInterval = 0.25
    private static let recentFor: TimeInterval = 5
    /// How long one movement keeps the timer fast: a drag keeps sending events, a single move does not.
    private static let movingFor: TimeInterval = 0.8

    private unowned let hub: BackdropHub
    private var sessions: [ObjectIdentifier: InPlaceSession] = [:]
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    private var mouseMonitor: Any?
    private var spaceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var movingUntil = Date.distantPast
    private var stillSince = Date()

    init(hub: BackdropHub) {
        self.hub = hub
    }

    func register(_ s: InPlaceSession) {
        sessions[ObjectIdentifier(s)] = s
        movingUntil = Date().addingTimeInterval(Self.movingFor) // let the panels settle at full rate
        stillSince = Date()
        guard timer == nil else { return }
        schedule(Self.movingInterval)
        // A click can raise a window and a drag moves one: look right away instead of at the next tick. Scrolling is in
        // the list because it changes what the window shows before any frame says so.
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown,
                                             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.movingUntil = Date().addingTimeInterval(Self.movingFor)
                    self.stillSince = Date()
                    // Scrolling or dragging is about to change what is on screen: full rate before the frames arrive.
                    self.sessions.values.forEach { $0.noteUserActivity() }
                    self.hub.noteUserActivity()
                    self.tick()
                }
            }
        }
        if mouseMonitor == nil {
            // A mask the system does not accept would silently take click tracking with it: fall back to the events
            // that were there before scrolling was added.
            let basic: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: basic) { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.hub.noteUserActivity()
                        self.tick()
                    }
                }
            }
        }
        // Re-check Space attachment immediately once macOS finishes switching Spaces (3-finger swipe / Mission Control).
        // Let `tick()` evaluate against a fresh window snapshot so outgoing windows suspend instead of flashing on the new Space.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.movingUntil = Date().addingTimeInterval(Self.movingFor)
                self.stillSince = Date()
                self.hub.noteUserActivity()
                self.tick()
            }
        }
        // Re-sync coordinates, Retina scales, and backdrop covers when external displays are attached/detached/rescaled.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.movingUntil = Date().addingTimeInterval(Self.movingFor)
                self.stillSince = Date()
                self.hub.handleScreenParametersDidChange()
                for s in Array(self.sessions.values) {
                    s.handleScreenParametersDidChange()
                }
                self.tick()
            }
        }
    }

    func unregister(_ s: InPlaceSession) {
        sessions[ObjectIdentifier(s)] = nil
        guard sessions.isEmpty else { return }
        timer?.invalidate()
        timer = nil
        timerInterval = 0
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        mouseMonitor = nil
        if let o = spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        spaceObserver = nil
        if let o = screenObserver { NotificationCenter.default.removeObserver(o) }
        screenObserver = nil
        movingUntil = .distantPast
    }

    /// One timer, re-created only when the rate changes: 60 wake-ups a second that do nothing still cost power.
    private func schedule(_ interval: TimeInterval) {
        guard interval != timerInterval else { return }
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = min(0.02, interval * 0.2) // leeway lets the system coalesce wake-ups
        RunLoop.main.add(t, forMode: .common)
        timer = t
        timerInterval = interval
    }

    private func tick() {
        guard !sessions.isEmpty else { return }
        let now = Date()
        let moving = now < movingUntil
        if moving { stillSince = now }
        let idle = now.timeIntervalSince(stillSince)
        schedule(moving ? Self.movingInterval : (idle < Self.recentFor ? Self.recentInterval : Self.stillInterval))
        let snap = WindowGeometry.snapshot()
        let ours = Set(sessions.values.flatMap(\.panelNumbers))
        for s in Array(sessions.values) where s.tick(snap, ours: ours) {
            movingUntil = now.addingTimeInterval(Self.movingFor)
            stillSince = now
        }
        hub.evaluateCaptureRates(at: now)
    }
}
