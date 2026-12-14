@preconcurrency import ScreenCaptureKit
import AppKit
import os

/// Default mode. The original window stays exactly where it is and keeps getting real clicks, scrolls and typing.
/// Two click-through panels sit above it:
///   1. backdrop: what the screen shows without this window (BackdropCover, fed by the shared display capture)
///   2. overlay: a live copy of the window at alpha < 1
/// Result: alpha * window + (1 - alpha) * backdrop, which is what a see-through window looks like.
///
/// The panels use the floating window level, so they stay above the original no matter what the app does to its own
/// stacking (a click raises the window, which used to make the transparency vanish for a moment). Windows that are
/// really above the original (another app's window, a popup) are cut out of the panels with a mask, so they show as usual.
/// No Accessibility permission, nothing is moved, nothing needs restoring if Seethru dies.
/// While the window is not on screen (minimized, other Space, hidden app) every capture of it is stopped.
@MainActor
final class InPlaceSession: OverlaySession {
    let isParked = false
    let window: WindowInfo
    private var alpha: Double
    var onEnded: (@MainActor (WindowID, BackendError?) -> Void)?

    private let hub: BackdropHub
    private let coordinator: StackCoordinator
    private var overlay: NSPanel!
    private var overlayView: NSView!
    private let sink = FrameSink()
    private var stream: SCStream?
    private var covers: [BackdropCover] = []
    private var frame = CGRect.zero
    private var shown = false
    private var suspended = false
    private var transitioning = false
    private var resuming = false
    private var ended = false
    private var nextResumeAttempt = Date.distantPast
    private var rebuilding = false
    private var rebuildAgain = false
    private var syncing = false
    private var syncAgain = false
    private var configuring = false
    private var configAgain = false
    private var lastAlphaUpdate = Date.distantPast
    private var lastHoles: [CGRect]?
    private var streamFailures: [Date] = []
    private var watchdog = CaptureWatchdog()
    /// The panels are hidden because the last frames carried no window content at all; the real window shows instead
    /// of a hole through to the backdrop.
    private var emptyCapture = false
    private var emptyFrames = 0
    /// When the frames first had no window content, so a capture that never recovers is rebuilt again instead of
    /// leaving the window looking opaque forever.
    private var emptySince: Date?
    /// Rebuilds that could not start a capture at all. Ends the session only after a few, so a transient failure
    /// (a Space switch, a display change) does not throw the transparency away.
    private var captureFailures = 0
    private var lastCaptureCheck = Date.distantPast
    private var lastExistenceCheck = Date.distantPast
    /// Which display the panels are on, so a move to a screen with another scale re-sizes the capture. Compared by
    /// display ID: `NSScreen` objects are not guaranteed to be the same instance from one call to the next.
    private var lastDisplayID: CGDirectDisplayID?
    /// The window capture runs at 60 fps while the window draws and at 10 fps once it has been still for a while:
    /// ScreenCaptureKit keeps sending frames for a window that has not changed, and each one costs a layer assignment
    /// and a composite. Any change, or any input from the user, puts it back to full rate.
    private var rate = CaptureRateController()
    private let log = Logger(subsystem: "io.github.seethru", category: "session")

    init(window: WindowInfo, alpha: Double, hub: BackdropHub, coordinator: StackCoordinator) {
        self.window = window
        self.alpha = alpha
        self.hub = hub
        self.coordinator = coordinator
    }

    /// Window numbers of this session's panels (the coordinator uses them to tell our windows from other apps').
    var panelNumbers: [UInt32] {
        ([overlay?.windowNumber] + covers.map { Optional($0.windowNumber) }).compactMap { $0 }.map { UInt32($0) }
    }

    // MARK: lifecycle

    func start() async throws {
        guard CGPreflightScreenCaptureAccess() else { throw BackendError.permissionMissing(.screenRecording) }
        guard let state = WindowGeometry.state(of: window.id.number) else { throw BackendError.windowNotFound }
        frame = state.bounds
        buildOverlay()
        sink.onStop = { [weak self] error in
            Task { @MainActor in await self?.streamDied(error) }
        }
        sink.view = overlayView
        do { try await startWindowStream() } catch {
            teardown()
            throw error
        }

        await rebuildCovers()
        // Show the overlay only once both layers have pixels, so the window never flashes double.
        for _ in 0..<40 where !(sink.frameCount > 0 && covers.allSatisfy(\.hasFrames)) { try? await Task.sleep(nanoseconds: 25_000_000) }
        guard sink.frameCount > 0 else { stop(); throw BackendError.captureFailed("no frames received") }
        showGroup()
        coordinator.register(self)
    }

    func update(alpha: Double, options: WindowOptions) {
        let now = Date()
        let delta = abs(alpha - self.alpha)
        // Animate discrete jumps (hotkeys / presets), but track continuous scrubber drags immediately without lag.
        let animate = delta >= 0.08 && now.timeIntervalSince(lastAlphaUpdate) > 0.08
        lastAlphaUpdate = now
        self.alpha = alpha
        guard let overlay else { return }
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                overlay.animator().alphaValue = alpha
            }
        } else {
            overlay.alphaValue = alpha
        }
    }

    func stop() {
        guard !ended else { return }
        ended = true
        coordinator.unregister(self)
        if let s = stream { Task { try? await s.stopCapture() } }
        stream = nil
        covers.forEach { $0.stop() }
        covers.removeAll()
        teardown()
    }

    private func end(_ error: BackendError?) {
        guard !ended else { return }
        log.notice("session ended: \(error?.localizedDescription ?? "the window is gone", privacy: .public)")
        stop()
        onEnded?(window.id, error)
    }

    // MARK: per-frame work (called by the coordinator)

    /// Returns true when the window moved or resized, so the coordinator can keep polling at full rate for a moment.
    func tick(_ snap: WindowGeometry.Snapshot, ours: Set<UInt32>) -> Bool {
        guard !ended, !transitioning else { return false }
        let now = Date()
        let screens = ScreenGeometry.cgScreenFrames()
        guard let i = snap.index[window.id.number],
              SpacePanelPolicy.isWindowOnScreen(bounds: snap.entries[i].bounds, screens: screens) else {
            // Not on screen (minimized, hidden app, another Space, mid-swipe off-screen, or closed). The full-list
            // lookup is slower, so while suspended it runs about once a second.
            if !suspended {
                if WindowGeometry.state(of: window.id.number) == nil { end(nil) } else { Task { await suspend() } }
            } else if now.timeIntervalSince(lastExistenceCheck) > 1 {
                lastExistenceCheck = now
                if WindowGeometry.state(of: window.id.number) == nil { end(nil) }
            }
            return false
        }
        let entry = snap.entries[i]
        if suspended {
            frame = entry.bounds
            Task { await resume() }
            return false
        }
        var moved = false
        if entry.bounds != frame {
            let resized = entry.bounds.size != frame.size
            let otherScreen = overlay.screen?.displayID != lastDisplayID
            frame = entry.bounds
            overlay.setFrame(ScreenGeometry.appKitFrame(fromCG: frame), display: false)
            overlayView.frame = NSRect(origin: .zero, size: frame.size)
            lastHoles = nil
            // The capture is sized in pixels, so moving a window does not need a new stream configuration — only a
            // resize does, or a move to a screen with another scale. Reconfiguring on every drag frame is expensive.
            if resized || otherScreen { scheduleWindowConfig() }
            scheduleSync()
            moved = true
        }
        lastDisplayID = overlay.screen?.displayID
        updateHoles(snap, index: i, ours: ours)
        if shown {
            if SpacePanelPolicy.needsReattach(
                shown: shown,
                overlayVisible: overlay.isVisible,
                overlayOnActiveSpace: overlay.isOnActiveSpace,
                covers: covers.map { ($0.isVisible, $0.isOnActiveSpace) }
            ) {
                log.notice("panels left the active Space or hid; reattaching to active Space")
                reattachGroup()
                Task { await hub.refreshFilters() }
            } else if SpacePanelPolicy.coversNeedSync(
                shown: shown,
                coverCount: covers.count,
                visibleRectCount: BackdropCover.visibleRects(origin: frame.origin, size: frame.size).count
            ) {
                scheduleSync()
            }
        }
        if !shown, !emptyCapture { // hidden without a reason: the transparency would silently look like none
            log.notice("panels were hidden with nothing to explain it; putting them back")
            panelsBack()
        }
        if now.timeIntervalSince(lastCaptureCheck) >= 0.25 {
            lastCaptureCheck = now
            checkCapture()
            updateCaptureRate(now)
        }
        return moved
    }

    /// Re-aligns AppKit coordinates, capture pixel scale, and backdrop covers when displays are plugged, unplugged,
    /// rearranged, or rescaled (a primary display height change shifts AppKit Y even if CG bounds stay identical).
    func handleScreenParametersDidChange() {
        guard !ended, !suspended, !transitioning, let overlay else { return }
        let screens = ScreenGeometry.cgScreenFrames()
        if let latest = WindowGeometry.state(of: window.id.number) {
            guard latest.onScreen, SpacePanelPolicy.isWindowOnScreen(bounds: latest.bounds, screens: screens) else {
                Task { await suspend() }
                return
            }
            frame = latest.bounds
        }
        overlay.setFrame(ScreenGeometry.appKitFrame(fromCG: frame), display: false)
        overlayView.frame = NSRect(origin: .zero, size: frame.size)
        lastDisplayID = overlay.screen?.displayID
        lastHoles = nil
        rate.wake(at: Date())
        scheduleWindowConfig()
        Task { @MainActor [weak self] in
            guard let self, !self.ended, !self.suspended else { return }
            await self.rebuildCovers()
            if self.shown, !self.ended, !self.suspended { self.showGroup() }
        }
    }

    /// The user did something (click, drag, scroll): whatever they are about to see has to be at full rate now, not
    /// after the next sample notices the window changing.
    func noteUserActivity() {
        guard rate.wake(at: Date()) else { return }
        scheduleWindowConfig()
        log.debug("input; capture rate back to 60 fps")
    }

    private func updateCaptureRate(_ now: Date) {
        guard rate.evaluate(lastChange: sink.frameChangedAt, at: now) else { return }
        log.debug("window capture rate -> \(self.rate.fps) fps")
        scheduleWindowConfig()
    }

    /// Windows stacked above the original must stay visible, so cut them out of the panels.
    private func updateHoles(_ snap: WindowGeometry.Snapshot, index: Int, ours: Set<UInt32>) {
        var holes: [CGRect] = []
        for e in snap.entries[0..<index] {
            // Floating level is 3: anything above that already sits above our panels by itself.
            guard e.layer <= 3, e.alpha > 0.01, !ours.contains(e.number), e.bounds.intersects(frame) else { continue }
            // Tiny windows of the app itself are its own chrome (e.g. the traffic lights), not something to cut out.
            if e.pid == window.id.pid, e.bounds.width * e.bounds.height < 4000 || e.bounds.height < 30 { continue }
            holes.append(e.bounds.intersection(frame))
        }
        guard holes != lastHoles else { return }
        lastHoles = holes
        HoleMask.apply(to: overlayView.layer, rect: frame, holes: holes)
        covers.forEach { $0.setHoles(holes) }
    }

    // MARK: capture health

    /// See `CaptureWatchdog`. Frames that no longer contain the window are what a user experiences as a window that
    /// went blank or white until "Reset all" and setting the opacity again — so do the same thing automatically:
    /// unocclude the window (which is also what makes an app that stopped drawing repaint), rebuild the capture, and
    /// put the panels back as soon as frames show anything at all. A window that really is one colour keeps its
    /// panels: the watchdog accepts the flat frame after the first rebuild and stays quiet until content appears.
    /// A frame with no window content anywhere is never drawn — the panels step aside and the real window shows.
    private func checkCapture() {
        guard !ended, !suspended, !transitioning else { return }
        let now = Date()
        let blank: Bool
        switch sink.frameVerdict {
        case .empty:
            // No window content anywhere in the frame. Never draw that — it would be a hole through to the backdrop —
            // and treat it like a flat frame, because a capture that needs rebuilding is what usually causes it.
            emptyFrames += 1
            if emptySince == nil { emptySince = now }
            if emptyFrames >= 3, !emptyCapture { // three samples, so one empty frame at stream start cannot hide it
                emptyCapture = true
                hideGroup()
                log.notice("no window content in the capture; panels hidden")
            }
            // A capture that keeps coming back empty would leave the window looking opaque for good, because the
            // watchdog accepts a state it cannot improve. Try again from scratch every few seconds instead.
            if let since = emptySince, now.timeIntervalSince(since) > 8 {
                emptySince = now
                log.notice("still no window content after 8s; rebuilding the capture again")
                watchdog.reset()
                Task { await rebuildCapture() }
            }
            blank = true
        case .flat:
            // A frame that reached us at all and has an opaque colour: the window is drawing, even if only one colour.
            // Whatever the panels were waiting for, they can go back.
            emptyFrames = 0
            emptySince = nil
            if emptyCapture { panelsBack() }
            blank = true
        case .content:
            emptyFrames = 0
            emptySince = nil
            if emptyCapture { panelsBack() }
            blank = false
        case .unknown:
            // Unreadable is not the same as blank: leave DRM and the like alone.
            emptyFrames = 0
            emptySince = nil
            blank = false
        case nil:
            emptyFrames = 0
            blank = sink.frameCount == 0 // nothing arrived at all is just as unusable
        }
        switch watchdog.observe(flat: blank, at: now) {
        case .recover: Task { await rebuildCapture() }
        case .idle: break
        }
    }

    private func panelsBack() {
        if emptyCapture { log.notice("panels back: the capture has content again") }
        emptyCapture = false
        emptySince = nil
        lastHoles = nil // the panels are new to the screen again: let the next tick reapply the holes
        showGroup()
    }

    /// The steps a manual reset takes: unocclude the window, stop the stream, take a fresh shareable window, start
    /// again, wait for a frame that actually contains the window, and put the panels back when there is one.
    private func rebuildCapture() async {
        guard !ended, !suspended, !transitioning else { return }
        transitioning = true
        defer { transitioning = false }
        log.notice("rebuilding the window capture")
        hideGroup()
        if let s = stream { try? await s.stopCapture() }
        stream = nil
        sink.clear()
        emptyFrames = 0
        // The window is on screen again now; give whatever draws it a moment to notice before capturing again.
        try? await Task.sleep(nanoseconds: 150_000_000)

        var restarted = false
        for _ in 0..<10 where !ended && !restarted {
            do { try await startWindowStream(); restarted = true }
            catch { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        guard restarted, !ended else {
            guard !ended else { return }
            // Do not throw the transparency away for one failed restart: leave the panels off (the window looks
            // normal), let the watchdog ask again, and give up only when this keeps happening.
            captureFailures += 1
            log.error("could not start the capture again (attempt \(self.captureFailures))")
            emptyCapture = true
            emptySince = Date()
            watchdog.reset()
            if captureFailures >= 4 { end(.captureFailed("the window could not be captured again")) }
            return
        }
        captureFailures = 0
        for _ in 0..<80 where !ended && sink.frameVerdict != .content {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        guard !ended else { return }
        let verdict = sink.frameVerdict
        if verdict == nil || verdict == .empty {
            // The new capture shows no window at all, so there is nothing to put on screen: keep the panels out of the
            // way and let the real window show. Counts as a failed rebuild, so the budget allows another try.
            log.notice("rebuilt capture has no window content either")
            watchdog.recoveryFinished(stillFlat: false)
            emptyCapture = true
            emptySince = Date()
            return
        }
        // One flat colour is what a blank page looks like: accept it and stop rebuilding. A frame with content means
        // the rebuild did its job.
        watchdog.recoveryFinished(stillFlat: verdict == .flat)
        panelsBack()
    }

    // MARK: suspend / resume / recovery

    private func suspend() async {
        guard !suspended, !transitioning, !ended else { return }
        log.notice("window is not on screen; captures stopped")
        transitioning = true
        suspended = true
        hideGroup()
        if let s = stream { try? await s.stopCapture() }
        stream = nil
        sink.clear()
        covers.forEach { $0.stop() }
        covers.removeAll()
        watchdog.reset()
        emptyCapture = false
        emptyFrames = 0
        emptySince = nil
        transitioning = false
    }

    /// ScreenCaptureKit may not know a window yet in the first moments after it reappears, so retry for a while.
    /// If it still fails, stay suspended and try again later; the session ends only when the window is really gone.
    private func resume() async {
        guard suspended, !transitioning, !ended, Date() >= nextResumeAttempt else { return }
        transitioning = true
        resuming = true
        defer {
            transitioning = false
            resuming = false
        }
        overlay.setFrame(ScreenGeometry.appKitFrame(fromCG: frame), display: false)
        overlayView.frame = NSRect(origin: .zero, size: frame.size)
        var started = false
        for _ in 0..<15 where !started && !ended {
            do { try await startWindowStream(); started = true } catch { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        guard started, !ended else {
            nextResumeAttempt = Date().addingTimeInterval(1)
            log.error("window is on screen again but cannot be captured yet")
            return
        }
        // Re-check bounds after stream startup: during a Space swipe the window may have settled to its real position
        // or the user may have cancelled the swipe and left it off-screen.
        let screens = ScreenGeometry.cgScreenFrames()
        guard let latest = WindowGeometry.state(of: window.id.number),
              latest.onScreen,
              SpacePanelPolicy.isWindowOnScreen(bounds: latest.bounds, screens: screens) else {
            if let s = stream { try? await s.stopCapture() }
            stream = nil
            sink.clear()
            return
        }
        if latest.bounds != frame {
            let resized = latest.bounds.size != frame.size
            frame = latest.bounds
            overlay.setFrame(ScreenGeometry.appKitFrame(fromCG: frame), display: false)
            overlayView.frame = NSRect(origin: .zero, size: frame.size)
            if resized { try? await stream?.updateConfiguration(windowConfiguration()) }
        }
        await rebuildCovers()
        guard !ended else { return }
        for _ in 0..<20 where !(sink.frameCount > 0 && covers.allSatisfy(\.hasFrames)) { try? await Task.sleep(nanoseconds: 25_000_000) }
        guard !ended else { return }
        suspended = false
        watchdog.reset()
        captureFailures = 0
        panelsBack()
        log.notice("window is back on screen; captures running again")
    }

    /// The capture stopped on its own (display change, sleep, window server reset). Restart it instead of giving up,
    /// and give up only if it keeps dying.
    private func streamDied(_ error: Error?) async {
        guard !ended, !suspended, !transitioning else { return }
        let now = Date()
        streamFailures = streamFailures.filter { now.timeIntervalSince($0) < 60 } + [now]
        log.error("capture stopped on its own: \(error?.localizedDescription ?? "no error", privacy: .public)")
        if streamFailures.count > 6 {
            end(.captureFailed(error?.localizedDescription ?? "capture keeps stopping"))
            return
        }
        stream = nil
        await suspend()
        nextResumeAttempt = Date().addingTimeInterval(0.5)
    }

    // MARK: layers

    private func startWindowStream() async throws {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
        catch { throw BackendError.captureFailed(error.localizedDescription) }
        guard let scw = content.windows.first(where: { $0.windowID == window.id.number }) else { throw BackendError.windowNotFound }
        sink.clear()
        rate.reset(at: Date())
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: scw),
                         configuration: windowConfiguration(), delegate: sink)
        sink.expect(s)
        do {
            try s.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "seethru.capture", qos: .userInteractive))
            try await s.startCapture()
        } catch { throw BackendError.captureFailed(error.localizedDescription) }
        guard !ended else {
            // The session was stopped while the stream was starting up: nothing else would ever stop it.
            try? await s.stopCapture()
            sink.clear()
            throw BackendError.captureFailed("the window is no longer transparent")
        }
        stream = s
    }

    /// Keep one backdrop per screen the window touches.
    private func rebuildCovers() async {
        if rebuilding { rebuildAgain = true; return }
        rebuilding = true
        defer { rebuilding = false }
        repeat {
            rebuildAgain = false
            covers.forEach { $0.stop() }
            covers.removeAll()
            guard !ended, (!suspended || resuming) else { return }
            var built: [BackdropCover] = []
            for rect in BackdropCover.visibleRects(origin: frame.origin, size: frame.size) {
                let c = BackdropCover(rect: rect, originalID: window.id.number, hub: hub, floating: true)
                do {
                    try await c.start()
                    guard !ended, (!suspended || resuming) else {
                        c.stop()
                        built.forEach { $0.stop() }
                        return
                    }
                    built.append(c)
                } catch {
                    c.stop()
                }
            }
            guard !ended, (!suspended || resuming) else {
                built.forEach { $0.stop() }
                return
            }
            covers = built
            lastHoles = nil
        } while rebuildAgain && !ended && (!suspended || resuming)
    }

    /// Coalesces backdrop updates while the window is being dragged or resized.
    private func scheduleSync() {
        if syncing { syncAgain = true; return }
        syncing = true
        Task { @MainActor in
            repeat {
                syncAgain = false
                await syncCovers()
            } while syncAgain && !ended && !suspended
            syncing = false
        }
    }

    private func syncCovers() async {
        guard !ended, !suspended, !transitioning else { return }
        let rects = BackdropCover.visibleRects(origin: frame.origin, size: frame.size)
        var ok = rects.count == covers.count
        if ok { for (c, r) in zip(covers, rects) where !(await c.update(rect: r)) { ok = false } }
        guard !ended, !suspended, !transitioning else { return }
        if !ok {
            await rebuildCovers()
            if shown, !ended, !suspended { showGroup() }
        }
        lastHoles = nil
    }

    /// Same for the window capture's size.
    private func scheduleWindowConfig() {
        if configuring { configAgain = true; return }
        configuring = true
        Task { @MainActor in
            repeat {
                configAgain = false
                guard !ended, !suspended else { break }
                try? await stream?.updateConfiguration(windowConfiguration())
            } while configAgain && !ended && !suspended
            configuring = false
        }
    }

    /// Orders the panels in: backdrops first, overlay on top (both at the floating level).
    private func showGroup() {
        guard !ended, let overlay else { return }
        shown = true
        overlay.alphaValue = alpha
        covers.forEach { $0.setVisible(true) }
        if !overlay.isOnActiveSpace { overlay.orderOut(nil) }
        overlay.orderFrontRegardless()
    }

    /// Forces both backdrop and overlay panels off their previous Space and back onto the currently active Space.
    private func reattachGroup() {
        guard !ended, !suspended, let overlay else { return }
        shown = true
        overlay.alphaValue = alpha
        covers.forEach { $0.reattachToActiveSpace() }
        overlay.orderOut(nil)
        overlay.orderFrontRegardless()
        lastHoles = nil
    }

    private func hideGroup() {
        shown = false
        covers.forEach { $0.setVisible(false) }
        overlay?.orderOut(nil)
    }

    private func buildOverlay() {
        let p = NSPanel(contentRect: ScreenGeometry.appKitFrame(fromCG: frame), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true // real input goes to the original underneath
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.canHide = false
        p.level = .floating
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        p.alphaValue = alpha
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
        v.wantsLayer = true
        v.layer?.contentsGravity = .resize
        p.contentView = v
        overlay = p
        overlayView = v
    }

    private func teardown() {
        sink.view = nil
        overlay?.orderOut(nil)
        overlay?.close()
        overlay = nil
        overlayView = nil
    }

    private func windowConfiguration() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        let scale = overlay?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        c.width = max(1, Int(frame.width * scale))
        c.height = max(1, Int(frame.height * scale))
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.showsCursor = false
        c.queueDepth = 3
        // A still window does not need 60 frames a second; see `CaptureRateController`.
        c.minimumFrameInterval = CMTime(value: 1, timescale: rate.fps)
        c.ignoreShadowsSingleWindow = true
        // Alpha is pinned rather than left to defaults, so no OS-side change can start backing the parts of a window
        // that have not drawn with white and turn a repaint into a white block.
        StreamDefaults.keepAlpha(c)
        // The overlay is exactly the window's frame: stretch into it instead of letterboxing a mismatched aspect.
        c.preservesAspectRatio = false
        c.scalesToFit = true
        return c
    }
}
