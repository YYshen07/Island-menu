import Foundation

enum StoreLoadResult<T> {
    case loaded(T)
    case missing
    case corrupted(String)
}

/// Reads and writes Island Menu's dedicated local memory store with one-time read-only import from `~/.orca-memory/`.
final class MemoryStore {
    let baseURL: URL
    private let clipsDir: URL
    private let imagesDir: URL
    private let configURL: URL
    private let summariesURL: URL
    private let wechatStateURL: URL
    var mirrorConfigURL: URL { baseURL.appendingPathComponent("iphone-mirror-config.json") }
    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private let decoder = JSONDecoder()

    static var defaultBaseURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("IslandMenu/memory", isDirectory: true)
    }

    init(baseURL: URL = MemoryStore.defaultBaseURL, importLegacyIfEmpty: Bool = true) {
        self.baseURL = baseURL
        self.clipsDir = baseURL.appendingPathComponent("clips", isDirectory: true)
        self.imagesDir = baseURL.appendingPathComponent("images", isDirectory: true)
        self.configURL = baseURL.appendingPathComponent("config.json")
        self.summariesURL = baseURL.appendingPathComponent("summaries.json")
        self.wechatStateURL = baseURL.appendingPathComponent("wechat-state.json")
        ensureDirectories()
        if importLegacyIfEmpty {
            importLegacyOrcaStoreIfNeeded()
        }
    }

    private func ensureDirectories() {
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        for dir in [baseURL, clipsDir, imagesDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: attrs)
            try? fm.setAttributes(attrs, ofItemAtPath: dir.path)
        }
    }

    /// One-time read-only copy from `~/.orca-memory/` when Island Menu's own store is brand new.
    /// Never inherits `running = true` so first launch always stays opt-in.
    private func importLegacyOrcaStoreIfNeeded() {
        guard !fm.fileExists(atPath: configURL.path), !fm.fileExists(atPath: summariesURL.path) else { return }
        let legacy = fm.homeDirectoryForCurrentUser.appendingPathComponent(".orca-memory", isDirectory: true)
        guard fm.fileExists(atPath: legacy.path) else { return }

        let legacyClips = legacy.appendingPathComponent("clips", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(atPath: legacyClips.path) {
            for file in files where file.hasSuffix(".json") && Self.isValidDateKey(String(file.dropLast(5))) {
                let dst = clipsDir.appendingPathComponent(file)
                try? fm.copyItem(at: legacyClips.appendingPathComponent(file), to: dst)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
            }
        }
        let legacyImages = legacy.appendingPathComponent("images", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(atPath: legacyImages.path) {
            for file in files where file.hasSuffix(".jpg") {
                let dst = imagesDir.appendingPathComponent(file)
                try? fm.copyItem(at: legacyImages.appendingPathComponent(file), to: dst)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
            }
        }
        let legacySummaries = legacy.appendingPathComponent("summaries.json")
        if fm.fileExists(atPath: legacySummaries.path) {
            try? fm.copyItem(at: legacySummaries, to: summariesURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: summariesURL.path)
        }
        let legacyConfig = legacy.appendingPathComponent("config.json")
        if let data = try? Data(contentsOf: legacyConfig),
           var cfg = try? decoder.decode(MemoryConfigFile.self, from: data) {
            cfg.settings.appleCalendarEnabled = false
            cfg.settings.appleCalendarAuto = false
            cfg.settings.appleCalendarId = ""
            cfg.settings.appleCalendarName = ""
            saveConfig(running: false, settings: cfg.settings)
        } else {
            saveConfig(running: false, settings: MemorySettings())
        }
    }

    func loadConfig() -> StoreLoadResult<MemoryConfigFile> {
        loadJSON(MemoryConfigFile.self, from: configURL)
    }

    @discardableResult
    func saveConfig(running: Bool, settings: MemorySettings) -> Bool {
        writeJSON(MemoryConfigFile(running: running, settings: settings), to: configURL)
    }

    func loadSummaries() -> StoreLoadResult<[MemoryEntry]> {
        loadJSON([MemoryEntry].self, from: summariesURL)
    }

    @discardableResult
    func saveSummaries(_ summaries: [MemoryEntry]) -> Bool {
        writeJSON(summaries, to: summariesURL)
    }

    func loadWeChatState() -> WeChatCheckState {
        if case .loaded(let state) = loadJSON(WeChatCheckState.self, from: wechatStateURL) {
            return state
        }
        return WeChatCheckState()
    }

    @discardableResult
    func saveWeChatState(_ state: WeChatCheckState) -> Bool {
        writeJSON(state, to: wechatStateURL)
    }

    func clearWeChatState() {
        try? fm.removeItem(at: wechatStateURL)
    }

    func loadDayClips(_ dateKey: String) -> StoreLoadResult<[ClipItem]> {
        guard Self.isValidDateKey(dateKey) else { return .corrupted("无效日期键") }
        return loadJSON([ClipItem].self, from: clipsDir.appendingPathComponent("\(dateKey).json"))
    }

    @discardableResult
    func saveDayClips(_ dateKey: String, _ clips: [ClipItem]) -> Bool {
        guard Self.isValidDateKey(dateKey) else { return false }
        return writeJSON(clips, to: clipsDir.appendingPathComponent("\(dateKey).json"))
    }

    func listClipDateKeys() -> [String] {
        guard let files = try? fm.contentsOfDirectory(atPath: clipsDir.path) else { return [] }
        return files
            .filter { $0.hasSuffix(".json") }
            .map { String($0.dropLast(5)) }
            .filter { Self.isValidDateKey($0) }
            .sorted(by: >)
    }

    func imageURL(for id: String) -> URL? {
        guard Self.isSafeIdentifier(id) else { return nil }
        return imagesDir.appendingPathComponent("\(id).jpg")
    }

    func saveImageData(_ data: Data, for id: String) {
        guard let url = imageURL(for: id) else { return }
        ensureDirectories()
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func loadImageBase64(for id: String) -> String? {
        guard let url = imageURL(for: id), let data = try? Data(contentsOf: url) else { return nil }
        return data.base64EncodedString()
    }

    func deleteImage(for id: String) {
        guard let url = imageURL(for: id) else { return }
        try? fm.removeItem(at: url)
    }

    func clearAllHistory() {
        if let files = try? fm.contentsOfDirectory(atPath: clipsDir.path) {
            for f in files { try? fm.removeItem(at: clipsDir.appendingPathComponent(f)) }
        }
        if let imgs = try? fm.contentsOfDirectory(atPath: imagesDir.path) {
            for f in imgs { try? fm.removeItem(at: imagesDir.appendingPathComponent(f)) }
        }
        if let rootFiles = try? fm.contentsOfDirectory(atPath: baseURL.path) {
            for f in rootFiles where f == "summaries.json" || f.hasPrefix("summaries.json.corrupt-") || f == "wechat-state.json" {
                try? fm.removeItem(at: baseURL.appendingPathComponent(f))
            }
        }
    }

    func buildCalendarIndex(todayKey: String, todayClips: [ClipItem], summaries: [MemoryEntry]) -> [CalendarDaySummary] {
        var map: [String: CalendarDaySummary] = [:]
        for dk in listClipDateKeys() {
            let clips: [ClipItem]
            if dk == todayKey {
                clips = todayClips
            } else if case .loaded(let loaded) = loadDayClips(dk) {
                clips = loaded
            } else {
                clips = []
            }
            let imgs = clips.filter { $0.kind == .image || $0.kind == .pdf }.count
            let phoneCount = clips.filter { $0.source == .phoneWeChat }.count
            map[dk] = CalendarDaySummary(dateKey: dk, clipCount: clips.count, imageCount: imgs, summaryCount: 0, phoneClipCount: phoneCount)
        }
        for s in summaries {
            if var existing = map[s.dateKey] {
                existing.summaryCount += 1
                map[s.dateKey] = existing
            } else {
                map[s.dateKey] = CalendarDaySummary(dateKey: s.dateKey, clipCount: 0, imageCount: 0, summaryCount: 1, phoneClipCount: 0)
            }
        }
        return map.values.sorted { $0.dateKey > $1.dateKey }
    }

    func daySummary(for dateKey: String, clips: [ClipItem], summaries: [MemoryEntry]) -> CalendarDaySummary? {
        let sumCount = summaries.filter { $0.dateKey == dateKey }.count
        let imgCount = clips.filter { $0.kind == .image || $0.kind == .pdf }.count
        let phoneCount = clips.filter { $0.source == .phoneWeChat }.count
        guard !clips.isEmpty || sumCount > 0 else { return nil }
        return CalendarDaySummary(dateKey: dateKey, clipCount: clips.count, imageCount: imgCount, summaryCount: sumCount, phoneClipCount: phoneCount)
    }

    func exportMarkdown(summaries: [MemoryEntry], dateKey: String? = nil) -> (filename: String, content: String) {
        let list = dateKey.map { dk in summaries.filter { $0.dateKey == dk } } ?? summaries
        let label = dateKey ?? MemoryDate.dateKey()
        var lines = ["# Island Menu 记忆导出 (\(label))", "", "共 \(list.count) 份本地记忆摘要。", ""]
        for entry in list {
            lines.append("## \(entry.title)")
            let imgPart = entry.imageCount > 0 ? " · 含 \(entry.imageCount) 图" : ""
            let srcPart = entry.isFromPhoneCheck ? " · 查手机 · 微信" : ""
            lines.append("> \(entry.dateKey) \(entry.exactTime) · \(entry.itemCount) 条来源\(srcPart)\(imgPart)")
            lines.append("")
            lines.append(entry.summary)
            if !entry.schedules.isEmpty {
                lines.append("")
                lines.append("### 提取的日程")
                for sc in entry.schedules {
                    let loc = sc.location.map { "（\($0)）" } ?? ""
                    lines.append("- **\(sc.timeText)** \(sc.title)\(loc)")
                }
            }
            lines.append("")
            lines.append("---")
            lines.append("")
        }
        return ("island-memory-\(label).md", lines.joined(separator: "\n"))
    }

    private func loadJSON<T: Decodable>(_ type: T.Type, from url: URL) -> StoreLoadResult<T> {
        guard fm.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else {
            return .corrupted("无法读取 \(url.lastPathComponent)")
        }
        do {
            return .loaded(try decoder.decode(type, from: data))
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let backup = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).corrupt-\(stamp)")
            try? fm.copyItem(at: url, to: backup)
            return .corrupted("\(url.lastPathComponent) 解析失败，已保留备份")
        }
    }

    @discardableResult
    private func writeJSON<T: Encodable>(_ value: T, to url: URL) -> Bool {
        ensureDirectories()
        do {
            let data = try encoder.encode(value)
            try data.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    static func isValidDateKey(_ key: String) -> Bool {
        key.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
    }

    static func isSafeIdentifier(_ id: String) -> Bool {
        !id.isEmpty && id.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil && !id.contains("..")
    }
}
