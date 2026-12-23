import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

enum PhoneMirrorError: LocalizedError {
    case binaryNotFound
    case launchFailed(String)
    case processClosed
    case timeout(String)
    case permissionMissing(String)
    case macLocked
    case notMirroring(String)
    case toolFailed(String)
    case invalidReadout

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            "未找到内置的 iphone-mirror-mcp 组件，请重新运行 bundle.sh 或在设置中指定路径"
        case .launchFailed(let msg):
            "启动 iphone-mirror-mcp 失败：\(msg)"
        case .processClosed:
            "iPhone 镜像 MCP 服务意外退出"
        case .timeout(let tool):
            "调用 \(tool) 超时，请确认 iPhone 镜像窗口响应正常"
        case .permissionMissing(let detail):
            detail
        case .macLocked:
            "Mac 屏幕已锁定，跳过本次查手机"
        case .notMirroring(let detail):
            detail.isEmpty ? "iPhone 未处于镜像状态（请锁屏并放在附近）" : "iPhone 未处于镜像状态：\(detail)"
        case .toolFailed(let msg):
            msg
        case .invalidReadout:
            "无法解析屏幕 OCR 结果"
        }
    }
}

struct MirrorOCRBox: Sendable, Equatable {
    let text: String
    let cx: Int
    let cy: Int
    let w: Int
    let h: Int
    let conf: Int
    var greenBubble = false

    var minX: Int { cx - w / 2 }
    var maxX: Int { cx + w / 2 }
}

struct MirrorScreenReadout: Sendable {
    let viewWidth: Int
    let viewHeight: Int
    let boxes: [MirrorOCRBox]

    var markedY: [Int]?
    var backY: [Double] = []
    var rowEdges: [UInt8] = []
    var fullWidthChat = false
    var chatTabs = false

    static func parse(from raw: String) -> MirrorScreenReadout? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let view = obj["view"] as? [Any], view.count >= 2,
              let vw = intValue(view[0]), let vh = intValue(view[1]), vw > 0, vh > 0,
              let items = obj["items"] as? [[Any]] else { return nil }
        let centers = Set(obj["greenCenters"] as? [[Int]] ?? [])
        let boxes: [MirrorOCRBox] = items.compactMap { row in
            guard row.count >= 5,
                  let text = row[0] as? String,
                  let cx = intValue(row[1]), let cy = intValue(row[2]),
                  let w = intValue(row[3]), let h = intValue(row[4]) else { return nil }
            let conf = row.count >= 6 ? (intValue(row[5]) ?? 100) : 100
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return MirrorOCRBox(text: trimmed, cx: cx, cy: cy, w: w, h: h, conf: conf, greenBubble: centers.contains([cx, cy]))
        }
        let edgeData = Data(base64Encoded: obj["rowEdges"] as? String ?? "") ?? Data()
        let edges = vh > 0 && vh <= 8192 && edgeData.count == vh / 2 * 16 ? Array(edgeData) : []
        return MirrorScreenReadout(viewWidth: vw, viewHeight: vh, boxes: boxes,
                                   markedY: obj["markedY"] as? [Int], backY: obj["backY"] as? [Double] ?? [], rowEdges: edges,
                                   fullWidthChat: obj["fullWidthChat"] as? Bool ?? false,
                                   chatTabs: obj["chatTabs"] as? Bool ?? false)
    }

    private static func intValue(_ value: Any) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }
}

/// Newline-delimited stdio JSON-RPC 2.0 client for the bundled `iphone-mirror-mcp` server.
actor IPhoneMirrorMCPClient {
    private let binaryURL: URL
    private let configURL: URL
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private let ioQueue = DispatchQueue(label: "dev.yan.islandmenu.mirror-mcp")

    init(binaryURL: URL, configURL: URL) {
        self.binaryURL = binaryURL
        self.configURL = configURL
    }

    static func resolveBinaryURL(customPath: String) -> URL? {
        let fm = FileManager.default
        let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) { return URL(fileURLWithPath: expanded) }
        }
        var candidates: [URL] = []
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent("iphone-mirror-mcp"))
            candidates.append(execDir.appendingPathComponent("iphone-mirror"))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("refs/iphone-mirror-mcp/.build/release/iphone-mirror"))
        let home = fm.homeDirectoryForCurrentUser
        candidates.append(home.appendingPathComponent(".local/bin/iphone-mirror-mcp"))
        candidates.append(home.appendingPathComponent(".local/bin/iphone-mirror"))
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    static func writeManagedConfig(to url: URL) throws {
        let config: [String: Any] = [
            "default_width": 405,
            "ocr_languages": ["zh-Hans", "zh-Hant", "en-US"],
            "background": true,
            "restore_mouse": true,
            "idle_ms": 700,
            "blocked_apps": ["支付宝", "Alipay", "云闪付", "Wallet", "钱包"],
        ]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    @discardableResult
    static func runPermissionsPrompt(customPath: String) -> Bool {
        let hasScreen = CGPreflightScreenCaptureAccess()
        let hasAX = AXIsProcessTrusted()
        if !hasScreen { _ = CGRequestScreenCaptureAccess() }
        if !hasAX {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
        let target: String
        if !hasAX {
            target = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        } else if !hasScreen {
            target = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        } else {
            return true
        }
        if let url = URL(string: target) {
            NSWorkspace.shared.open(url)
        }
        return false
    }

    func connect() async throws {
        try Self.writeManagedConfig(to: configURL)
        let proc = Process()
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.executableURL = binaryURL
        proc.arguments = ["mcp"]
        proc.environment = makeSafeEnvironment()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            throw PhoneMirrorError.launchFailed(error.localizedDescription)
        }
        process = proc
        stdinHandle = inPipe.fileHandleForWriting
        stdoutHandle = outPipe.fileHandleForReading
        stderrHandle = errPipe.fileHandleForReading
        installOutputReaders(outHandle: outPipe.fileHandleForReading, errHandle: errPipe.fileHandleForReading)

        let initParams: [String: Any] = [
            "protocolVersion": "2024-11-05",
            "capabilities": [String: Any](),
            "clientInfo": ["name": "IslandMenu", "version": "2.1.0"],
        ]
        _ = try await sendRequest(method: "initialize", params: initParams, timeoutSeconds: 15)
        try sendNotification(method: "notifications/initialized")
    }

    func close() {
        stdoutHandle?.readabilityHandler = nil
        stderrHandle?.readabilityHandler = nil
        try? stdinHandle?.close()
        stdinHandle = nil
        stdoutHandle = nil
        stderrHandle = nil
        failAllPending(PhoneMirrorError.processClosed)
        guard let proc = process else { return }
        process = nil
        if proc.isRunning {
            proc.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
            }
        }
    }

    func status() async throws -> String { try await callTool(name: "status") }
    func launch() async throws -> String { try await callTool(name: "launch") }
    func home() async throws -> String { try await callTool(name: "home") }
    func openApp(_ name: String) async throws -> String { try await callTool(name: "open_app", arguments: ["name": name]) }

    func readScreen(accurate: Bool = true) async throws -> MirrorScreenReadout {
        let raw = try await callTool(name: "read_screen", arguments: ["fast": !accurate])
        guard let parsed = MirrorScreenReadout.parse(from: raw) else { throw PhoneMirrorError.invalidReadout }
        return parsed
    }

    func tap(x: Double, y: Double, normalized: Bool = false, wait: Bool = true) async throws -> String {
        try await callTool(name: "tap", arguments: ["x": x, "y": y, "normalized": normalized, "wait": wait])
    }

    func tapText(_ text: String, index: Int? = nil, wait: Bool = true) async throws -> String {
        var args: [String: Any] = ["text": text, "wait": wait]
        if let index { args["index"] = index }
        return try await callTool(name: "tap_text", arguments: args)
    }

    func scroll(direction: String, amount: Double? = nil) async throws -> String {
        var args: [String: Any] = ["direction": direction]
        if let amount { args["amount"] = amount }
        return try await callTool(name: "scroll", arguments: args)
    }

    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double, ms: Int = 280, normalized: Bool = true) async throws -> String {
        try await callTool(
            name: "swipe",
            arguments: ["from": ["x": fromX, "y": fromY], "to": ["x": toX, "y": toY], "ms": ms, "normalized": normalized]
        )
    }

    func pressKey(_ key: String) async throws -> String {
        try await callTool(name: "press_key", arguments: ["key": key])
    }

    func waitForText(_ text: String, timeoutMs: Int = 4000) async throws -> String {
        try await callTool(name: "wait_for_text", arguments: ["text": text, "timeout_ms": timeoutMs])
    }

    func callTool(name: String, arguments: [String: Any] = [:]) async throws -> String {
        do {
            return try await callToolOnce(name: name, arguments: arguments)
        } catch PhoneMirrorError.toolFailed(let msg)
            where Self.isTransientMouseAbort(msg) && Self.isInputTool(name) {
            try await Task.sleep(nanoseconds: 1_100_000_000)
            // Wait for a quiet interval before spending the single retry.
            for _ in 0..<40 {
                if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved) >= 1.2 { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            return try await callToolOnce(name: name, arguments: arguments)
        }
    }

    private func callToolOnce(name: String, arguments: [String: Any]) async throws -> String {
        let response = try await sendRequest(
            method: "tools/call",
            params: ["name": name, "arguments": arguments],
            timeoutSeconds: name == "open_app" ? 75 : 40
        )
        if let err = response["error"] as? [String: Any], let msg = err["message"] as? String {
            throw Self.mapToolError(msg)
        }
        guard let result = response["result"] as? [String: Any] else {
            throw PhoneMirrorError.toolFailed("MCP 未返回有效结果（\(name)）")
        }
        let texts = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if (result["isError"] as? Bool) == true {
            if joined.lowercased().contains("esc pressed") { throw CancellationError() }
            throw Self.mapToolError(joined.isEmpty ? "工具 \(name) 执行失败" : joined)
        }
        return joined
    }

    private static func isTransientMouseAbort(_ msg: String) -> Bool {
        let lower = msg.lowercased()
        return lower.contains("aborted by user") && lower.contains("mouse moved") && !lower.contains("esc")
    }

    private static func isInputTool(_ name: String) -> Bool {
        ["tap", "tap_text", "scroll", "swipe", "press_key", "open_app", "home"].contains(name)
    }

    private func sendRequest(method: String, params: [String: Any], timeoutSeconds: TimeInterval) async throws -> [String: Any] {
        guard let stdinHandle else { throw PhoneMirrorError.processClosed }
        let id = nextID
        nextID += 1
        let payload: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let lineData = try encodeLine(payload)

        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try stdinHandle.write(contentsOf: lineData)
            } catch {
                if let cont = pending.removeValue(forKey: id) { cont.resume(throwing: PhoneMirrorError.processClosed) }
                return
            }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await self?.timeoutRequest(id: id, label: method)
            }
        }
    }

    private func sendNotification(method: String) throws {
        guard let stdinHandle else { throw PhoneMirrorError.processClosed }
        let lineData = try encodeLine(["jsonrpc": "2.0", "method": method])
        try stdinHandle.write(contentsOf: lineData)
    }

    private func encodeLine(_ obj: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: obj)
        data.append(0x0A)
        return data
    }

    private func timeoutRequest(id: Int, label: String) {
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(throwing: PhoneMirrorError.timeout(label))
        }
    }

    private func installOutputReaders(outHandle: FileHandle, errHandle: FileHandle) {
        let buffer = LineBuffer()
        outHandle.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                Task { await self?.failAllPending(PhoneMirrorError.processClosed) }
                return
            }
            let lines = buffer.append(chunk)
            for line in lines {
                Task { await self?.handleIncomingLine(line) }
            }
        }
        errHandle.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
    }

    private func handleIncomingLine(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idNum = obj["id"] as? NSNumber else { return }
        if let cont = pending.removeValue(forKey: idNum.intValue) {
            cont.resume(returning: obj)
        }
    }

    private func failAllPending(_ error: Error) {
        let waiters = pending.values
        pending.removeAll()
        for cont in waiters { cont.resume(throwing: error) }
    }

    private func makeSafeEnvironment() -> [String: String] {
        let src = ProcessInfo.processInfo.environment
        var env: [String: String] = ["IPHONE_MIRROR_CONFIG": configURL.path]
        for key in ["PATH", "HOME", "USER", "TMPDIR", "LANG"] {
            if let v = src[key] { env[key] = v }
        }
        return env
    }

    static func mapToolError(_ raw: String) -> PhoneMirrorError {
        let lower = raw.lowercased()
        let missingScreen = lower.contains("screen recording")
        let missingAX = lower.contains("accessibility")
        if missingAX && !missingScreen {
            return .permissionMissing("缺少「辅助功能」权限：请在「系统设置 → 隐私与安全性 → 辅助功能」开启 Island Menu（若原本已开，请先关再开或点 - 移除重加）")
        }
        if missingScreen && !missingAX {
            return .permissionMissing("缺少「屏幕录制」权限：请在「系统设置 → 隐私与安全性 → 屏幕录制」开启 Island Menu 后重启应用")
        }
        if missingScreen && missingAX {
            return .permissionMissing("缺少屏幕录制与辅助功能权限，请在「系统设置 → 隐私与安全性」中允许 Island Menu")
        }
        if lower.contains("mac") && lower.contains("locked") {
            return .macLocked
        }
        if lower.contains("not mirroring") || lower.contains("iphone in use") || lower.contains("not nearby") {
            return .notMirroring("请锁屏 iPhone 并放在 Mac 附近，确保 iPhone 镜像可用")
        }
        if lower.contains("spotlight shows no app") {
            return .toolFailed("未在 iPhone 聚焦搜索中找到微信应用")
        }
        return .toolFailed(raw.replacingOccurrences(of: "error: ", with: ""))
    }
}

private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ data: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        storage.append(data)
        var out: [Data] = []
        while let idx = storage.firstIndex(of: 0x0A) {
            let line = storage.subdata(in: 0..<idx)
            storage.removeSubrange(0...idx)
            if !line.isEmpty { out.append(line) }
        }
        return out
    }
}
