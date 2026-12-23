import Foundation

struct WeChatCheckOutcome: Sendable {
    let payloads: [CapturedClipPayload]
    let inspectedCount: Int
    let checkedAt: Date
}

/// Multi-strategy WeChat checker: local navigation and selection, with inference reserved for summaries.
enum WeChatPhoneChecker {
    static func probeStatus(settings: MemorySettings, store: MemoryStore) async throws -> String {
        guard let binary = IPhoneMirrorMCPClient.resolveBinaryURL(customPath: settings.phoneCheckMCPPath) else {
            throw PhoneMirrorError.binaryNotFound
        }
        let client = IPhoneMirrorMCPClient(binaryURL: binary, configURL: store.mirrorConfigURL)
        defer { Task { await client.close() } }
        try await client.connect()
        let raw = try await client.status()
        return formatStatusForDisplay(raw)
    }

    static func formatStatusForDisplay(_ raw: String) -> String {
        let lower = raw.lowercased()
        let screenOK = lower.contains("screen_recording=ok")
        let axOK = lower.contains("accessibility=ok")
        var lines: [String] = []
        lines.append(screenOK ? "屏幕录制：已授权" : "屏幕录制：未授权（请在系统设置 → 屏幕录制中开启 Island Menu）")
        lines.append(axOK ? "辅助功能：已授权" : "辅助功能：未生效（请在系统设置 → 辅助功能中开启 Island Menu；若原本已开，请先关再开或点 - 移除重加）")
        if lower.contains("phone: mirroring") {
            lines.append("iPhone 镜像：已连接手机画面")
        } else if lower.contains("phone: not mirroring") {
            lines.append("iPhone 镜像：窗口已打开但未连接手机（请锁屏 iPhone 并放在附近）")
        } else if lower.contains("app: not running") {
            lines.append("iPhone 镜像：待命（当前未打开，点击「立即查手机」时会自动启动）")
        } else if lower.contains("app: not installed") {
            lines.append("iPhone 镜像：未安装")
        } else if lower.contains("mac: screen locked") {
            lines.append("Mac 状态：屏幕已锁定")
        }
        return lines.joined(separator: "\n")
    }

    static func runCheck(
        settings: MemorySettings,
        store: MemoryStore,
        isManualRun: Bool,
        onProgress: @escaping @Sendable (String) -> Void
    ) async throws -> WeChatCheckOutcome {
        guard let binary = IPhoneMirrorMCPClient.resolveBinaryURL(customPath: settings.phoneCheckMCPPath) else {
            throw PhoneMirrorError.binaryNotFound
        }
        if isManualRun { try await Task.sleep(nanoseconds: 600_000_000) }

        let client = IPhoneMirrorMCPClient(binaryURL: binary, configURL: store.mirrorConfigURL)
        defer { Task { await client.close() } }
        var debugLines: [String] = ["=== Phone Check \(MemoryDate.dateKey()) \(MemoryDate.exactTime()) ==="]
        defer { writeDebugLog(debugLines, to: store.baseURL.appendingPathComponent("phone-check-debug.log")) }

        onProgress("正在连接 iPhone 镜像…")
        try await client.connect()
        let statusText = try await client.status()
        try validatePreflightStatus(statusText)
        _ = try await client.launch()

        onProgress("正在定位微信消息列表…")
        let patrol = WeChatPatrol(client: client, settings: settings,
                                 state: historyState(store), progress: onProgress)
        defer { debugLines += patrol.log }
        let outcome = try await patrol.run()
        guard store.saveWeChatState(patrol.state) else { throw PhoneMirrorError.toolFailed("保存微信巡检状态失败") }
        return outcome
    }

    // Recover anchors from locally stored clips and hash any legacy plaintext previews.
    private static func historyState(_ store: MemoryStore) -> WeChatCheckState {
        var state = store.loadWeChatState()
        for (title, digest) in state.conversations where !digest.lastPreview.isEmpty && !isSHA256Hex(digest.lastPreview) {
            let normalized = digest.lastPreview
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            state.conversations[title]?.lastPreview = ClipboardCapture.sha256(normalized)
        }
        guard state.conversations.values.contains(where: { $0.recentLineHashes == nil }),
              case .loaded(let clips) = store.loadDayClips(MemoryDate.dateKey()) else { return state }
        for clip in clips where clip.source == .phoneWeChat {
            guard let title = clip.chatTitle, let text = clip.text, let prior = state.conversations[title],
                  prior.recentLineHashes == nil else { continue }
            let lines = text.components(separatedBy: "\n").dropFirst().compactMap { line -> ChatLine? in
                guard line.hasPrefix("- ") else { return nil }
                return ChatLine(y: 0, text: String(line.dropFirst(2)))
            }
            let body = lines.map(\.text).joined(separator: "\n")
            guard ClipboardCapture.sha256(title + "|" + body) == prior.lastDetailFingerprint else { continue }
            state.conversations[title]?.recentLineHashes = WeChatHistory.hashes(lines)
        }
        return state
    }

    private static func isSHA256Hex(_ text: String) -> Bool {
        text.count == 64 && text.unicodeScalars.allSatisfy {
            (0x30...0x39).contains($0.value) || (0x61...0x66).contains($0.value)
        }
    }

    private static func validatePreflightStatus(_ statusText: String) throws {
        let lower = statusText.lowercased()
        let missingScreen = lower.contains("screen_recording=missing")
        let missingAX = lower.contains("accessibility=missing")
        if missingAX && !missingScreen {
            throw PhoneMirrorError.permissionMissing("缺少「辅助功能」权限：请在「系统设置 → 隐私与安全性 → 辅助功能」开启 Island Menu（若原本已开，请先关再开或点 - 移除重加）")
        }
        if missingScreen && !missingAX {
            throw PhoneMirrorError.permissionMissing("缺少「屏幕录制」权限：请在「系统设置 → 隐私与安全性 → 屏幕录制」开启 Island Menu 后重启应用")
        }
        if missingScreen && missingAX {
            throw PhoneMirrorError.permissionMissing("缺少屏幕录制与辅助功能权限，请在「系统设置 → 隐私与安全性」允许 Island Menu")
        }
        if lower.contains("mac: screen locked") { throw PhoneMirrorError.macLocked }
        if lower.contains("app: not installed") { throw PhoneMirrorError.toolFailed("当前 Mac 未安装「iPhone 镜像」应用") }
    }

    private static func writeDebugLog(_ lines: [String], to url: URL) {
        let text = lines.joined(separator: "\n") + "\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
