import AppKit
import Foundation

enum PrivacyHideMode: String, Codable, CaseIterable {
    case all
    case selected
}

/// Coordinates suppressing macOS 27.3's persistent privacy/accessibility Live Activity pill
/// and its fallback menu bar icon, with wake/launch re-application and clean restoration.
@MainActor
final class PrivacyIndicatorBlocker: ObservableObject {
    static let shared = PrivacyIndicatorBlocker()

    @Published private(set) var clients: [PrivacyClient] = []
    @Published private(set) var canWriteUniversalAccess = false
    @Published private(set) var canReadControlCenter = false
    @Published private(set) var isWorking = false
    @Published private(set) var statusError: String?

    private let workQueue = DispatchQueue(label: "dev.yan.islandmenu.privacyBlocker", qos: .utility)
    private var observers: [NSObjectProtocol] = []
    private var verifyTimer: Timer?
    private var lastRestartAt: Date = .distantPast
    private var autoRestartsUsed = 0
    private let maxAutoRestarts = 3
    private let restartCooldown: TimeInterval = 45

    var isSupported: Bool { PrivacyIndicatorCore.isSupported }

    var missingLocations: [PrivacyFileAccess.Location] {
        var missing: [PrivacyFileAccess.Location] = []
        if !canWriteUniversalAccess { missing.append(.universalAccess) }
        if Preferences.shared.hidePrivacyMenuBarIcon && !canReadControlCenter {
            missing.append(.controlCenter)
        }
        return missing
    }

    private init() {}

    func startIfEnabled() {
        PrivacyFileAccess.restoreBookmarks()
        guard isSupported else { return }
        refreshStatus()
        if Preferences.shared.hidePrivacyIndicator {
            startWatchers()
            applyNow(forceRestart: false)
        }
    }

    func stopWatchers() {
        verifyTimer?.invalidate()
        verifyTimer = nil
        let nc = NSWorkspace.shared.notificationCenter
        observers.forEach { nc.removeObserver($0) }
        observers.removeAll()
    }

    func refreshStatus() {
        guard isSupported else { return }
        workQueue.async { [weak self] in
            let ua = PrivacyFileAccess.universalAccessWritable()
            let cc = PrivacyFileAccess.controlCenterReadable()
            let detected = PrivacyIndicatorCore.detectedClients()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.canWriteUniversalAccess = ua
                self.canReadControlCenter = cc
                self.clients = detected
            }
        }
    }

    @discardableResult
    func requestMissingAccess() -> Bool {
        let missing = missingLocations
        guard !missing.isEmpty else { return true }
        let granted = PrivacyFileAccess.request(missing)
        refreshStatus()
        if granted && Preferences.shared.hidePrivacyIndicator {
            applyNow(forceRestart: true)
        }
        return granted
    }

    func setEnabled(_ enabled: Bool) {
        Preferences.shared.hidePrivacyIndicator = enabled
        statusError = nil
        if enabled {
            autoRestartsUsed = 0
            startWatchers()
            applyNow(forceRestart: true)
        } else {
            stopWatchers()
            restoreAll()
        }
    }

    func setHideMode(_ mode: PrivacyHideMode) {
        Preferences.shared.privacyHideMode = mode
        if Preferences.shared.hidePrivacyIndicator {
            applyNow(forceRestart: false)
        }
    }

    func setHideMenuBarIcon(_ hide: Bool) {
        Preferences.shared.hidePrivacyMenuBarIcon = hide
        guard Preferences.shared.hidePrivacyIndicator else { return }
        if hide {
            applyNow(forceRestart: true)
        } else {
            restoreMenuBarOnly()
        }
    }

    func setClientHidden(_ hidden: Bool, clientID: String) {
        isWorking = true
        workQueue.async { [weak self] in
            let ok = PrivacyIndicatorCore.setClients([clientID], hidden: hidden)
            let updated = PrivacyIndicatorCore.detectedClients()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isWorking = false
                self.clients = updated
                self.statusError = ok ? nil : "无法更新该应用的隐藏状态，请检查偏好设置授权。"
            }
        }
    }

    func applyNow(forceRestart: Bool) {
        guard isSupported, Preferences.shared.hidePrivacyIndicator else { return }
        let mode = Preferences.shared.privacyHideMode
        let hideIcon = Preferences.shared.hidePrivacyMenuBarIcon
        let selfID = Bundle.main.bundleIdentifier
        let allowRestart = forceRestart || canAutoRestart()
        isWorking = true

        workQueue.async { [weak self] in
            let outcome = Self.runApplyPass(mode: mode, hideIcon: hideIcon, selfID: selfID, allowRestart: allowRestart, forceRestart: forceRestart)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isWorking = false
                self.canWriteUniversalAccess = outcome.uaOK
                self.canReadControlCenter = outcome.ccOK
                self.clients = outcome.clients
                self.statusError = outcome.error
                if outcome.didRestart {
                    IslandProbe.invalidate()
                    self.lastRestartAt = Date()
                    if !forceRestart { self.autoRestartsUsed += 1 }
                }
            }
        }
    }

    private struct ApplyOutcome: Sendable {
        let uaOK: Bool
        let ccOK: Bool
        let didRestart: Bool
        let error: String?
        let clients: [PrivacyClient]
    }

    private nonisolated static func runApplyPass(
        mode: PrivacyHideMode,
        hideIcon: Bool,
        selfID: String?,
        allowRestart: Bool,
        forceRestart: Bool
    ) -> ApplyOutcome {
        let uaOK = PrivacyFileAccess.universalAccessWritable()
        let ccOK = PrivacyFileAccess.controlCenterReadable()
        var errorText: String?
        var didRestart = false

        if uaOK, mode == .all {
            let ids = PrivacyIndicatorCore.detectedClients()
                .map(\.id)
                .filter { $0 != selfID }
            if !ids.isEmpty, !PrivacyIndicatorCore.setClients(ids, hidden: true) {
                errorText = "无法写入灵动岛隐藏列表，请重新授权。"
            }
        } else if !uaOK {
            errorText = "需要授权访问 com.apple.universalaccess.plist 才能隐藏灵动岛提示。"
        }

        if hideIcon {
            if !ccOK {
                errorText = errorText ?? "需要授权访问控制中心偏好目录才能隐藏菜单栏回退图标。"
            } else {
                switch PrivacyIndicatorCore.hideMenuBarIcon() {
                case .applied where allowRestart, .alreadyApplied where forceRestart:
                    PrivacyIndicatorCore.restartMenuBarAgent()
                    didRestart = true
                case .applied, .alreadyApplied:
                    break
                case .failed(let message):
                    errorText = errorText ?? message
                }
            }
        }
        return ApplyOutcome(uaOK: uaOK, ccOK: ccOK, didRestart: didRestart, error: errorText, clients: PrivacyIndicatorCore.detectedClients())
    }

    // MARK: - Restoration & watchers

    private func restoreAll() {
        isWorking = true
        workQueue.async { [weak self] in
            let liveOK = PrivacyIndicatorCore.restoreLiveActivities()
            let menuOK = PrivacyIndicatorCore.restoreMenuBarIcon()
            if menuOK { PrivacyIndicatorCore.restartMenuBarAgent() }
            let updated = PrivacyIndicatorCore.detectedClients()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if menuOK { IslandProbe.invalidate() }
                self.isWorking = false
                self.clients = updated
                if !liveOK || !menuOK {
                    self.statusError = "部分系统偏好未能还原，请检查文件访问授权。"
                }
            }
        }
    }

    private func restoreMenuBarOnly() {
        isWorking = true
        workQueue.async { [weak self] in
            let ok = PrivacyIndicatorCore.restoreMenuBarIcon()
            if ok { PrivacyIndicatorCore.restartMenuBarAgent() }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if ok { IslandProbe.invalidate() }
                self.isWorking = false
                self.statusError = ok ? nil : "无法还原菜单栏图标设置，请检查控制中心偏好授权。"
            }
        }
    }

    private func canAutoRestart() -> Bool {
        autoRestartsUsed < maxAutoRestarts && Date().timeIntervalSince(lastRestartAt) >= restartCooldown
    }

    private func startWatchers() {
        guard observers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.autoRestartsUsed = 0
                self?.applyNow(forceRestart: false)
                try? await Task.sleep(for: .seconds(5))
                self?.applyNow(forceRestart: false)
            }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
            Task { @MainActor [weak self] in
                guard let self, Preferences.shared.hidePrivacyIndicator else { return }
                if bid == "com.apple.MenuBarAgent" { IslandProbe.invalidate() }
                if bid == "com.apple.MenuBarAgent" || bid == PrivacyIndicatorCore.axAgentBundleID {
                    try? await Task.sleep(for: .seconds(1))
                }
                self.applyNow(forceRestart: false)
            }
        })
        verifyTimer?.invalidate()
        verifyTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyNow(forceRestart: false)
            }
        }
    }
}
