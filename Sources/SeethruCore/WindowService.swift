import AppKit
import CoreGraphics
import Darwin
import os

public protocol WindowListing: Sendable {
    /// Normal, on-screen windows, front to back.
    func snapshot() -> [WindowInfo]
    /// True while the window still exists anywhere (even when moved off-screen by a backend).
    func windowExists(_ id: WindowID) -> Bool
}

/// Caches `pid -> bundleIdentifier` so the 1 Hz window poll does not hit LaunchServices on every tick.
/// Entries are evicted automatically when apps terminate (and pruned lazily for non-GUI processes).
final class PIDBundleIDCache: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [Int32: String?]())
    private let lookup: @Sendable (Int32) -> String?
    private let observer: (any NSObjectProtocol)?

    init(
        observeTerminations: Bool = true,
        lookup: @escaping @Sendable (Int32) -> String? = { pid in
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        }
    ) {
        self.lookup = lookup
        if observeTerminations {
            let cacheLock = lock
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: nil
            ) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                cacheLock.withLock { _ = $0.removeValue(forKey: pid) }
            }
        } else {
            observer = nil
        }
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func bundleID(for pid: Int32) -> String? {
        if let cached = lock.withLock({ $0[pid] }) {
            return cached
        }
        let resolved = lookup(pid)
        lock.withLock { map in
            if map.count > 256 {
                map = map.filter { kill($0.key, 0) == 0 || errno != ESRCH }
            }
            map[pid] = resolved
        }
        return resolved
    }

    func evict(pid: Int32) {
        lock.withLock { _ = $0.removeValue(forKey: pid) }
    }
}

public struct CGWindowService: WindowListing {
    public let ownPID: Int32
    private let bundleIDCache: PIDBundleIDCache

    public init(ownPID: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.ownPID = ownPID
        self.bundleIDCache = PIDBundleIDCache()
    }

    public func snapshot() -> [WindowInfo] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let candidates = WindowFilter.filter(rows.compactMap(WindowFilter.parse), ownPID: ownPID)
        return candidates.compactMap { r in
            let bundle = bundleIDCache.bundleID(for: r.pid)
            guard !WindowFilter.isSystemBundleID(bundle) else { return nil }
            return WindowInfo(id: WindowID(pid: r.pid, number: r.number), ownerName: r.ownerName, bundleID: bundle,
                              title: r.title, bounds: r.bounds, alpha: r.alpha)
        }
    }

    public func windowExists(_ id: WindowID) -> Bool {
        // Fast O(1) lookup for windows on other Spaces or minimized; fall back to the full list before saying gone.
        let single = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id.number)) as? [[String: Any]] ?? []
        if single.contains(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id.number }) { return true }
        let rows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id.number }
    }
}
