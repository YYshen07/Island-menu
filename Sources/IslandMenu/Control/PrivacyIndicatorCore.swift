import AppKit
import CoreFoundation
import Darwin
import Foundation
import notify

/// An app reported by macOS's `DisplayInUseState` or already listed in `APIUsageLiveActivityHiddenClients`.
struct PrivacyClient: Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    var isHidden: Bool
    var bundlePath: String?
}

/// Low-level engine for hiding macOS 27.3's privacy/accessibility Live Activity pill
/// (`com.apple.universalaccess` / `libAccessibility.dylib`) and its fallback menu bar icon
/// (`com.apple.accessibility.AXVisualSupportAgent` / `group.com.apple.controlcenter`).
enum PrivacyIndicatorCore {
    private static let universalAccessDomain = "com.apple.universalaccess"
    private static let hiddenClientsKey = "APIUsageLiveActivityHiddenClients"
    private static let hiddenChangedNote = "com.apple.accessibility.api-usage.live-activity-hidden-clients.changed"
    private static let originalsKey = "privacyLiveActivityOriginals"

    static let axAgentBundleID = "com.apple.accessibility.AXVisualSupportAgent"
    static let statusItemKey = "NSStatusItem VisibleCC Item-0"
    private static let trackedBackupKey = "privacyOriginalTrackedEntry"
    private static let visibleCurrentBackupKey = "privacyOriginalMenuVisCurrent"
    private static let visibleAnyBackupKey = "privacyOriginalMenuVisAny"

    private typealias GetHiddenFn = @convention(c) (CFString) -> Bool
    private typealias SetHiddenFn = @convention(c) (CFString, Bool) -> Bool

    private static let getHiddenSymbol: GetHiddenFn? = loadSymbol("_AXAPIUsageLiveActivityHiddenForClient")
    private static let setHiddenSymbol: SetHiddenFn? = loadSymbol("_AXAPIUsageSetLiveActivityHiddenForClient")

    static var isSupported: Bool { getHiddenSymbol != nil && setHiddenSymbol != nil }

    private static func loadSymbol<T>(_ name: String) -> T? {
        guard let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_LAZY),
              let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    // MARK: - Live Activity clients

    static func persistedDomain() -> [String: Any]? {
        guard let data = runDefaults(["export", universalAccessDomain, "-"]) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    static func persistedHiddenClients(in domain: [String: Any]? = nil) -> [String]? {
        guard let dict = domain ?? persistedDomain() else { return nil }
        guard let raw = dict[hiddenClientsKey] else { return [] }
        return raw as? [String]
    }

    static func detectedClients() -> [PrivacyClient] {
        let domain = persistedDomain()
        let hidden = persistedHiddenClients(in: domain) ?? []
        let hiddenSet = Set(hidden)
        var byID: [String: (name: String, path: String?)] = [:]

        if let data = domain?["DisplayInUseState"] as? Data,
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let entries = plist["clients"] as? [[String: Any]] {
            for entry in entries {
                guard let client = entry["client"] as? [String: Any],
                      let rawKey = client["identityKey"] as? String else { continue }
                let id = normalizeIdentity(rawKey)
                let name = (client["displayName"] as? String) ?? friendlyName(for: id)
                byID[id] = (name, client["bundlePath"] as? String)
            }
        }
        for id in hidden where byID[id] == nil {
            byID[id] = (friendlyName(for: id), nil)
        }
        return byID.map { id, info in
            PrivacyClient(id: id, displayName: info.name, isHidden: hiddenSet.contains(id), bundlePath: info.path)
        }.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// Sets hidden state for `ids`, backing up original values for clean restoration later.
    @discardableResult
    static func setClients(_ ids: [String], hidden: Bool) -> Bool {
        guard !ids.isEmpty, let before = persistedHiddenClients() else { return false }
        let defaults = UserDefaults.standard
        var originals = defaults.dictionary(forKey: originalsKey) as? [String: Bool] ?? [:]
        let candidates = ids.filter { originals[$0] == nil && before.contains($0) != hidden }

        let ok = writeHidden(hidden, for: ids, savedBefore: before)
        guard ok, !candidates.isEmpty, let after = persistedHiddenClients() else { return ok }
        for id in candidates where after.contains(id) == hidden {
            originals[id] = !hidden
        }
        defaults.set(originals, forKey: originalsKey)
        return true
    }

    /// Restores every client whose hidden state was originally changed by Island Menu.
    @discardableResult
    static func restoreLiveActivities() -> Bool {
        let defaults = UserDefaults.standard
        guard let originals = defaults.dictionary(forKey: originalsKey) as? [String: Bool], !originals.isEmpty else {
            return true
        }
        guard let before = persistedHiddenClients() else { return false }
        let toShow = originals.filter { !$0.value }.map(\.key)
        let toHide = originals.filter { $0.value }.map(\.key)
        var ok = true
        if !toShow.isEmpty { ok = writeHidden(false, for: toShow, savedBefore: before) && ok }
        if !toHide.isEmpty, let mid = persistedHiddenClients() {
            ok = writeHidden(true, for: toHide, savedBefore: mid) && ok
        }
        if ok { defaults.removeObject(forKey: originalsKey) }
        return ok
    }

    private static func writeHidden(_ hidden: Bool, for ids: [String], savedBefore: [String]) -> Bool {
        let pending = ids.filter { savedBefore.contains($0) != hidden }
        guard !pending.isEmpty else { return true }
        if let setter = setHiddenSymbol {
            for id in pending { _ = setter(id as CFString, hidden) }
        }
        guard let afterSetter = persistedHiddenClients() else { return false }
        let unsaved = pending.filter { afterSetter.contains($0) != hidden }
        if unsaved.isEmpty { return true }

        let merged = mergeHiddenList(afterSetter, ids: unsaved, hidden: hidden)
        guard runDefaults(["write", universalAccessDomain, hiddenClientsKey, "-array"] + merged) != nil else {
            return false
        }
        notify_post(hiddenChangedNote)
        guard let verified = persistedHiddenClients() else { return false }
        return unsaved.allSatisfy { verified.contains($0) == hidden }
    }

    private static func mergeHiddenList(_ current: [String], ids: [String], hidden: Bool) -> [String] {
        var seen = Set<String>()
        let deduped = current.filter { seen.insert($0).inserted }
        if hidden { return deduped + ids.filter { seen.insert($0).inserted } }
        let removing = Set(ids)
        return deduped.filter { !removing.contains($0) }
    }

    // MARK: - Fallback menu bar icon (Control Center + AXVisualSupportAgent)

    enum MenuBarResult {
        case alreadyApplied
        case applied
        case failed(String)
    }

    static func hideMenuBarIcon() -> MenuBarResult {
        let domain = PrivacyFileAccess.controlCenterDomainPath
        guard let entries = readTrackedArray(domainPath: domain) else {
            return .failed("无法读取控制中心偏好设置，请先授权访问目录。")
        }
        var changed = false
        for (host, backupKey) in [(kCFPreferencesCurrentHost, visibleCurrentBackupKey), (kCFPreferencesAnyHost, visibleAnyBackupKey)] {
            guard CFPreferencesSynchronize(axAgentBundleID as CFString, kCFPreferencesCurrentUser, host) else {
                return .failed("无法读取 AXVisualSupportAgent 偏好设置。")
            }
            let raw = CFPreferencesCopyValue(statusItemKey as CFString, axAgentBundleID as CFString, kCFPreferencesCurrentUser, host)
            if raw as? Bool == false { continue }
            if UserDefaults.standard.object(forKey: backupKey) == nil {
                UserDefaults.standard.set(raw == nil ? "missing" : "1", forKey: backupKey)
            }
            guard writePreference(false, key: statusItemKey, domain: axAgentBundleID, host: host) else {
                return .failed("无法写入 AXVisualSupportAgent 偏好设置。")
            }
            changed = true
        }
        if let idx = entryIndex(entries, target: axAgentBundleID),
           let val = entries[idx + 1] as? [String: Any], val["isAllowed"] as? Bool == false {
            return changed ? .applied : .alreadyApplied
        }
        guard updateTrackedEntry(entries, domain: domain, allowed: false) else {
            return .failed("无法更新控制中心菜单栏列表。")
        }
        return .applied
    }

    @discardableResult
    static func restoreMenuBarIcon() -> Bool {
        let defaults = UserDefaults.standard
        let domain = PrivacyFileAccess.controlCenterDomainPath
        if let pair = defaults.array(forKey: trackedBackupKey) {
            guard var entries = readTrackedArray(domainPath: domain), pair.isEmpty || pair.count == 2 else {
                return false
            }
            if let idx = entryIndex(entries, target: axAgentBundleID) {
                entries.replaceSubrange(idx..<(idx + 2), with: pair)
            } else if !pair.isEmpty {
                entries.insert(contentsOf: pair, at: 0)
            }
            guard writeTrackedArray(entries, domain: domain) else { return false }
            defaults.removeObject(forKey: trackedBackupKey)
        }
        for (host, backupKey) in [(kCFPreferencesCurrentHost, visibleCurrentBackupKey), (kCFPreferencesAnyHost, visibleAnyBackupKey)] {
            guard let original = defaults.string(forKey: backupKey) else { continue }
            let val: Bool? = original == "missing" ? nil : (original == "1")
            guard writePreference(val, key: statusItemKey, domain: axAgentBundleID, host: host) else { return false }
            defaults.removeObject(forKey: backupKey)
        }
        return true
    }

    static func restartMenuBarAgent() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        proc.arguments = ["MenuBarAgent"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
    }

    // MARK: - TrackedApplications plist helpers

    private static func readTrackedArray(domainPath: String) -> [Any]? {
        let domain = domainPath as CFString
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { return nil }
        guard let raw = CFPreferencesCopyValue("trackedApplications" as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            guard let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
                  CFArrayGetCount(keys) > 0 else { return nil }
            return []
        }
        guard let data = raw as? Data,
              let entries = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [Any],
              entries.count.isMultiple(of: 2) else { return nil }
        return entries
    }

    private static func updateTrackedEntry(_ entries: [Any], domain: String, allowed: Bool) -> Bool {
        var updated = entries
        if let idx = entryIndex(entries, target: axAgentBundleID) {
            guard var val = entries[idx + 1] as? [String: Any] else { return false }
            val["isAllowed"] = allowed
            updated[idx + 1] = val
        } else {
            let key = ["bundle": ["_0": axAgentBundleID]]
            let val: [String: Any] = ["isAllowed": allowed, "location": key, "menuItemLocations": [key]]
            updated.insert(contentsOf: [key, val], at: 0)
        }
        let defaults = UserDefaults.standard
        if defaults.object(forKey: trackedBackupKey) == nil {
            let pair: [Any] = entryIndex(entries, target: axAgentBundleID).map { [entries[$0], entries[$0 + 1]] } ?? []
            defaults.set(pair, forKey: trackedBackupKey)
        }
        return writeTrackedArray(updated, domain: domain)
    }

    private static func writeTrackedArray(_ entries: [Any], domain: String) -> Bool {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0) else {
            return false
        }
        return writePreference(data, key: "trackedApplications", domain: domain, host: kCFPreferencesAnyHost)
    }

    private static func entryIndex(_ entries: [Any], target: String) -> Int? {
        stride(from: 0, to: entries.count, by: 2).first {
            guard let dict = entries[$0] as? [String: Any],
                  let bundle = dict["bundle"] as? [String: Any],
                  let id = bundle["_0"] as? String else { return false }
            return id == target
        }
    }

    private static func writePreference(_ value: Any?, key: String, domain: String, host: CFString) -> Bool {
        CFPreferencesSetValue(key as CFString, value as CFPropertyList?, domain as CFString, kCFPreferencesCurrentUser, host)
        return CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, host)
    }

    // MARK: - Misc helpers

    private static func normalizeIdentity(_ key: String) -> String {
        if key.hasPrefix("bundle:") { return String(key.dropFirst("bundle:".count)) }
        if key.hasPrefix("path:") { return String(key.dropFirst("path:".count)) }
        return key
    }

    private static func friendlyName(for id: String) -> String {
        if id.hasPrefix("/") { return URL(fileURLWithPath: id).lastPathComponent }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return url.deletingPathExtension().lastPathComponent
        }
        return id
    }

    @discardableResult
    private static func runDefaults(_ arguments: [String]) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? data : nil
    }
}
