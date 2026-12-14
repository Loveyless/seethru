import AppKit
import Observation

/// The engine behind the menu bar UI: owns the window list, the managed opacities, rules, and the backend.
@MainActor
@Observable
public final class AppModel {
    // MARK: observable state
    public private(set) var groups: [AppGroup] = []
    /// Windows currently made see-through, with the value the user chose.
    public private(set) var opacities: [WindowID: Double] = [:]
    public private(set) var options: [WindowID: WindowOptions] = [:]
    public private(set) var permissions = PermissionStatus(accessibility: false, screenRecording: false)
    public private(set) var lastError: String?
    public private(set) var rules = RulesFile()
    public private(set) var hotKeys: [HotKeyBinding] = HotKeyBinding.defaults
    public private(set) var failedHotKeys: [HotKeyAction] = []
    public private(set) var recoveredWindows = 0

    public var activeCount: Int { opacities.count }
    public var capabilities: BackendCapabilities { backend.capabilities }
    public var missingPermissions: [PermissionKind] { backend.requiredPermissions.filter { !permissions.isGranted($0) } }
    public var hasCustomHotKeys: Bool { hotKeys != HotKeyBinding.defaults }

    // MARK: collaborators
    @ObservationIgnored private let windows: any WindowListing
    @ObservationIgnored private let store: RulesStore
    @ObservationIgnored private let backend: any OpacityBackend
    @ObservationIgnored private let hotKeyStore: HotKeyStore
    @ObservationIgnored private let hotKeyRegistrar: any HotKeyRegistering
    @ObservationIgnored private let permissionProvider: @Sendable () -> PermissionStatus
    @ObservationIgnored private var snapshot: [WindowInfo] = []
    @ObservationIgnored private var knownManaged: [WindowID: WindowInfo] = [:]
    @ObservationIgnored private var handled: Set<WindowID> = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var pendingRuleSave: Task<Void, Never>?
    @ObservationIgnored private let ruleSaveDelayNanoseconds: UInt64
    @ObservationIgnored private var hotKeysStarted = false
    @ObservationIgnored private var isRecordingHotKey = false

    public init(windows: any WindowListing = CGWindowService(),
                store: RulesStore = RulesStore(),
                backend: any OpacityBackend = MirrorBackend(),
                hotKeyStore: HotKeyStore = HotKeyStore(),
                hotKeyRegistrar: any HotKeyRegistering = HotKeyCenter.shared,
                permissionProvider: @escaping @Sendable () -> PermissionStatus = Permissions.current,
                ruleSaveDebounce: TimeInterval = 0.35) {
        self.windows = windows
        self.store = store
        self.backend = backend
        self.hotKeyStore = hotKeyStore
        self.hotKeyRegistrar = hotKeyRegistrar
        self.permissionProvider = permissionProvider
        self.ruleSaveDelayNanoseconds = UInt64(max(0, ruleSaveDebounce) * 1_000_000_000)
        self.rules = store.file
        self.hotKeys = hotKeyStore.bindings
        wire(backend)
    }

    // MARK: lifecycle

    public func start() {
        if let e = store.load() { lastError = e.localizedDescription }
        rules = store.file
        hotKeyStore.load()
        hotKeys = hotKeyStore.bindings
        recoveredWindows = MirrorBackend.recoverHiddenWindows()
        hotKeysStarted = true
        registerHotKeys()
        refreshPermissions()
        refresh()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            workspaceObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reapplyAfterWake() }
        })
        appObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        })
        appObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
    }

    /// Put every window back. Called on quit, on SIGTERM/SIGINT and from "Reset all".
    public func shutdown() {
        flushPendingRuleSave()
        timer?.invalidate()
        timer = nil
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { ws.removeObserver($0) }
        workspaceObservers.removeAll()
        appObservers.forEach { NotificationCenter.default.removeObserver($0) }
        appObservers.removeAll()
        backend.restoreAll()
        hotKeysStarted = false
        hotKeyRegistrar.unregisterAll()
    }

    // MARK: refresh

    /// Re-reads macOS TCC permission status on demand (launch, popover open, app activation, wake, permission error).
    public func refreshPermissions() {
        let next = permissionProvider()
        if next != permissions { permissions = next }
    }

    public func refresh() {
        // Avoid per-second TCC IPC once both permissions are granted; keep polling only while onboarding/missing.
        if !permissions.allGranted { refreshPermissions() }
        snapshot = windows.snapshot()
        for w in snapshot where opacities[w.id] != nil { knownManaged[w.id] = w }

        // Managed windows that left the on-screen list may just be parked off-screen or on another Space.
        let present = Set(snapshot.map(\.id))
        for id in opacities.keys where !present.contains(id) && !windows.windowExists(id) { forget(id) }
        // Keep manual resets remembered while a window is simply on another Space or minimized.
        handled = handled.filter { present.contains($0) || opacities[$0] != nil || windows.windowExists($0) }

        let hiddenManaged = opacities.keys.filter { !present.contains($0) }.compactMap { knownManaged[$0] }
        let next = WindowFilter.group(snapshot + hiddenManaged)
        if next != groups { groups = next }

        for action in RuleApplier.plan(windows: snapshot, rules: rules, handled: handled) {
            handled.insert(action.window.id)
            set(action.window, opacity: action.opacity, options: action.options)
        }
    }

    // MARK: user actions

    public func opacity(of id: WindowID) -> Double { opacities[id] ?? 1 }
    public func windowOptions(of id: WindowID) -> WindowOptions { options[id] ?? .none }
    public func rule(for group: AppGroup) -> AppRule? { rules.rule(for: group.bundleID) }
    public func isManaged(_ id: WindowID) -> Bool { opacities[id] != nil }

    public func setOpacity(_ window: WindowInfo, _ value: Double) {
        handled.insert(window.id)
        set(window, opacity: value, options: windowOptions(of: window.id))
    }

    public func setOpacity(app group: AppGroup, _ value: Double) {
        for w in group.windows { setOpacity(w, value) }
        if var rule = rule(for: group) {
            rule.opacity = OpacityStepper.clamp(value)
            updateRule(rule, debounced: true)
        }
    }

    public func setOptions(app group: AppGroup, _ new: WindowOptions) {
        for w in group.windows {
            handled.insert(w.id)
            set(w, opacity: opacity(of: w.id), options: new)
        }
        if var rule = rule(for: group) {
            rule.alwaysOnTop = new.alwaysOnTop
            rule.clickThrough = new.clickThrough
            updateRule(rule)
        }
    }

    public func reset(_ id: WindowID) {
        handled.insert(id)
        forget(id)
        backend.restore(id)
    }

    public func reset(app group: AppGroup) { group.windows.forEach { reset($0.id) } }

    public func resetAll() {
        backend.restoreAll()
        for id in opacities.keys { handled.insert(id) }
        opacities.removeAll()
        options.removeAll()
        knownManaged.removeAll()
        lastError = nil
    }

    public func clearError() { lastError = nil }

    // MARK: rules

    public func remember(app group: AppGroup) {
        guard let bundleID = group.bundleID else { return }
        let value = group.windows.map { opacity(of: $0.id) }.min() ?? 1
        let o = group.windows.first.map { windowOptions(of: $0.id) } ?? .none
        updateRule(AppRule(bundleID: bundleID, appName: group.name, opacity: value, alwaysOnTop: o.alwaysOnTop, clickThrough: o.clickThrough))
    }

    public func forgetRule(bundleID: String) {
        store.removeRule(bundleID: bundleID)
        commitRules()
    }

    public func exclude(app group: AppGroup) {
        guard let bundleID = group.bundleID else { return }
        reset(app: group)
        store.exclude(ExcludedApp(bundleID: bundleID, appName: group.name))
        commitRules()
    }

    public func include(bundleID: String) {
        store.include(bundleID: bundleID)
        commitRules()
    }

    /// Updates a saved rule directly from Settings (debounced during opacity scrubbing, immediate for toggles).
    public func updateRememberedRule(_ rule: AppRule, debounced: Bool = false) {
        var clamped = rule
        clamped.opacity = OpacityStepper.clamp(rule.opacity)
        updateRule(clamped, debounced: debounced)
    }

    // MARK: hotkeys

    public func hotKey(for action: HotKeyAction) -> HotKeyBinding {
        hotKeys.first { $0.action == action } ?? HotKeyBinding.defaultBinding(for: action)
    }

    public func isDefaultHotKey(_ action: HotKeyAction) -> Bool {
        hotKey(for: action) == HotKeyBinding.defaultBinding(for: action)
    }

    /// Temporarily pauses global Carbon hotkeys while the Settings shortcut recorder listens for a keypress.
    public func setHotKeyRecording(_ recording: Bool) {
        isRecordingHotKey = recording
        if recording {
            hotKeyRegistrar.unregisterAll()
        } else if hotKeysStarted {
            registerHotKeys()
        }
    }

    @discardableResult
    public func setHotKey(action: HotKeyAction, keyCode: UInt32, modifiers: UInt32) -> HotKeyValidationError? {
        let candidate = HotKeyBinding(
            action: action,
            keyCode: keyCode,
            modifiers: modifiers,
            display: HotKeyBinding.formatDisplay(keyCode: keyCode, modifiers: modifiers)
        )
        do {
            try hotKeyStore.set(candidate)
            hotKeys = hotKeyStore.bindings
            if hotKeysStarted && !isRecordingHotKey { registerHotKeys() }
            return nil
        } catch let validation as HotKeyValidationError {
            return validation
        } catch {
            lastError = "Could not save shortcuts: \(error.localizedDescription)"
            return nil
        }
    }

    public func resetHotKey(_ action: HotKeyAction) {
        do { try hotKeyStore.reset(action) } catch { lastError = "Could not save shortcuts: \(error.localizedDescription)" }
        hotKeys = hotKeyStore.bindings
        if hotKeysStarted && !isRecordingHotKey { registerHotKeys() }
    }

    public func resetAllHotKeys() {
        do { try hotKeyStore.resetAll() } catch { lastError = "Could not save shortcuts: \(error.localizedDescription)" }
        hotKeys = hotKeyStore.bindings
        if hotKeysStarted && !isRecordingHotKey { registerHotKeys() }
    }

    private func registerHotKeys() {
        let effective = HotKeyBinding.effectiveBindings(from: hotKeys)
        failedHotKeys = hotKeyRegistrar.register(effective) { [weak self] in self?.handle($0) }
    }

    private func updateRule(_ rule: AppRule, debounced: Bool = false) {
        store.upsert(rule)
        rules = store.file
        if debounced {
            scheduleRuleSave()
        } else {
            commitRules()
        }
    }

    private func scheduleRuleSave() {
        pendingRuleSave?.cancel()
        let delay = ruleSaveDelayNanoseconds
        pendingRuleSave = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let self else { return }
            self.pendingRuleSave = nil
            self.writeRulesToDisk()
        }
    }

    private func flushPendingRuleSave() {
        guard let pending = pendingRuleSave else { return }
        pending.cancel()
        pendingRuleSave = nil
        writeRulesToDisk()
    }

    private func commitRules() {
        pendingRuleSave?.cancel()
        pendingRuleSave = nil
        writeRulesToDisk()
        rules = store.file
    }

    private func writeRulesToDisk() {
        do { try store.save() } catch { lastError = "Could not save rules: \(error.localizedDescription)" }
    }

    // MARK: hotkeys

    public func handle(_ action: HotKeyAction) {
        switch action {
        case .moreOpaque, .moreTransparent, .reset:
            snapshot = windows.snapshot()
            guard let target = frontmostWindow() else { return }
            switch action {
            case .reset: reset(target.id)
            case .moreOpaque:
                guard isManaged(target.id) else { return }
                finishStep(target, OpacityStepper.step(opacity(of: target.id), .moreOpaque))
            default:
                finishStep(target, OpacityStepper.step(opacity(of: target.id), .moreTransparent))
            }
        }
    }

    private func finishStep(_ w: WindowInfo, _ value: Double) {
        if value >= 0.999 { reset(w.id) } else { setOpacity(w, value) }
    }

    /// Top-most normal window of the frontmost app. Falls back to a managed window of that app, because a
    /// mirrored original is parked off-screen and may not be in the on-screen list.
    func frontmostWindow() -> WindowInfo? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        return WindowFilter.frontmostWindow(of: pid, in: snapshot)
            ?? opacities.keys.first { $0.pid == pid }.flatMap { knownManaged[$0] }
    }

    // MARK: internals

    private func info(for id: WindowID) -> WindowInfo? {
        snapshot.first { $0.id == id } ?? knownManaged[id]
    }

    private func set(_ w: WindowInfo, opacity value: Double, options new: WindowOptions) {
        let v = OpacityStepper.clamp(value)
        if v >= 0.999 && new == .none {
            forget(w.id)
            backend.restore(w.id)
            return
        }
        opacities[w.id] = v
        options[w.id] = new
        knownManaged[w.id] = w
        apply(w)
    }

    private func apply(_ w: WindowInfo) {
        guard let value = opacities[w.id] else { return }
        let opts = options[w.id] ?? .none
        Task { @MainActor in
            do {
                try await backend.setOpacity(w, value: value, options: opts)
                if opacities[w.id] == nil { backend.restore(w.id) } // reset while the backend was still starting
                else { lastError = nil }
            } catch {
                forget(w.id)
                backend.restore(w.id)
                if case .permissionMissing = error as? BackendError { refreshPermissions() }
                lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func forget(_ id: WindowID) {
        opacities[id] = nil
        options[id] = nil
        knownManaged[id] = nil
    }

    private func wire(_ b: any OpacityBackend) {
        b.onWindowLost = { [weak self] id, error in
            guard let self else { return }
            self.forget(id)
            if case .permissionMissing = error { self.refreshPermissions() }
            if let error { self.lastError = error.errorDescription }
        }
    }

    private func reapplyAfterWake() {
        refreshPermissions()
        let infos = opacities.keys.compactMap { info(for: $0) }
        backend.restoreAll()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            infos.forEach { self.apply($0) }
        }
    }
}
