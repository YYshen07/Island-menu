import AppKit
import Foundation
import os

/// Handles scoped file access for the two system preference locations modified by
/// `PrivacyIndicatorBlocker`, avoiding Full Disk Access via one-click Open panels.
enum PrivacyFileAccess {
    enum Location: String, CaseIterable {
        case universalAccess
        case controlCenter

        var url: URL {
            let home = FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .universalAccess:
                return home.appendingPathComponent("Library/Preferences/com.apple.universalaccess.plist", isDirectory: false)
            case .controlCenter:
                return home.appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter/Library/Preferences", isDirectory: true)
            }
        }

        fileprivate var bookmarkKey: String { "privacyAccessBookmark.\(rawValue)" }
    }

    private static let probeKey = "IslandMenuPrivacyAccessCheck"
    private static let writeCache = OSAllocatedUnfairLock<(writable: Bool, checked: Date)?>(initialState: nil)

    nonisolated static var controlCenterPlistURL: URL {
        Location.controlCenter.url.appendingPathComponent("group.com.apple.controlcenter.plist")
    }

    nonisolated static var controlCenterDomainPath: String {
        Location.controlCenter.url.appendingPathComponent("group.com.apple.controlcenter").path
    }

    /// True if this process can read the Control Center preferences container.
    nonisolated static func controlCenterReadable() -> Bool {
        let fm = FileManager.default
        if fm.isReadableFile(atPath: controlCenterPlistURL.path) { return true }
        return (try? fm.contentsOfDirectory(atPath: Location.controlCenter.url.path)) != nil
    }

    /// Probes write access to `com.apple.universalaccess`, cached briefly to avoid spawning subprocesses.
    nonisolated static func universalAccessWritable(maxAge: TimeInterval = 30) -> Bool {
        if let cached = writeCache.withLock({ $0 }), Date().timeIntervalSince(cached.checked) < maxAge {
            return cached.writable
        }
        let ok = runDefaults(["write", "com.apple.universalaccess", probeKey, "-bool", "true"])
        if ok { _ = runDefaults(["delete", "com.apple.universalaccess", probeKey]) }
        writeCache.withLock { $0 = (ok, Date()) }
        return ok
    }

    nonisolated static func invalidateCache() {
        writeCache.withLock { $0 = nil }
    }

    /// Re-applies security-scoped bookmarks saved from earlier Open panel grants.
    static func restoreBookmarks() {
        for location in Location.allCases {
            guard let data = UserDefaults.standard.data(forKey: location.bookmarkKey) else { continue }
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                bookmarkDataIsStale: &stale
            ) else { continue }
            _ = url.startAccessingSecurityScopedResource()
            if stale, let fresh = try? url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                UserDefaults.standard.set(fresh, forKey: location.bookmarkKey)
            }
        }
    }

    /// Prompts for each missing location one Open panel at a time; returns false if cancelled.
    @MainActor
    @discardableResult
    static func request(_ locations: [Location]) -> Bool {
        for location in locations {
            guard requestSingle(location) else { return false }
        }
        invalidateCache()
        return true
    }

    @MainActor
    private static func requestSingle(_ location: Location) -> Bool {
        let target = location.url.standardizedFileURL
        NSApp.activate(ignoringOtherApps: true)
        if location == .controlCenter {
            // Touching the container first surfaces macOS's "data from other apps" prompt.
            let fd = open(target.path, O_RDONLY)
            if fd >= 0 { close(fd) }
        }
        let delegate = SingleTargetPanelDelegate(path: target.path)
        let panel = makeOpenPanel(for: location, target: target, delegate: delegate)
        guard panel.runModal() == .OK,
              let picked = panel.url?.standardizedFileURL,
              picked.path == target.path else { return false }
        if let bookmark = try? picked.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            UserDefaults.standard.set(bookmark, forKey: location.bookmarkKey)
        }
        _ = picked.startAccessingSecurityScopedResource()
        return true
    }

    @MainActor
    private static func makeOpenPanel(
        for location: Location,
        target: URL,
        delegate: SingleTargetPanelDelegate
    ) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.delegate = delegate
        panel.canChooseFiles = location == .universalAccess
        panel.canChooseDirectories = location == .controlCenter
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = target
        panel.prompt = "允许"
        switch location {
        case .universalAccess:
            panel.title = "授权访问辅助功能偏好设置"
            panel.message = "选中「com.apple.universalaccess.plist」后点击允许，用于隐藏灵动岛隐私权限实时活动。"
        case .controlCenter:
            panel.title = "授权访问控制中心偏好目录"
            panel.message = "直接点击允许以授权「Preferences」目录，仅用于隐藏菜单栏回退图标。"
        }
        return panel
    }

    private nonisolated static func runDefaults(_ arguments: [String]) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return false }
        proc.waitUntilExit()
        return proc.terminationStatus == 0
    }
}

@MainActor
private final class SingleTargetPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    private let path: String
    init(path: String) { self.path = path }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.standardizedFileURL.path == path
    }
}
