import Foundation
import Testing
@testable import SeethruCore

@MainActor
final class FakeBackend: OpacityBackend {
    let capabilities: BackendCapabilities = [.alwaysOnTop, .clickThrough]
    let requiredPermissions: [PermissionKind] = []
    var onWindowLost: (@MainActor (WindowID, BackendError?) -> Void)?
    var applied: [WindowID: Double] = [:]
    var failWith: BackendError?
    var restoreAllCount = 0

    func setOpacity(_ window: WindowInfo, value: Double, options: WindowOptions) async throws {
        if let failWith { throw failWith }
        applied[window.id] = value
    }
    func restore(_ id: WindowID) { applied[id] = nil }
    func restoreAll() { applied.removeAll(); restoreAllCount += 1 }
}

final class FakeWindows: WindowListing, @unchecked Sendable {
    var list: [WindowInfo] = []
    /// Windows that exist on another Space or are minimized (absent from `list`, still returned by `windowExists`).
    var offScreenIDs: Set<WindowID> = []
    func snapshot() -> [WindowInfo] { list }
    func windowExists(_ id: WindowID) -> Bool { list.contains { $0.id == id } || offScreenIDs.contains(id) }
}

@MainActor
private func makeModel(
    windows: FakeWindows,
    backend: FakeBackend,
    rules: RulesFile = RulesFile(),
    rulesURL: URL? = nil,
    ruleSaveDebounce: TimeInterval = 0.05,
    permissionProvider: @escaping @Sendable () -> PermissionStatus = {
        PermissionStatus(accessibility: true, screenRecording: true)
    }
) -> AppModel {
    let url = rulesURL ?? FileManager.default.temporaryDirectory.appendingPathComponent("seethru-m-\(UUID().uuidString)/rules.json")
    let store = RulesStore(url: url)
    rules.rules.forEach(store.upsert)
    rules.excluded.forEach(store.exclude)
    let m = AppModel(windows: windows, store: store, backend: backend,
                     permissionProvider: permissionProvider, ruleSaveDebounce: ruleSaveDebounce)
    return m
}

private func win(_ n: UInt32, pid: Int32 = 5, bundle: String? = "com.test.app") -> WindowInfo {
    WindowInfo(id: WindowID(pid: pid, number: n), ownerName: "Test", bundleID: bundle, title: "w\(n)")
}

private func settle() async { try? await Task.sleep(nanoseconds: 60_000_000) }

@MainActor
@Suite struct AppModelTests {
    @Test func settingOpacityReachesTheBackendAndResetRestores() async {
        let ws = FakeWindows(); ws.list = [win(1)]
        let backend = FakeBackend()
        let m = makeModel(windows: ws, backend: backend)
        m.refresh()
        m.setOpacity(ws.list[0], 0.5)
        await settle()
        #expect(backend.applied[ws.list[0].id] == 0.5)
        #expect(m.activeCount == 1)
        m.reset(ws.list[0].id)
        #expect(backend.applied.isEmpty)
        #expect(m.activeCount == 0)
    }

    @Test func fullOpacityMeansRestoreNotManage() async {
        let ws = FakeWindows(); ws.list = [win(1)]
        let backend = FakeBackend()
        let m = makeModel(windows: ws, backend: backend)
        m.setOpacity(ws.list[0], 0.5); await settle()
        m.setOpacity(ws.list[0], 1.0); await settle()
        #expect(m.activeCount == 0)
        #expect(backend.applied.isEmpty)
    }

    @Test func rulesApplyToNewWindowsOnRefresh() async {
        let ws = FakeWindows()
        let backend = FakeBackend()
        let rules = RulesFile(rules: [AppRule(bundleID: "com.test.app", appName: "Test", opacity: 0.4)])
        let m = makeModel(windows: ws, backend: backend, rules: rules)
        ws.list = [win(1)]
        m.refresh(); await settle()
        #expect(backend.applied[ws.list[0].id] == 0.4)
        m.reset(ws.list[0].id) // user override must stick across refreshes
        m.refresh(); await settle()
        #expect(backend.applied.isEmpty)
    }

    @Test func manualResetSticksAcrossSpaceSwitch() async {
        let ws = FakeWindows()
        let backend = FakeBackend()
        let rules = RulesFile(rules: [AppRule(bundleID: "com.test.app", appName: "Test", opacity: 0.4)])
        let m = makeModel(windows: ws, backend: backend, rules: rules)
        let w = win(1)
        ws.list = [w]
        m.refresh(); await settle()
        #expect(backend.applied[w.id] == 0.4)

        // User manually resets the window, then switches to another Space and back.
        m.reset(w.id)
        ws.list = []
        ws.offScreenIDs = [w.id]
        m.refresh(); await settle()

        ws.list = [w]
        ws.offScreenIDs = []
        m.refresh(); await settle()
        #expect(backend.applied.isEmpty)
    }

    @Test func backendFailureSurfacesAnErrorAndDropsTheWindow() async {
        let ws = FakeWindows(); ws.list = [win(1)]
        let backend = FakeBackend(); backend.failWith = .captureFailed("test")
        let m = makeModel(windows: ws, backend: backend)
        m.setOpacity(ws.list[0], 0.5); await settle()
        #expect(m.lastError != nil)
        #expect(m.activeCount == 0)
    }

    @Test func managedWindowParkedOffScreenStaysListed() async {
        let ws = FakeWindows(); ws.list = [win(1)]
        let backend = FakeBackend()
        let m = makeModel(windows: ws, backend: backend)
        m.refresh()
        m.setOpacity(ws.list[0], 0.5); await settle()
        let parked = ws.list[0]
        ws.list = [] // gone from the on-screen list...
        m.refresh()
        #expect(m.activeCount == 0) // ...and really gone (windowExists == false) -> forgotten
        ws.list = [parked]
        m.setOpacity(parked, 0.5); await settle()
        #expect(m.activeCount == 1)
    }

    @Test func resetAllClearsEverything() async {
        let ws = FakeWindows(); ws.list = [win(1), win(2)]
        let backend = FakeBackend()
        let m = makeModel(windows: ws, backend: backend)
        ws.list.forEach { m.setOpacity($0, 0.5) }; await settle()
        m.resetAll()
        #expect(m.activeCount == 0)
        #expect(backend.applied.isEmpty)
    }

    @Test func rememberAndExcludeUpdateRules() {
        let ws = FakeWindows(); ws.list = [win(1)]
        let backend = FakeBackend()
        let m = makeModel(windows: ws, backend: backend)
        m.refresh()
        let g = m.groups[0]
        m.setOpacity(app: g, 0.5)
        m.remember(app: g)
        #expect(m.rule(for: g)?.opacity == 0.5)
        m.setOpacity(app: g, 0.3)
        #expect(m.rule(for: g)?.opacity == 0.3)
        m.exclude(app: g)
        #expect(m.rule(for: g) == nil)
        #expect(m.rules.isExcluded("com.test.app"))
    }

    @Test func skipsRepeatedTCCPollingOncePermissionsAreGranted() {
        final class PermProbe: @unchecked Sendable {
            var count = 0
            var status = PermissionStatus(accessibility: false, screenRecording: true)
        }
        let probe = PermProbe()
        let ws = FakeWindows()
        let backend = FakeBackend()
        let m = makeModel(windows: ws, backend: backend) {
            probe.count += 1
            return probe.status
        }

        // While a permission is missing, refresh keeps polling so onboarding updates live.
        m.refresh()
        m.refresh()
        #expect(probe.count == 2)
        #expect(!m.permissions.allGranted)

        // Once both permissions are granted, subsequent refreshes stop hitting TCC.
        probe.status = PermissionStatus(accessibility: true, screenRecording: true)
        m.refresh()
        #expect(probe.count == 3)
        #expect(m.permissions.allGranted)

        m.refresh()
        m.refresh()
        m.refresh()
        #expect(probe.count == 3)

        // Explicit refresh (e.g. popover open / app activation / wake) re-checks immediately.
        probe.status = PermissionStatus(accessibility: true, screenRecording: false)
        m.refreshPermissions()
        #expect(probe.count == 4)
        #expect(!m.permissions.screenRecording)
    }

    @Test func debouncesRuleDiskWritesDuringSliderDragAndFlushesOnShutdown() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("seethru-debounce-\(UUID().uuidString)/rules.json")
        let ws = FakeWindows(); ws.list = [win(1)]
        let backend = FakeBackend()
        let m = makeModel(windows: ws, backend: backend, rulesURL: url, ruleSaveDebounce: 0.12)
        m.refresh()
        let g = m.groups[0]

        // Remember writes immediately.
        m.setOpacity(app: g, 0.7)
        m.remember(app: g)
        #expect(FileManager.default.fileExists(atPath: url.path))

        // Remove file so we can verify continuous drags defer disk writes until debounce expires.
        try FileManager.default.removeItem(at: url)
        for step in [0.65, 0.60, 0.55, 0.50, 0.42] {
            m.setOpacity(app: g, step)
        }
        // In-memory rule reflects the latest value immediately, without hammering disk synchronously.
        #expect(m.rule(for: g)?.opacity == 0.42)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        // After the debounce interval, the final opacity is persisted once.
        try? await Task.sleep(nanoseconds: 200_000_000)
        let loaded = RulesStore(url: url)
        #expect(loaded.load() == nil)
        #expect(loaded.file.rule(for: "com.test.app")?.opacity == 0.42)

        // Shutdown flushes any still-pending debounced write synchronously before quitting.
        try FileManager.default.removeItem(at: url)
        m.setOpacity(app: g, 0.28)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        m.shutdown()
        let flushed = RulesStore(url: url)
        #expect(flushed.load() == nil)
        #expect(flushed.file.rule(for: "com.test.app")?.opacity == 0.28)
    }
}
