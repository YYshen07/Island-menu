import AppKit

/// Measures the system island as it is right now. macOS has no API for it, but the island's
/// window (owned by MenuBarAgent, covering the whole screen) only takes part in window hit tests
/// inside the island's current shape, so asking which window is under a point finds its edges.
@MainActor
enum IslandProbe {
    private static let owner = "com.apple.MenuBarAgent"
    /// The island is never wider than twice this.
    private static let reach: CGFloat = 220
    private static let precision: CGFloat = 0.5
    private static var windows: Set<Int> = []
    private static var ownerPIDs: Set<Int> = []

    /// Drops cached MenuBarAgent window numbers (called after MenuBarAgent restarts).
    static func invalidate() {
        windows.removeAll()
        ownerPIDs.removeAll()
    }

    /// Whether the system island covers `point` (screen coordinates, origin bottom-left). Nil when
    /// the island's window cannot be found at all.
    static func contains(_ point: NSPoint) -> Bool? {
        if windows.isEmpty || currentOwnerPIDs() != ownerPIDs { findWindows() }
        guard !windows.isEmpty else { return nil }
        return windows.contains(NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0))
    }

    /// Left and right edge of the island on the row through `centre`, which has to lie inside it.
    static func extent(around centre: NSPoint) -> ClosedRange<CGFloat>? {
        // The window is recreated when MenuBarAgent restarts; look it up again before giving up.
        if contains(centre) != true { findWindows() }
        guard contains(centre) == true,
              let left = edge(from: centre.x, to: centre.x - reach, y: centre.y),
              let right = edge(from: centre.x, to: centre.x + reach, y: centre.y) else { return nil }
        return left...right
    }

    /// Bisects between a point inside the island and one outside it.
    private static func edge(from inside: CGFloat, to outside: CGFloat, y: CGFloat) -> CGFloat? {
        guard contains(NSPoint(x: outside, y: y)) == false else { return nil }
        var inside = inside, outside = outside
        while abs(outside - inside) > precision {
            let middle = (inside + outside) / 2
            if contains(NSPoint(x: middle, y: y)) == true { inside = middle } else { outside = middle }
        }
        return outside
    }

    private static func currentOwnerPIDs() -> Set<Int> {
        Set(NSRunningApplication.runningApplications(withBundleIdentifier: owner).map { Int($0.processIdentifier) })
    }

    private static func findWindows() {
        let pids = currentOwnerPIDs()
        ownerPIDs = pids
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        windows = Set(list.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? Int, pids.contains(pid) else { return nil }
            return window[kCGWindowNumber as String] as? Int
        })
    }
}
